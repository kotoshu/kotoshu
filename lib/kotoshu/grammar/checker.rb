# frozen_string_literal: true

module Kotoshu
  module Grammar
    # Sentence-level grammar checker: the public entry point of the
    # grammar engine (TODO.grammar/1 wiring).
    #
    # Segments text into sentences, tokenizes each with character
    # offsets, POS-tags the tokens, runs every enabled rule, and maps
    # matched tokens to character spans.
    #
    # @example
    #   checker = Grammar::Checker.new(language: "en")
    #   checker.check("He go to school. They was late.")
    #   # => [{ rule_id: "EN_SV_AGREEMENT_3SG", start_offset: 0, ... }, ...]
    class Checker
      SENTENCE = /[^.!?]+[.!?]*/
      TOKEN = /[[:word:]'-]+|[.,!?;:()"\/]/
      CLITIC = /\A(.*?)(n't|'s|'t|'re|'ve|'ll|'d|'m)\z/i

      # @param language [String] language code
      # @param rules [Array<PatternRule, DocumentRule, Rule>, nil] explicit
      #   rules; defaults to the selected profile or the gem-bundled rules
      # @param profile [String, Symbol, nil] named rule pack to check
      #   against (+iso+, +oiml+, +legal+, or +default+)
      # @param include_disabled [Boolean] load rules marked default: off
      # @param tagger [Tagger, nil] the neural closed-class detector —
      #   the residual pass behind the rules (the hybrid architecture)
      # @param format [Symbol] document format: +:plain+ (default),
      #   +:asciidoc+ / +:markdown+ (prose only, via the document
      #   tokenizer) or +:auto+ (sniff the markup)
      def initialize(language: "en", rules: nil, profile: nil, include_disabled: false,
                     tagger: nil, mask_unknown: true, ur_model_dir: nil, ur_lexicon: {},
                     format: :plain)
        @language = language.to_s
        @profile = profile.nil? ? nil : profile.to_s
        @format = normalize_format(format)
        @include_disabled = include_disabled
        @custom_rules = !rules.nil?
        @rules = rules || load_rules
        @tagger = tagger
        @mask_unknown = mask_unknown
        @ur_model_dir = ur_model_dir
        @ur_lexicon = ur_lexicon
        @dictionary = nil
      end

      # Check text and return grammar errors with character offsets.
      #
      # @param text [String] the document text
      # @return [Array<Hash>] error hashes (rule_id, start_offset,
      #   end_offset, target_word, tokens, message, suggestions,
      #   sentence, severity, rationale; +wcag+ where the rule carries an
      #   advisory accessibility relation; +line+/+column+ are 1-based
      #   positions in the source)
      def check(text)
        result(text)[:findings]
      end

      # Check text and return the findings with the document-level
      # readability report (nil unless the profile computes one).
      #
      # @param text [String] the document text
      # @return [Hash] { findings: Array<Hash>, readability: Hash, nil }
      def result(text)
        return { findings: [], readability: nil } if text.nil? || text.empty?

        view = build_view(text)
        errors = []
        each_sentence(view.text) do |sentence, offset|
          tokens = tagged_tokens(tokenize_with_offsets(sentence, offset))
          next if tokens.empty?

          covered = {}
          token_rules.each do |rule|
            rule.check(tokens).each do |error|
              (error[:start_index]..error[:end_index]).each { |i| covered[i] = true }
              errors << map_and_enrich(spanned_error(error, tokens, sentence), rule, view)
            end
          end
          next if @tagger.nil?

          # The hybrid residual: the tagger catches what the rules
          # missed; fixes come from the class deterministically.
          words = tokens.map { |t| t[:word] }
          @tagger.detect(words).each do |finding|
            next if covered[finding[:index]]

            token = tokens[finding[:index]]
            next if token.nil?
            # spelling-aware masking: a token the dictionary does not
            # know is likely a name or a typo — L1's job, not grammar's
            next if @mask_unknown && !known_word?(token[:word])

            neural_error = {
              rule_id: finding[:label],
              type: "neural",
              start_offset: token[:start_offset],
              end_offset: token[:end_offset],
              target_word: token[:word],
              tokens: [token[:word]],
              message: @tagger.message_for(finding[:label]),
              suggestions: @tagger.fix_for(finding[:label], token[:word]),
              sentence: sentence
            }
            errors << map_and_enrich(neural_error, nil, view)
          end
        end
        if spacing_enabled?
          spacing_errors(view.source_text).each do |error|
            errors << enrich_spacing(error, view)
          end
        end
        document_rules.each do |rule|
          rule.check_view(view).each { |error| errors << enrich_document(error, rule, view) }
        end
        { findings: filter_suppressed(errors, view), readability: readability_for(view) }
      end

      # The loaded rule set (for introspection and tooling).
      #
      # @return [Array<PatternRule, DocumentRule, Rule>]
      attr_reader :rules

      # The selected profile name (nil for the default tier).
      attr_reader :profile

      # The document format (+:plain+, +:asciidoc+, +:markdown+, +:auto+).
      attr_reader :format

      # The prose the rules read for +text+, as the tokens would see it
      # (AsciiDoc/Markdown markup and headings removed).
      #
      # @param text [String]
      # @return [String]
      def prose_text(text)
        build_view(text.to_s).text
      end

      # True when the language dictionary knows the word. Gracefully
      # permissive: without a set-up dictionary nothing is masked.
      #
      # @param word [String]
      # @return [Boolean]
      def known_word?(word)
        return true unless @mask_unknown

        @dictionary ||= begin
          require "kotoshu"
          Kotoshu::Dictionary::Repository.resolve(
            language: @language, want: %i[spelling]
          ).dictionary
        rescue StandardError
          nil
        end
        return true if @dictionary.nil?

        @dictionary.include?(word)
      end

      # The gem-bundled rules directory for a language.
      #
      # @param language [String]
      # @return [String]
      def self.rules_path_for(language)
        File.expand_path("rules/#{language}", __dir__)
      end

      private

      # Korean spacing rule tier (issue #531): applied for ko when the
      # caller did not pass an explicit rule list.
      def spacing_enabled?
        @language.to_s.split("-").first == "ko" && !@custom_rules
      end

      def spacing_errors(text)
        Grammar::KoreanSpacing.new(dictionary: spacing_dictionary).check(text)
      end

      # The Korean dictionary when the language is set up, nil otherwise
      # (the tier skips its dictionary-gated auxiliary rule without it).
      def spacing_dictionary
        require "kotoshu"
        Kotoshu::Dictionary::Repository.resolve(
          language: @language, want: %i[spelling]
        ).dictionary
      rescue StandardError
        nil
      end

      def load_rules
        if @profile && @profile != RulePacks::DEFAULT_NAME
          return RulePacks.rules_for(@profile, language: @language,
                                               include_disabled: @include_disabled)
        end

        path = self.class.rules_path_for(@language)
        engine = RuleEngine.new(language: @language, rules_path: path)
        @include_disabled ? engine.rules : engine.rules.select(&:enabled?)
      end

      def token_rules
        @token_rules ||= @rules.grep_v(DocumentRule)
      end

      def document_rules
        @document_rules ||= @rules.grep(DocumentRule)
      end

      # Build the prose view the rules run over. AsciiDoc sources are
      # tokenized by {Documents::AsciidocDocument}: only prose reaches
      # the rules, and every finding maps back to a source offset.
      def build_view(text)
        resolved = resolve_format(text)
        if %i[asciidoc markdown].include?(resolved)
          klass = resolved == :asciidoc ? Documents::AsciidocDocument : Documents::MarkdownDocument
          document = klass.from_string(text, language_code: @language)
          prose = +""
          offset_map = []
          document.text_nodes.each do |node|
            next if node.format == :heading

            base = node.source_range.start.offset
            node.text.each_char.with_index do |char, index|
              prose << char
              offset_map << (base + index)
            end
          end
          ProseView.new(text: prose, document: document, language: @language,
                        source_text: text, offset_map: offset_map)
        else
          document = Documents::PlainTextDocument.from_string(
            text, language_code: @language, suppressions: []
          )
          ProseView.new(text: text, document: document, language: @language,
                        source_text: text)
        end
      end

      def normalize_format(format)
        value = format.nil? ? :plain : format.to_s
        return :asciidoc if %w[asciidoc adoc].include?(value)
        return :markdown if %w[markdown md mdx].include?(value)

        value.to_sym
      end

      def resolve_format(text)
        return @format unless @format == :auto

        return :asciidoc if text.match?(/^=+[ \t]+\S/) || text.match?(/^[A-Za-z]+::/)
        if text.match?(/^\#{1,6}[ \t]+\S/) || text.match?(/^[ \t]*```/)
          return :markdown
        end

        :plain
      end

      # Map a token-rule error's prose offsets into the source and attach
      # the rule's metadata plus 1-based line/column.
      def map_and_enrich(error, rule, view)
        start_offset = view.source_offset(error[:start_offset] || 0)
        end_offset = view.source_offset(error[:end_offset] || 0)
        result = error.merge(start_offset: start_offset, end_offset: end_offset)
        add_position(result, start_offset, view)
        add_rule_metadata(result, rule)
      end

      # Enrich a document-scoped finding, mapping prose offsets to the
      # source unless the check already reported source offsets.
      # Enrich a Korean spacing finding: source offsets are already in
      # source coordinates; add line/column, severity and rationale so it
      # has the same shape as every other finding.
      def enrich_spacing(error, view)
        result = error.dup
        add_position(result, result[:start_offset], view)
        result[:severity] = "warning"
        result[:rationale] =
          "Korean spacing rule tier (original rules/ko/spacing.yml, precision-first, verified on clean text)"
        result
      end

      def enrich_document(error, rule, view)
        source_offsets = error.delete(:source_offsets)
        start_offset = source_offsets ? error[:start_offset] : view.source_offset(error[:start_offset])
        end_offset = source_offsets ? error[:end_offset] : view.source_offset(error[:end_offset])
        result = error.merge(start_offset: start_offset, end_offset: end_offset)
        add_position(result, start_offset, view)
        add_rule_metadata(result, rule)
      end

      def add_position(result, offset, view)
        text = view.source_text
        result[:line] = Documents::SourcePosition.line_for_offset(text, offset)
        line_start = if offset.zero?
                       0
                     else
                       (text.rindex("\n", offset - 1) || -1) + 1
                     end
        result[:column] = offset - line_start + 1
        result
      end

      def add_rule_metadata(result, rule)
        return result if rule.nil?

        result[:severity] = if rule.respond_to?(:severity) && rule.severity
                              rule.severity
                            else
                              "warning"
                            end
        result[:rationale] = rule.rationale if rule.respond_to?(:rationale) && rule.rationale
        result[:wcag] = rule.wcag if rule.respond_to?(:wcag) && rule.wcag
        result
      end

      # Drop findings covered by inline ignore directives
      # (`kotoshu:disable-line`, `kotoshu:disable-next-line [RULE_ID ...]`,
      # `kotoshu:disable-file`). A directive's word list may name a rule
      # id, a target word, or be empty for every finding on the line.
      def filter_suppressed(findings, view)
        return findings if findings.empty?

        format = view.document.format == :asciidoc ? :asciidoc : :auto
        suppressions = Documents::Suppressions.scan(view.source_text, format: format)
        return findings if suppressions.empty?

        findings.reject do |finding|
          line = finding[:line] || 1
          suppressions.any? do |suppression|
            suppression.applies_to?(line, word: finding[:rule_id]) ||
              (finding[:target_word] &&
                suppression.applies_to?(line, word: finding[:target_word]))
          end
        end
      end

      # Readability report for the document; computed for the plain
      # profile over the prose view, nil for other packs.
      def readability_for(view)
        return nil unless @profile == "plain"

        Readability.scores(view.text, language: @language)
      end

      def each_sentence(text)
        text.scan(SENTENCE) do
          match = Regexp.last_match
          yield match[0], match.begin(0)
        end
      end

      # Tokens with :start_offset/:end_offset; clitics split with
      # exact character spans ("Valentine's" → two tokens).
      def tokenize_with_offsets(sentence, base)
        [].tap do |tokens|
          sentence.scan(TOKEN) do
            match = Regexp.last_match
            word = match[0]
            start = match.begin(0) + base
            finish = match.end(0) + base - 1
            split = word.match(CLITIC)
            if split && split[1].length >= 2
              split_at = split[1].length
              tokens << token(word[0, split_at], start, start + split_at - 1, tokens.length, sentence)
              tokens << token(word[split_at..], start + split_at, finish, tokens.length, sentence)
            else
              tokens << token(word, start, finish, tokens.length, sentence)
            end
          end
        end
      end

      def token(word, start_offset, end_offset, index, sentence)
        { word: word, start_offset: start_offset, end_offset: end_offset,
          index: index, sentence: sentence }
      end

      # Attach POS tags from the shared tagger so the matchers consume
      # the offset-bearing tokens untouched.
      def tagged_tokens(tokens)
        return tokens if tokens.empty?

        tagged = PosTagger.new(language: @language, ur_model_dir: @ur_model_dir,
                               ur_lexicon: @ur_lexicon)
          .tag(tokens.map { |t| t[:word] }.join(" "))
        return tokens if tagged.length != tokens.length

        tokens.each_with_index do |tok, i|
          tok[:pos] = tagged[i][:pos]
        end
        tokens
      end

      # Map a matcher error (token indices) to character offsets.
      def spanned_error(error, tokens, sentence)
        start = tokens[error[:start_index]] || tokens.first
        stop = tokens[error[:end_index]] || tokens.last
        {
          rule_id: error[:rule_id],
          type: error[:type],
          start_offset: start ? start[:start_offset] : 0,
          end_offset: stop ? stop[:end_offset] : 0,
          target_word: error[:target_word],
          tokens: error[:tokens],
          message: error[:message],
          suggestions: error[:suggestions],
          sentence: sentence
        }
      end
    end
  end
end
