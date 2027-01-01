# frozen_string_literal: true

require "set"

module Kotoshu
  # Main spellchecker class.
  #
  # This is the primary facade for spell checking operations,
  # providing methods to check words, text, and files.
  #
  # @example Creating a spellchecker with a dictionary
  #   dict = Kotoshu::Dictionary::UnixWords.new("/usr/share/dict/words", language_code: "en-US")
  #   spellchecker = Spellchecker.new(dictionary: dict)
  #   spellchecker.correct?("hello")  # => true
  #
  # @example Using configuration
  #   spellchecker = Spellchecker.new(
  #     dictionary_path: "/usr/share/dict/words",
  #     language: "en-US"
  #   )
  class Spellchecker
    # @return [Suggestions::Generator] The suggestion generator
    attr_reader :generator

    # @return [Configuration] The configuration
    attr_reader :config

    # @return [ResourceBundle, nil] The resource bundle if provided
    attr_reader :resource_bundle

    # @return [NativeBackend, nil] The native engine, when backend
    #   selection activated one (see Configuration#backend /
    #   KOTOSHU_BACKEND). Nil means every call runs the pure-Ruby engine.
    attr_reader :native_backend

    # Create a new spellchecker.
    #
    # @param dictionary [Dictionary::Base, nil] The dictionary (optional)
    # @param config [Configuration, Hash] Configuration or settings
    # @param resource_bundle [ResourceBundle, nil] Pre-resolved resource bundle
    # @param kwargs [Hash] Additional configuration options
    #
    # @example With dictionary
    #   spellchecker = Spellchecker.new(dictionary: dict)
    #
    # @example With resource bundle (0.2+)
    #   bundle = Kotoshu::ResourceManager.resolve(language: "en")
    #   spellchecker = Spellchecker.new(resource_bundle: bundle)
    #   spellchecker.correct?("hello")  # => true
    #
    # @example With configuration hash
    #   spellchecker = Spellchecker.new(
    #     dictionary_path: "/usr/share/dict/words",
    #     language: "en-US"
    #   )
    #
    # @example With Configuration object
    #   config = Configuration.new(dictionary_path: "words.txt")
    #   spellchecker = Spellchecker.new(config: config)
    def initialize(dictionary: nil, config: nil, resource_bundle: nil, **kwargs)
      @resource_bundle = resource_bundle

      if resource_bundle
        dictionary ||= resource_bundle.dictionary
        kwargs[:language] = resource_bundle.language unless kwargs.key?(:language)
      end

      if config.is_a?(Configuration)
        @config = config
      else
        settings = kwargs.dup
        settings[:dictionary_path] = dictionary.path if dictionary
        @config = Configuration.new(settings)
      end

      @config.dictionary = dictionary if dictionary

      dict = @config.dictionary
      max_suggestions = @config.max_suggestions

      @generator = Suggestions::Generator.new(
        dict,
        language_code: @resource_bundle&.language || @config.language || dict&.language_code,
        max_suggestions: max_suggestions,
        algorithms: @config.suggestion_algorithms,
        phonetic_algorithm: @config.phonetic_algorithm
      )

      # Backend selection (plan 66): when active, correct?/suggest run on
      # the native engine; everything else keeps using @generator. The
      # generator is always built — the native backend is an accelerator,
      # never a replacement for the Ruby engine's non-hot-path surface.
      @native_backend = NativeBackend.resolve(
        dictionary: dict,
        backend: @config.backend,
        max_suggestions: max_suggestions
      )

      # Word extraction follows the configured language's script
      # (plan 91): its tokenizer decides which letters form words,
      # so Greek/Cyrillic words become checkable for el/uk while
      # wrong-script words stay invisible. Nil keeps the fallback:
      # ASCII letters and the apostrophe, the pre-plan-91 set (so
      # unknown languages behave as before).
      @language_tokenizer = resolve_language_tokenizer
      @word_char_regex = @language_tokenizer&.spellcheck_word_regex || /[a-zA-Z']/
    end

    # Check if a word is spelled correctly.
    #
    # @param word [String] The word to check
    # @return [Boolean] True if the word is correct
    #
    # @example
    #   spellchecker.correct?("hello")  # => true
    #   spellchecker.correct?("helo")   # => false
    def correct?(word)
      return false if word.nil? || word.empty?

      return @native_backend.correct?(word) if @native_backend

      @generator.correct?(word)
    end

    # Check if a word is misspelled.
    #
    # @param word [String] The word to check
    # @return [Boolean] True if the word is misspelled
    def incorrect?(word)
      !correct?(word)
    end

    # Get spelling suggestions for a word.
    #
    # @param word [String] The misspelled word
    # @param max_suggestions [Integer] Maximum suggestions (optional)
    # @return [Suggestions::SuggestionSet] Generated suggestions
    #
    # @example
    #   suggestions = spellchecker.suggest("helo")
    #   suggestions.to_words  # => ["hello", "help", "held", ...]
    def suggest(word, max_suggestions: nil)
      return Suggestions::SuggestionSet.empty if word.nil? || word.empty?

      # Ranking quality is the Ruby pipeline's job (frequency full_list
      # SymSpell + keyboard + language_code tiers — plan C6). The native
      # backend still accelerates correct?; suggest always runs the
      # generator so non-English order is governed by the same scorer
      # the C1 harness measures. Native suggest order is ungoverned for
      # every language outside the en-only conformance vectors.
      base = @generator.generate(word, max_suggestions: max_suggestions)
      result = merge_typo_retrieval(base, word, max_suggestions: max_suggestions)
      apply_personalization(result, word)
    end

    # Reorder the generated slate with the opt-in local learner
    # ({Personalization}). Off by default: when
    # {Configuration#personalization} is false this is a byte-identical
    # passthrough (the input set object is returned untouched). When
    # enabled and the learner has nothing for this word, {Personalization.rerank}
    # returns the base set unchanged too.
    #
    # @param set [Suggestions::SuggestionSet] The generated slate
    # @param word [String] The typed (misspelled) word
    # @return [Suggestions::SuggestionSet]
    def apply_personalization(set, word)
      return set unless @config.personalization

      Kotoshu::Personalization.rerank(
        set, typo: word, language: suggestion_language_code
      )
    end

    # Base language code used for per-language personalization signals
    # ("en-US" -> "en").
    #
    # @return [String]
    def suggestion_language_code
      code = (@resource_bundle&.language || @config.language).to_s
      base = code.split(/[-_]/).first
      base.nil? || base.empty? ? "en" : base
    end

    # Merge the typo-retrieval slate (plan 131) AHEAD of the base
    # suggestions: the bi-encoder surfaces corrections a
    # frequency-ranked sweep misses, so its rows lead. Active when the
    # layer is switched on ({#typo_retrieval_enabled?}) AND the native
    # engine loaded for this language — a disabled layer is a
    # passthrough, never an error, never a different order.
    def merge_typo_retrieval(base, word, max_suggestions: nil)
      return base unless typo_retrieval_enabled?

      engine = typo_retrieval_engine
      return base unless engine

      typo = engine.suggest(word, max_suggestions: max_suggestions)
      limit = max_suggestions || @config.max_suggestions
      Suggestions::TypoMerge.call(base: base, typo: typo, limit: limit)
    end

    # Whether the typo-retrieval layer is switched on for this
    # language: an explicit KOTOSHU_TYPO_RETRIEVAL=false wins (off
    # switch), then Configuration#typo_retrieval (force on), then the
    # measured per-language default list
    # (Configuration#typo_retrieval_languages: English, #532).
    #
    # @return [Boolean]
    def typo_retrieval_enabled?
      return false if typo_retrieval_switched_off?
      return true if @config.typo_retrieval

      languages = @config.typo_retrieval_languages || []
      languages.include?(typo_retrieval_language)
    end

    # The language code the suggestion layer resolves against
    # ("en-US" -> "en").
    #
    # @return [String]
    def typo_retrieval_language
      code = (@resource_bundle&.language || @config.language).to_s
      base = code.split(/[-_]/).first
      base.nil? || base.empty? ? "en" : base
    end

    # The typo engine for this language, resolved once. A nil result
    # is memoized too — an unavailable layer must not retry its
    # artifact resolution on every suggestion.
    def typo_retrieval_engine
      return @typo_retrieval_engine if defined?(@typo_retrieval_engine)

      @typo_retrieval_engine = Kotoshu::Typo::Engine.for(
        typo_retrieval_language, configuration: @config
      )
    end

    # Explicit off switch: KOTOSHU_TYPO_RETRIEVAL=false (or 0/no/n)
    # disables the layer even for the measured-default languages.
    #
    # @return [Boolean]
    def typo_retrieval_switched_off?
      raw = ENV.fetch("KOTOSHU_TYPO_RETRIEVAL", nil)
      return false if raw.nil?

      %w[false f no n 0].include?(raw.to_s.strip.downcase)
    end

    # Check a word and return a result object.
    #
    # @param word [String] The word to check
    # @return [Models::Result::WordResult] The check result
    #
    # @example
    #   result = spellchecker.check_word("hello")
    #   result.correct?  # => true
    #
    # @example With misspelled word
    #   result = spellchecker.check_word("helo")
    #   result.correct?         # => false
    #   result.suggestions      # => SuggestionSet with suggestions
    def check_word(word)
      if word.nil? || word.empty?
        return Models::Result::WordResult.new(word: "", correct: false,
                                              suggestions: Suggestions::SuggestionSet.empty)
      end

      if correct?(word)
        Models::Result::WordResult.correct(word)
      else
        suggestions = suggest(word)
        Models::Result::WordResult.incorrect(word, suggestions: suggestions)
      end
    end

    # Check text for spelling errors.
    #
    # Words present in the user's personal dictionary
    # (~/.config/kotoshu/personal.dic, KOTOSHU_PERSONAL_DIC override)
    # never surface as errors — the same semantics the LSP applies to
    # its diagnostics (plan 105). They are dropped at result assembly
    # without suppression metadata, still count toward +word_count+,
    # and remain spellcheckable through {#suggest}. Opt out with
    # {Configuration#personal_dictionary} (KOTOSHU_PERSONAL_DICTIONARY,
    # `kotoshu check --no-personal`).
    #
    # @param text [String] The text to check
    # @param suggestions [Boolean] Generate suggestions for errors
    #   (default true; false yields errors with empty suggestion
    #   sets — positions and counts are unaffected)
    # @param suggestions_filter [#call, nil] Optional word predicate;
    #   when it answers false for a misspelled word, that occurrence
    #   skips suggestion generation. The CI baseline uses this to
    #   skip the sweep for occurrences it is about to absorb
    #   (plan 116) while new errors keep their suggestions.
    # @return [Models::Result::DocumentResult] The check result
    #
    # @example
    #   result = spellchecker.check("Hello wrold")
    #   result.success?    # => false
    #   result.errors.map(&:word)  # => ["wrold"]
    # @param code [Boolean] code-aware mode: split source-code
    #   identifiers (camelCase, snake_case, acronyms) into word parts
    #   and check each part at its source offset (see
    #   {Language::Tokenizer::CodeTokenizer})
    def check(text, suggestions: true, suggestions_filter: nil, code: false)
      return Models::Result::DocumentResult.success if text.nil? || text.empty?

      # Inline ignore directives (plan 82): suppressed errors move into
      # suppressed_errors instead of failing the check. The :auto profile
      # recognizes bare, Markdown HTML-comment, and AsciiDoc // directives
      # because the facade sees raw text without a format parser.
      words = tokenize(text, code: code)
      suppressions = Documents::Suppressions.scan(text, format: :auto)
      personal = personal_words
      errors = []
      suppressed_errors = []
      words.each do |word, pos|
        next if personal.include?(word.downcase)

        correct = correct?(word)
        next if correct

        want_suggestions =
          suggestions && (!suggestions_filter || suggestions_filter.call(word))
        line = Documents::SourcePosition.line_for_offset(text, pos)
        suppressed = suppressions.any? { |s| s.applies_to?(line, word: word) }
        entry = Models::Result::WordResult.new(
          word: word,
          correct: false,
          suggestions: (suggest(word) if want_suggestions) || Suggestions::SuggestionSet.empty,
          position: pos,
          suppressed: suppressed,
          suppressed_by: (Models::Result::WordResult::SUPPRESSED_BY_INLINE if suppressed)
        )
        (suppressed ? suppressed_errors : errors) << entry
      end
      Models::Result::DocumentResult.new(
        file: nil,
        errors: errors,
        suppressed_errors: suppressed_errors,
        word_count: words.size
      )
    end

    # Check a file for spelling errors.
    #
    # @param path [String] The file path
    # @param code [Boolean] code-aware mode (see {#check})
    # @return [Models::Result::DocumentResult] The check result
    #
    # @example
    #   result = spellchecker.check_file("README.md")
    #   result.to_s  # => "File 'README.md': 3 spelling error(s) found"
    def check_file(path, code: false)
      raise InputFileNotFoundError, path unless File.exist?(path)

      text = File.read(path, encoding: @config.encoding)
      result = check(text, code: code)

      # Create a new result with the file path
      Models::Result::DocumentResult.new(
        file: path,
        errors: result.errors,
        word_count: result.word_count
      )
    end

    # Check a directory for spelling errors.
    #
    # @param path [String] The directory path
    # @param pattern [String] File pattern to match (default: "*.txt")
    # @return [Array<Models::Result::DocumentResult>] Results for each file
    #
    # @example
    #   results = spellchecker.check_directory("docs/")
    #   results.select(&:failed?).map(&:file)
    def check_directory(path, pattern: "*.txt")
      raise InputFileNotFoundError, path unless File.exist?(path) && File.directory?(path)

      files = Dir.glob(File.join(path, pattern))
      files.map { |file| check_file(file) }
    end

    # Tokenize text into words.
    #
    # @param text [String] The text to tokenize
    # @param code [Boolean] code-aware mode: split identifiers into
    #   word parts (see {Language::Tokenizer::CodeTokenizer})
    # @return [Array<Array>] Array of [word, position] pairs
    #
    # @example
    #   spellchecker.tokenize("Hello world!")
    #   # => [["Hello", 0], ["world", 6]]
    def tokenize(text, code: false)
      return [] if text.nil? || text.empty?

      if code
        tokens = Language::Tokenizer::CodeTokenizer.new.tokenize_with_positions(text)
        return tokens.map { |token| [token[:token], token[:start]] }
      end

      words = []
      position = 0
      word_buffer = String.new
      word_start = 0

      text.each_char.with_index do |char, i|
        if word_char?(char)
          word_buffer << char
          word_start = i if word_buffer.length == 1
          position = i
        elsif !word_buffer.empty?
          words << [word_buffer.dup.freeze, word_start]
          word_buffer.clear
        end
      end

      # Don't forget the last word
      words << [word_buffer.dup.freeze, word_start] unless word_buffer.empty?

      words
    end

    # Get the dictionary being used.
    #
    # @return [Dictionary::Base] The dictionary
    def dictionary
      @generator.dictionary
    end

    # Reload the dictionary.
    #
    # @return [self] Self for chaining
    def reload_dictionary
      @config.reset_dictionary

      dict = @config.dictionary
      @generator = Suggestions::Generator.new(
        dict,
        language_code: @resource_bundle&.language || @config.language || dict&.language_code,
        max_suggestions: @config.max_suggestions,
        algorithms: @config.suggestion_algorithms,
        phonetic_algorithm: @config.phonetic_algorithm
      )
      @native_backend = NativeBackend.resolve(
        dictionary: dict,
        backend: @config.backend,
        max_suggestions: @config.max_suggestions
      )

      self
    end

    private

    # The personal dictionary as a downcased Set for the check path
    # (plan 105), mirroring the LSP's filter. Loaded once per process:
    # the first {#check} call snapshots the words, and later edits to
    # personal.dic take effect in the next process (the LSP reloads on
    # mtime change; this path deliberately does not — one-shot CLI runs
    # always read fresh, and long-lived embedders rebuild the
    # spellchecker via {Kotoshu.reset_spellchecker}). An empty set when
    # disabled through {Configuration#personal_dictionary}.
    #
    # @return [Set<String>]
    def personal_words
      return @personal_words if instance_variable_defined?(:@personal_words)

      @personal_words =
        if @config.personal_dictionary
          PersonalDictionary.words.map(&:downcase).to_set
        else
          Set.new
        end
    end

    # Resolve the tokenizer of the language being checked for word
    # extraction (plan 91).
    #
    # Only Language::Tokenizer::Base tokenizers participate: their
    # script subclasses (Greek, Cyrillic, Latin) declare which letters
    # form words. Anything else — components tokenizers such as
    # English's whitespace tokenizer, or an unknown language — returns
    # nil and the ASCII fallback applies.
    #
    # Module-less staged languages get the script fallback (plan 107):
    # Language::Script maps the code to its writing script and hands
    # back the script-appropriate tokenizer, so basic-tier languages
    # check with real word extraction while their module is pending.
    #
    # A resource bundle pins the language: spellchecker_for passes the
    # shared global Configuration next to the resolved bundle, and the
    # config may still carry the global default language instead of
    # the one actually being checked.
    #
    # @return [Language::Tokenizer::Base, nil] The language tokenizer
    def resolve_language_tokenizer
      code = @resource_bundle&.language || @config.language
      return nil if code.nil? || code.empty?

      language_class = Language::Registry.get(code)
      return Language::Script.tokenizer_for(code) if language_class.nil?

      tokenizer = language_class.new.tokenizer
      tokenizer.is_a?(Language::Tokenizer::Base) ? tokenizer : nil
    end

    # Check if a character is part of a word.
    #
    # Uses the language tokenizer's script-aware set when one is
    # configured; otherwise the historical ASCII letters plus
    # apostrophe.
    #
    # @param char [String] The character
    # @return [Boolean] True if it's a word character
    def word_char?(char)
      @word_char_regex.match?(char)
    end
  end
end
