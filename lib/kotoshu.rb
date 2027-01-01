# frozen_string_literal: true

# Kotoshu is a semantic spell checker for Ruby.
#
# Public API entry point. All internal namespaces are autoloaded on first
# reference; loading this file is cheap and triggers no heavy work.
#
# Exception: version.rb is required because autoload only works for module
# constants, and Bundler/gemspec also reads Kotoshu::VERSION from it.
require_relative "kotoshu/version"

module Kotoshu
  # ---- Namespaces (autoloaded; each namespace file declares its children) ----
  autoload :Algorithms, "kotoshu/algorithms"
  autoload :Analyzers, "kotoshu/analyzers"
  autoload :Baseline, "kotoshu/baseline"
  autoload :Cache, "kotoshu/cache"
  autoload :Checks, "kotoshu/checks"
  autoload :Cjk, "kotoshu/cjk"
  autoload :Cli, "kotoshu/cli"
  autoload :Components, "kotoshu/components"
  autoload :Configuration, "kotoshu/configuration"
  autoload :ConformanceExporter, "kotoshu/conformance_exporter"
  autoload :ConformanceRunner, "kotoshu/conformance_runner"
  autoload :Core, "kotoshu/core"
  autoload :Data, "kotoshu/data"
  autoload :DataStructures, "kotoshu/data_structures"
  autoload :Defaults, "kotoshu/defaults"
  autoload :Dictionaries, "kotoshu/dictionaries"
  autoload :Dictionary, "kotoshu/dictionary"
  autoload :Documents, "kotoshu/documents"
  autoload :Embeddings, "kotoshu/embeddings"
  autoload :FluentChecker, "kotoshu/fluent_checker"
  autoload :Explain, "kotoshu/explain"
  autoload :Fixer, "kotoshu/fixer"
  autoload :Grammar, "kotoshu/grammar"
  autoload :Integrity, "kotoshu/integrity"
  autoload :Keyboard, "kotoshu/keyboard"
  autoload :L10n, "kotoshu/l10n"
  autoload :Language, "kotoshu/language"
  autoload :Languages, "kotoshu/languages"
  autoload :LutamlCompat, "kotoshu/lutaml_compat"
  autoload :Mcp, "kotoshu/mcp"
  autoload :Models, "kotoshu/models"
  autoload :Paths, "kotoshu/paths"
  autoload :PersonalDictionary, "kotoshu/personal_dictionary"
  autoload :Personalization, "kotoshu/personalization"
  autoload :Plugins, "kotoshu/plugins"
  autoload :Postcorrect, "kotoshu/postcorrect"
  autoload :ProjectConfig, "kotoshu/project_config"
  autoload :RactorLocal, "kotoshu/ractor_local"
  autoload :UnicodeNormalization, "kotoshu/unicode_normalization"
  autoload :MultiLanguageChecker, "kotoshu/multi_language_checker"
  # Native engine (Rust extension loader + adapter; plan 66). Required via
  # autoload so a missing extension can never break `require "kotoshu"`.
  autoload :Native, "kotoshu/native"
  autoload :NativeBackend, "kotoshu/native_backend"
  autoload :Typo, "kotoshu/typo"
  autoload :Readers, "kotoshu/readers"
  autoload :ResourceBundle, "kotoshu/resource_bundle"
  autoload :ResourceManager, "kotoshu/resource_manager"
  autoload :Results, "kotoshu/results"
  autoload :SourceRegistry, "kotoshu/source_registry"
  autoload :Spellchecker, "kotoshu/spellchecker"
  autoload :StringMetrics, "kotoshu/string_metrics"
  autoload :Suggestions, "kotoshu/suggestions"
  # Framework integrations (plan 89): soft dependencies, autoloaded
  # only on reference. The rake task is require-only instead:
  # `require "kotoshu/tasks"` (it defines a task on load, so an
  # autoload would surprise).
  autoload :Validators, "kotoshu/validators"
  autoload :Rspec, "kotoshu/rspec"
  autoload :Jekyll, "kotoshu/jekyll"

  # ---- Top-level error classes (all defined in core/exceptions.rb) ----
  autoload :Error, "kotoshu/core/exceptions"
  autoload :InputFileNotFoundError, "kotoshu/core/exceptions"
  autoload :DictionaryNotFoundError, "kotoshu/core/exceptions"
  autoload :InvalidDictionaryFormatError, "kotoshu/core/exceptions"
  autoload :ConfigurationError, "kotoshu/core/exceptions"
  autoload :SpellcheckError, "kotoshu/core/exceptions"
  autoload :AffixRuleError, "kotoshu/core/exceptions"
  autoload :ResourceNotCachedError, "kotoshu/core/exceptions"
  autoload :ResourceNotSetupError, "kotoshu/core/exceptions"
  autoload :ResourceResolutionError, "kotoshu/core/exceptions"
  autoload :IntegrityError, "kotoshu/core/exceptions"
  autoload :SuikaUnavailable, "kotoshu/core/exceptions"

  # ---- Lazily-loaded singletons (not in their own namespace file) ----
  autoload :Debug, "kotoshu/debug_mode"
  autoload :DebugLogger, "kotoshu/debug_logger"
  autoload :Metrics, "kotoshu/metrics_module"
  autoload :MetricsCollector, "kotoshu/metrics_collector"
end

module Kotoshu
  # Global configuration instance.
  #
  # @return [Configuration] The global configuration
  #
  # @example
  #   Kotoshu.configure do |config|
  #     config.dictionary_path = "/usr/share/dict/words"
  #     config.language = "en-US"
  #   end
  def self.configure
    yield configuration if block_given?
    configuration
  end

  # Get the global configuration.
  #
  # @return [Configuration] The global configuration
  #
  # @example
  #   config = Kotoshu.configuration
  def self.configuration
    Configuration.instance
  end

  # Replace the global configuration. Useful for tests and for
  # embedding kotoshu in a larger application that wants to share a
  # Configuration across multiple Spellcheckers without each one
  # independently touching the singleton.
  #
  # The argument must be a Configuration instance (type-checked so a
  # typo doesn't silently flip the global to nil and break every
  # downstream lookup).
  #
  # @param config [Configuration]
  # @return [Configuration] the same instance, for chaining
  #
  # @example Inject a test-only configuration
  #   Kotoshu.configuration = Configuration.new.tap { |c| c.cache_ttl = 1 }
  def self.configuration=(config)
    raise ArgumentError, "configuration must be a Configuration instance" unless config.is_a?(Configuration)

    Configuration.instance = config
  end

  # Default spellchecker (singleton). Uses the configured default language.
  # Cache-only — raises ResourceNotSetupError if the default language hasn't
  # been set up via Kotoshu.setup.
  #
  # @return [Spellchecker] The default spellchecker
  # @raise [ResourceNotSetupError] if no language is set up
  def self.spellchecker
    store = RactorLocal.storage
    cached = store[RactorLocal::SPELLCHECKER]
    return cached if cached

    lang = configuration.default_language
    raise ResourceNotSetupError.new(lang || "default", "spelling") if lang.nil? || lang.to_s.empty?

    store[RactorLocal::SPELLCHECKER] = spellchecker_for(lang)
  end

  # Get a spellchecker for a specific language (cache-only, raises on miss).
  #
  # @param language [String, Symbol] Language code (e.g., "en", "de", "fr")
  # @return [Spellchecker] Spellchecker using a ResourceManager-resolved bundle
  # @raise [ResourceNotSetupError] if the language hasn't been set up
  #
  # @example
  #   Kotoshu.setup(:de)
  #   Kotoshu.spellchecker_for("de").correct?("Hallo")  # => true
  def self.spellchecker_for(language)
    key = language.to_s
    store = RactorLocal.storage
    checkers = store[RactorLocal::SPELLCHECKERS] ||= {}
    checkers[key] ||= begin
      bundle = ResourceManager.resolve(language: language)
      Spellchecker.new(resource_bundle: bundle, config: configuration)
    end
  end

  # Resolve language resources from the cache (no download).
  #
  # @param language [String, Symbol, nil] Language code; if nil, uses default
  # @param want [Array<Symbol>] Resource types (default: [:spelling])
  # @param tier [Symbol, nil] Model tier to resolve (:full default,
  #   :fluency, :mini, or :any for "the single cached tier")
  # @return [ResourceBundle] Resolved bundle
  # @raise [ResourceNotSetupError] if the language hasn't been set up
  #
  # @example
  #   Kotoshu.setup(:en)
  #   bundle = Kotoshu.resolve(language: "en")
  #   bundle.dictionary  # => #<Dictionary::Hunspell ...>
  def self.resolve(language: nil, want: nil, tier: nil)
    lang = language || configuration.default_language
    raise ResourceNotSetupError.new(lang || "default", "spelling") if lang.nil?

    want_param = want || ResourceManager::DEFAULT_WANT
    ResourceManager.resolve(language: lang, want: want_param, tier: tier)
  end

  # ---- Stage 1: Setup ----

  # Set up resources for one or more languages (download or register local files).
  # Idempotent: re-running with the same args is a no-op unless `force: true`.
  #
  # @param languages [String, Symbol, Array<String, Symbol>] One or more language codes
  # @param want [Array<Symbol>] Resource types to fetch (default: [:spelling])
  # @param opts [Hash] Additional keyword options, all forwarded to
  #   ResourceManager.setup
  # @option opts [Boolean] :force Re-fetch even if already cached
  # @option opts [Boolean] :strict Re-raise on optional-resource failure
  # @option opts [Symbol, String] :tier Model tier when want includes :model
  #   (:full default, :fluency, :mini)
  # @option opts [String, nil] :aff Path to local .aff file (single-language only)
  # @option opts [String, nil] :dic Path to local .dic file (single-language only)
  # @option opts [String, nil] :from Directory containing local .aff/.dic
  #   (single-language only)
  # @option opts [String, nil] :frequency Path to local frequency.json
  #   (single-language only)
  # @return [SetupResult, Array<SetupResult>] Result or results (array if multiple languages)
  #
  # @example Download from kotoshu/dictionaries
  #   Kotoshu.setup(:en)                                 # spelling only
  #   Kotoshu.setup(:en, want: %i[spelling frequency])   # spelling + frequency
  #   Kotoshu.setup(:en, want: %i[model], tier: :mini)   # mini-tier model
  #   Kotoshu.setup(:en, :de, :fr)                       # multiple languages
  #
  # @example Register local files (user already has hunspell dicts)
  #   Kotoshu.setup(:en, aff: "/usr/share/hunspell/en_US.aff",
  #                       dic: "/usr/share/hunspell/en_US.dic")
  #
  # @example Register local files from a directory
  #   Kotoshu.setup(:en, from: "/usr/share/hunspell/")  # looks for en.aff, en.dic
  def self.setup(*languages, want: nil, **opts)
    raise ArgumentError, "Kotoshu.setup requires at least one language" if languages.empty?

    want_param = want || ResourceManager::DEFAULT_WANT
    if languages.size == 1
      ResourceManager.setup(languages.first, want: want_param, **opts)
    else
      languages.map { |lang| ResourceManager.setup(lang, want: want_param, **opts) }
    end
  end

  # Check if a language (or a specific resource for that language) is set up.
  #
  # @param language [String, Symbol] Language code
  # @param resource [Symbol, nil] :spelling, :frequency, :model, or nil for any
  # @param tier [Symbol, nil] Model tier to check (:full, :fluency, :mini,
  #   or :any for "any tier cached"); only meaningful with resource: :model
  # @return [Boolean] True if the resource is cached and available
  #
  # @example
  #   Kotoshu.setup(:en)
  #   Kotoshu.setup?(:en)              # => true
  #   Kotoshu.setup?(:en, :spelling)   # => true
  #   Kotoshu.setup?(:en, :frequency)  # => false (not set up)
  #   Kotoshu.setup?(:en, resource: :model, tier: :mini)  # => false
  def self.setup?(language, resource = nil, tier: nil, **options)
    # The resource may be given positionally (legacy) or as a keyword.
    resource = options.fetch(:resource, resource)
    ResourceManager.setup?(language, resource: resource, tier: tier)
  end

  # List languages that have been set up.
  #
  # @return [Array<String>] Sorted array of language codes with cached spelling
  #
  # @example
  #   Kotoshu.languages_setup  # => ["de", "en", "fr"]
  def self.languages_setup
    ResourceManager.languages_setup
  end

  # Reset the spellchecker cache. The next call to `spellchecker` or
  # `spellchecker_for` re-resolves from the current configuration.
  #
  # Does NOT eagerly reload — clearing the cache is enough. This makes
  # the method safe to call between tests even when no language is set
  # up yet (the next call will raise ResourceNotSetupError per the
  # strict two-stage contract).
  def self.reset_spellchecker
    store = RactorLocal.storage
    store[RactorLocal::SPELLCHECKER] = nil
    store[RactorLocal::SPELLCHECKERS] = nil
    nil
  end

  # Check if a word is spelled correctly.
  # Hot path — cache-only, raises if language not set up.
  #
  # @param word [String] The word to check
  # @param language [String, Symbol, nil] Language code; if nil, uses configured default
  # @return [Boolean] True if the word is correct
  # @raise [ResourceNotSetupError] if the language hasn't been set up
  #
  # @example
  #   Kotoshu.setup(:en)
  #   Kotoshu.correct?("hello")            # => true
  #   Kotoshu.correct?("Hallo", language: "de")  # requires Kotoshu.setup(:de) first
  def self.correct?(word, language: nil)
    checker = language ? spellchecker_for(language) : spellchecker
    checker.correct?(word)
  end

  # Check if a word is misspelled. Hot path.
  #
  # @param word [String] The word to check
  # @param language [String, Symbol, nil] Language code
  # @return [Boolean] True if the word is misspelled
  # @raise [ResourceNotSetupError] if the language hasn't been set up
  def self.misspelled?(word, language: nil)
    !correct?(word, language: language)
  end

  # Get spelling suggestions for a word. Hot path.
  #
  # @param word [String] The misspelled word
  # @param language [String, Symbol, nil] Language code
  # @param options [Hash] Options (max_suggestions, etc.)
  # @return [Suggestions::SuggestionSet] Generated suggestions
  # @raise [ResourceNotSetupError] if the language hasn't been set up
  #
  # @example
  #   Kotoshu.setup(:en)
  #   suggestions = Kotoshu.suggest("helo")
  #   suggestions.to_words  # => ["hello", "help", "held", ...]
  def self.suggest(word, language: nil, **options)
    checker = language ? spellchecker_for(language) : spellchecker
    checker.suggest(word, **options)
  end

  # Check text for spelling errors. Hot path.
  #
  # @param text [String] The text to check
  # @param language [String, Symbol, nil] Language code; if nil, uses configured default
  # @param suggestions_filter [Proc, nil] per-word filter for suggestion generation
  # @param code [Boolean] code-aware mode: split source-code identifiers
  #   (camelCase, snake_case, acronyms, digits) into word parts and check
  #   each part at its source offset
  # @param _options [Hash] Accepted and ignored — kept so call sites can
  #   pass extra options without breaking
  # @return [Models::Result::DocumentResult] The check result
  # @raise [ResourceNotSetupError] if the language hasn't been set up
  #
  # @example
  #   Kotoshu.setup(:en)
  #   result = Kotoshu.check("Hello wrold")
  #   result.errors.map(&:word)  # => ["wrold"]
  #   result = Kotoshu.check("def fetchWroldData; end", code: true)
  #   result.errors.map(&:word)  # => ["Wrold"]
  def self.check(text, language: nil, suggestions_filter: nil, code: false, **_options)
    checker = language ? spellchecker_for(language) : spellchecker
    checker.check(text, suggestions_filter: suggestions_filter, code: code)
  end

  # Check text for grammar errors (TODO.grammar/1). Independent of the
  # spelling pipeline: no dictionary setup is required, rules are
  # bundled with the gem.
  #
  # @param text [String] the text to check
  # @param language [String, Symbol] language code (default "en")
  # @return [Array<Hash>] grammar errors with character offsets,
  #   rule ids, messages, and suggestion strings
  #
  # @example
  #   Kotoshu.grammar_check("He go to school.")
  #   # => [{ rule_id: "EN_SV_AGREEMENT_3SG", start_offset: 3, ...,
  #   #       suggestions: ["goes"] }]
  def self.grammar_check(text, language: "en", profile: nil, rules: nil, format: :plain)
    grammar_checker(language: language, profile: profile, rules: rules,
                    format: format).check(text)
  end

  # Check text against a rule pack and return the full result: the
  # findings plus the document-level readability report (a Hash for the
  # +plain+ profile, nil otherwise).
  #
  # @param text [String] text or document source
  # @param language [String, Symbol] language code (default "en")
  # @param profile [String, Symbol, nil] named pack (+plain+, +iso+,
  #   +oiml+, +legal+, +default+)
  # @param rules [String, Symbol, Array<String>, nil] a pack name or
  #   explicit rule ids (see {.rule_packs})
  # @param format [Symbol] +:plain+ (default), +:asciidoc+ to check only
  #   the prose of an AsciiDoc/Metanorma source, +:markdown+, or +:auto+
  # @return [Hash] { findings: Array<Hash>, readability: Hash, nil }
  def self.grammar_result(text, language: "en", profile: nil, rules: nil, format: :plain)
    grammar_checker(language: language, profile: profile, rules: rules,
                    format: format).result(text)
  end

  # The readability report for +text+: local estimates with the formula
  # and language applicability named (Flesch Reading Ease,
  # Flesch-Kincaid grade, LIX, ARI and Coleman-Liau, per document and
  # per paragraph). Scores are advisory heuristics, not a conformance
  # test.
  #
  # @param text [String] prose text or document source
  # @param language [String, Symbol] language code; syllable-based
  #   scores apply to English only
  # @param format [Symbol] +:plain+, +:asciidoc+, +:markdown+ or +:auto+
  # @return [Hash]
  def self.readability(text, language: "en", format: :plain)
    checker = Grammar::Checker.new(language: language.to_s, profile: "plain", format: format)
    Grammar::Readability.scores(checker.prose_text(text), language: language.to_s)
  end

  # Every selectable rule pack with its title, description and rule
  # documentation (ids, rationale, examples).
  #
  # @return [Array<Hash>]
  def self.rule_packs
    Grammar::RulePacks.describe_all
  end

  # One rule pack's documentation.
  #
  # @param name [String, Symbol]
  # @return [Hash]
  def self.rule_pack(name)
    Grammar::RulePacks.describe(name)
  end

  # Build the Checker for a profile/rules selection.
  #
  # @api private
  def self.grammar_checker(language: "en", profile: nil, rules: nil, format: :plain)
    lang = language.to_s
    if profile.nil? && (rules.is_a?(String) || rules.is_a?(Symbol)) &&
        Grammar::RulePacks.pack?(rules)
      profile = rules
      rules = nil
    end
    resolved_rules = rules.nil? ? nil : Grammar::RulePacks.resolve(rules, language: lang)
    Grammar::Checker.new(language: lang, profile: profile, rules: resolved_rules,
                         format: format)
  end
  private_class_method :grammar_checker

  # Correct text with a shipped neural grammar model (the GECToR-style
  # tagger). The model directory holds the artifact's files
  # (gec-tagger.int8.onnx, labels.json, the tokenizer files and
  # serving.json); without +model_dir+ the gem cache location
  # `<cache>/grammar/<language>` is used. Decoding runs the shipped
  # serving.json thresholds over +rounds+ edit rounds.
  #
  # @param text [String] the text to correct
  # @param language [String, Symbol] language code (default "en")
  # @param model_dir [String, nil] grammar model directory
  # @param rounds [Integer] decode rounds (default 4)
  # @param min_confidence [Float, nil] confidence floor; nil defers to
  #   the artifact's serving.json calibration
  # @return [Hash] { text:, corrected:, edits: [ { start_offset:,
  #   end_offset:, before:, after:, label:, confidence: } ] } —
  #   character offsets into +text+, +end_offset+ inclusive
  # @raise [Grammar::Corrector::ModelUnavailable] when no grammar model
  #   is present at the model directory
  #
  # @example
  #   Kotoshu.grammar_correct("He go to school.", language: "en")
  #   # => { text: "He go to school.", corrected: "He goes to school.",
  #   #      edits: [{ start_offset: 3, end_offset: 4, before: "go",
  #   #                after: "goes", label: "$REPLACE_goes", ... }] }
  def self.grammar_correct(text, language: "en", model_dir: nil, rounds: 4,
                           min_confidence: nil)
    corrector = Grammar::Corrector.new(language: language.to_s, model_dir: model_dir,
                                       rounds: rounds, min_confidence: min_confidence)
    corrector.correct(text)
  end

  # Post-correct ASR transcript or OCR text with the set-up language
  # dictionary (or the dictionary given by +dictionary:+).
  #
  # Only tokens that are not dictionary words are changed: real-word
  # corrections are disabled because no calibrated contextual layer is
  # shipped. See {Postcorrect::Corrector::LIMITS}.
  #
  # @param text [String] input text
  # @param source [Symbol, String] :asr or :ocr
  # @param language [String] language code
  # @param dictionary [Object, nil] dictionary (default: the set-up
  #   language dictionary)
  # @param vocabulary [Array<String>, nil] protected terms
  # @param max_edits [Integer] maximum edit distance for the sweep
  # @param edit_sweep [Boolean] run the dictionary edit sweep
  # @param frequency_ranked [Boolean] the dictionary is frequency-ordered
  # @return [Postcorrect::Result]
  # @raise [ResourceNotSetupError] when no dictionary is given and the
  #   language has not been set up
  #
  # @example
  #   Kotoshu.setup(:en)
  #   result = Kotoshu.postcorrect("rnodern 0ver", source: :ocr, language: "en")
  #   result.corrected # => "modern over"
  def self.postcorrect(text, source:, language: "en", dictionary: nil,
                        vocabulary: nil, max_edits: 2, edit_sweep: true,
                        frequency_ranked: false)
    dictionary ||= spellchecker_for(language).dictionary
    Postcorrect.correct(
      text, source: source, language: language, dictionary: dictionary,
            vocabulary: vocabulary, max_edits: max_edits,
            edit_sweep: edit_sweep, frequency_ranked: frequency_ranked
    )
  end

  # Explain the edits in +text+ as a per-document learner report
  # (issue #526): grammar edits from the cached neural model when
  # present (otherwise the bundled rules), spelling errors from the
  # cached dictionary when set up, each classified into the error
  # taxonomy, with counts by class, a short "why" per class present, and
  # the vocabulary band summary from the embedded Kelly frequency tiers
  # (English only).
  #
  # The report degrades gracefully: a missing grammar model falls back
  # to rules; a missing dictionary omits spelling edits. The classes
  # are a teaching aid derived from model labels and rule IDs, not a
  # graded rubric.
  #
  # @param text [String] the text to explain
  # @param language [String, Symbol] language code (default "en")
  # @param model_dir [String, nil] grammar model directory override
  # @param spellchecker [Spellchecker, nil] checker override (default:
  #   the cached spellchecker for +language+)
  # @param grammar [Symbol, Boolean] :auto (model when cached, else
  #   rules), :rules (rules only), or false (skip grammar)
  # @param profile [Boolean] when true, append this report to the
  #   local learner profile (~/.config/kotoshu/learner-profile.json)
  # @param profile_path [String, nil] learner profile path override
  # @return [Explain::Report]
  #
  # @example
  #   report = Kotoshu.explain("He go to school. This is a apple.")
  #   report.counts["agreement"]  # => 1
  #   report.edits.first.before   # => "go"
  def self.explain(text, language: "en", model_dir: nil, spellchecker: nil,
                   grammar: :auto, profile: false, profile_path: nil)
    report = Explain::Analyzer.new(language: language.to_s, model_dir: model_dir,
                                   spellchecker: spellchecker, grammar: grammar).analyze(text)
    if profile
      Explain::Profile.record_report!(report, path: profile_path || Explain::Profile.default_path)
    end
    report
  end

  # Check a file for spelling errors. Hot path.
  #
  # @param path [String] The file path
  # @param language [String, Symbol, nil] Language code
  # @param code [Boolean] code-aware mode (see {.check})
  # @param _options [Hash] Accepted and ignored — kept so call sites can
  #   pass extra options without breaking
  # @return [Models::Result::DocumentResult] The check result
  # @raise [ResourceNotSetupError] if the language hasn't been set up
  #
  # @example
  #   Kotoshu.setup(:en)
  #   result = Kotoshu.check_file("README.md")
  #   result.success?  # => false
  def self.check_file(path, language: nil, code: false, **_options)
    checker = language ? spellchecker_for(language) : spellchecker
    checker.check_file(path, code: code)
  end

  # Check multiple files for spelling errors.
  #
  # @param paths [Array<String>] The file paths
  # @param options [Hash] Options
  # @return [Array<Models::Result::DocumentResult>] Results for each file
  #
  # @example
  #   results = Kotoshu.check_files(%w[README.md CHANGELOG.md])
  #   results.select(&:failed?)
  def self.check_files(paths, **options)
    paths.map { |path| check_file(path, **options) }
  end

  # Convenience method for creating an indexed dictionary.
  #
  # @param source [Array<String>, Hash, nil] Words or file path
  # @return [Core::IndexedDictionary] New dictionary
  def self.dictionary(source = nil)
    case source
    when Array
      Core::IndexedDictionary.new(source)
    when String
      Core::IndexedDictionary.from_file(source)
    when nil, Hash
      Core::IndexedDictionary.new
    else
      raise ArgumentError, "Invalid dictionary source: #{source.inspect}"
    end
  end

  # Convenience method for creating a trie.
  #
  # @param source [Array<String>, String, nil] Words or file path
  # @return [Core::Trie::Trie] New trie
  def self.trie(source = nil)
    case source
    when Array
      Core::Trie::Builder.from_array(source)
    when String
      if File.exist?(source)
        Core::Trie::Builder.from_file(source)
      else
        Core::Trie::Builder.from_string(source)
      end
    when nil
      Core::Trie::Trie.new
    else
      raise ArgumentError, "Invalid trie source: #{source.inspect}"
    end
  end

  # Convenience method for creating a suggestion pipeline.
  #
  # @param strategies [Array] Optional strategies to add
  # @return [Suggestions::Strategies::CompositeStrategy] New pipeline
  def self.suggestion_pipeline(*strategies)
    pipeline = Suggestions::Strategies::CompositeStrategy.new(name: :default)
    strategies.each { |s| pipeline.add(s) }
    pipeline
  end

  # Register a custom dictionary type.
  #
  # @param type [Symbol] The type key
  # @param klass [Class] The dictionary class
  #
  # @example
  #   Kotoshu.register_dictionary_type(:my_custom, MyDictionary)
  def self.register_dictionary_type(type, klass)
    Dictionary.register_type(type, klass)
  end

  # Register a custom suggestion algorithm.
  #
  # @param name [Symbol] The algorithm name
  # @param klass [Class] The algorithm class
  #
  # @example
  #   Kotoshu.register_suggestion_algorithm(:my_custom, MyStrategy)
  def self.register_suggestion_algorithm(name, klass)
    Suggestions::Strategies::BaseStrategy.register_type(name, klass)
  end

  # Access the language module.
  #
  # @return [Module] The Language module
  #
  # @example
  #   Kotoshu::Language.detect("Hello world")  # => "en"
  def self.language
    Language
  end

  # Detect language of text.
  #
  # Native LID when available (plan 106): the Rust extension scoring
  # the `kotoshu://models/lid/lid-176` artifact pair over 176
  # languages, after a one-time {setup_lid}. Falls back to the
  # {Language::Detector} heuristic when the extension is absent,
  # KOTOSHU_BACKEND=ruby, or the model is not set up — so pure-Ruby
  # installs keep the previous behavior.
  #
  # @param text [String] Text to analyze
  # @return [Language::Detection] +code+ (String, or nil when the
  #   heuristic is uncertain) and +score+ (Float in [0, 1]);
  #   interpolation yields the code
  #
  # @example
  #   Kotoshu.setup_lid
  #   Kotoshu.detect_language("Bonjour le monde").code  # => "fr"
  #   Kotoshu.detect_language("こんにちは").score        # => 0.99
  def self.detect_language(text)
    Language::LidDetector.detect(text)
  end

  # Detect language with confidence score.
  #
  # Same engine selection as {detect_language}, returned as the
  # historical [code, confidence] pair.
  #
  # @param text [String] Text to analyze
  # @return [Array<String, Float>] Language code and confidence
  #
  # @example
  #   lang, conf = Kotoshu.detect_language_with_confidence("Hello world")
  #   lang  # => "en"
  #   conf  # => 0.85
  def self.detect_language_with_confidence(text)
    detection = Language::LidDetector.detect(text)
    [detection.code, detection.score]
  end

  # Set up the language-identification model: downloads the
  # lid.176.onnx + vocab.json pair from the models registry into the
  # model cache (stage one of the two-stage model — {detect_language}
  # never downloads implicitly). Idempotent; +force+ re-downloads.
  #
  # @param force [Boolean] Re-fetch even if already cached
  # @return [Hash] { onnx_path:, vocab_path:, metadata }
  # @raise [Kotoshu::Error] registry unreachable while offline with no
  #   cached registry (KOTOSHU_OFFLINE=1), or no registry entry
  # @raise [Kotoshu::IntegrityError] downloaded bytes fail the
  #   registry checksum
  #
  # @example
  #   Kotoshu.setup_lid
  #   Kotoshu.setup_lid?  # => true
  def self.setup_lid(force: false)
    Language::LidDetector.setup(config: configuration, force: force)
  end

  # Whether the language-identification model is cached (cache-only).
  #
  # @return [Boolean]
  def self.setup_lid?
    Language::LidDetector.setup?(config: configuration)
  end

  # Get language class by code.
  #
  # @param code [String] Language code (e.g., "en-US", "de-DE")
  # @return [Class, nil] Language class or nil
  #
  # @example
  #   Kotoshu.get_language("en-US")
  def self.get_language(code)
    Language.get(code)
  end

  # Check if a language is registered.
  #
  # @param code [String] Language code
  # @return [Boolean] True if registered
  #
  # @example
  #   Kotoshu.language_registered?("en-US")  # => true or false
  def self.language_registered?(code)
    Language.registered?(code)
  end

  # Get all supported language codes.
  #
  # @return [Array<String>] List of language codes
  #
  # @example
  #   Kotoshu.supported_languages  # => ["de-DE", "en-US", "fr-FR", ...]
  def self.supported_languages
    Language.supported_codes
  end
end
