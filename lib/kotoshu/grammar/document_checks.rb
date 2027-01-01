# frozen_string_literal: true

module Kotoshu
  module Grammar
    # A prose-only view over a document: the text the document-scoped
    # rules read, plus the mapping from prose offsets back to offsets
    # in the markup-bearing source. For plain text the mapping is the
    # identity; for an AsciiDoc document it skips headings (which the
    # prose rules do not read) and maps every prose character to its
    # source offset.
    class ProseView
      Heading = Struct.new(:text, :level, :start_offset, :end_offset,
                           :source_start, :source_end, keyword_init: true)

      attr_reader :text, :document, :language, :source_text

      # @param text [String] prose text
      # @param document [Documents::Document] the parsed document
      # @param language [String] language code
      # @param source_text [String] original markup-bearing source
      # @param offset_map [Array<Integer>, nil] prose offset -> source
      #   offset; nil means identity
      def initialize(text:, document:, language: "en", source_text: nil, offset_map: nil)
        @text = text
        @document = document
        @language = language
        @source_text = source_text || text
        @offset_map = offset_map
      end

      # Map a prose offset to an offset in +source_text+.
      #
      # @param offset [Integer]
      # @return [Integer]
      def source_offset(offset)
        return offset if @offset_map.nil?

        @offset_map[offset] || offset
      end

      # Sentences of the prose text.
      #
      # @return [Array<TextSegments::Sentence>]
      def sentences
        @sentences ||= paragraphs.flat_map(&:sentences)
      end

      # Sentences excluding Markdown ATX heading lines (AsciiDoc heading
      # nodes are already absent from +text+).
      #
      # @return [Array<TextSegments::Sentence>]
      def prose_sentences
        @prose_sentences ||= begin
          spans = markdown_heading_spans + cell_spans
          if spans.empty?
            sentences
          else
            sentences.reject do |sentence|
              spans.any? { |s, e| sentence.start_offset >= s && sentence.start_offset <= e }
            end
          end
        end
      end

      # Paragraphs of the prose text.
      #
      # @return [Array<TextSegments::Paragraph>]
      def paragraphs
        @paragraphs ||= TextSegments.paragraphs(@text)
      end

      # Headings: parsed AsciiDoc heading nodes when present, otherwise
      # Markdown ATX headings in the prose text. Source offsets are
      # always in +source_text+ space.
      #
      # @return [Array<Heading>]
      def headings
        @headings ||= begin
          parsed = document_headings
          parsed.empty? ? markdown_headings : parsed
        end
      end

      private

      def document_headings
        nodes = @document.respond_to?(:text_nodes) ? @document.text_nodes : []
        nodes.filter_map do |node|
          next unless node.format == :heading

          level = (node.metadata[:level] || node.metadata["level"] || 1).to_i
          start = node.source_range.start.offset
          Heading.new(
            text: node.text.strip, level: level,
            start_offset: nil, end_offset: nil,
            source_start: start,
            source_end: node.source_range.end.offset - 1
          )
        end
      end

      def markdown_heading_spans
        @markdown_heading_spans ||= markdown_headings.map do |heading|
          [heading.start_offset, heading.end_offset]
        end
      end

      # Prose spans that belong to a table cell (table cells are checked
      # by word-level rules such as units and dates, but they are not
      # prose sentences).
      def cell_spans
        @cell_spans ||= begin
          nodes = @document.respond_to?(:text_nodes) ? @document.text_nodes : []
          nodes.filter_map do |node|
            next unless node.format == :cell

            base = node.source_range.start.offset
            if @offset_map
              first = @offset_map.index(base)
              last = @offset_map.rindex(base + node.text.length - 1)
              [first, last] if first && last
            else
              [node.flattened_offset, node.flattened_offset + node.text.length - 1]
            end
          end
        end
      end

      def markdown_headings
        return [] unless document_headings.empty?

        result = []
        offset = 0
        @text.each_line do |line|
          body = line.chomp
          if (match = body.match(/\A(\#{1,6})[ \t]+(.+?)[ \t]*#*[ \t]*\z/))
            start = offset + match.begin(2)
            stop = offset + match.end(2) - 1
            result << Heading.new(
              text: match[2].strip, level: match[1].length,
              start_offset: start, end_offset: stop,
              source_start: source_offset(start), source_end: source_offset(stop)
            )
          end
          offset += line.length
        end
        result
      end
    end

    # Implementations of the document-scoped rule checks. Each check
    # reads rule options from the YAML rule entry and returns finding
    # hashes with prose offsets (or +source_offsets: true+ when the
    # offsets already point into the source, as for parsed heading and
    # list nodes). The {Checker} maps and enriches them.
    module DocumentChecks
      DEFAULT_UNITS = %w[
        kg g mg km cm mm m s ms min h L mL ml V A mA W kW MW Hz kHz MHz
        GHz Pa kPa MPa N J kJ mol °C
      ].freeze

      MONTHS = %w[
        January February March April May June July August September
        October November December
      ].freeze

      DEFAULT_SUBORDINATORS = %w[
        although though because since unless until whereas while if when
        whenever where wherever which who whom whose that
      ].freeze

      DEFAULT_CROSSREF_PATTERNS = [
        '\b(?:as\s+(?:mentioned|stated|described|shown|given|listed|specified|defined|set\s+out))\s+(?:above|below|previously|earlier|hereinbefore|hereinafter)\b',
        '\bthe\s+(?:preceding|following|above|below|foregoing)\s+(?:section|clause|paragraph|subclause|article|table|figure|annex|chapter)\b',
        '\b(?:see|in)\s+the\s+(?:above|below)\b'
      ].freeze

      DEFAULT_CROSSREF_ABBREVIATIONS = [
        '\b(?:cl|cll|para|paras|par|s|ss|art|arts|fig|figs|tab|tabs)\.\s*\d'
      ].freeze

      DEFAULT_VERB_EXCEPTION_NOUNS = %w[
        status analysis basis series process class glass mass business
        address access progress apparatus means species gas apparatus
        this these those his its as is was has us plus thus less
      ].freeze

      FINITE_POS = %i[AUX MODAL VERB VERB_BASE VERB_3SG VERB_PAST VERB_PARTICIPLE].freeze

      # Common base verbs the suffix/irregular heuristics miss; a
      # sentence containing one is not treated as a fragment.
      DEFAULT_VERB_HINTS = %w[
        add apply avoid build cache call cap check clear close collect
        compare compose contain convert copy correct create decode define
        delete depend describe detect differ disable display download drop
        emit enable encode ensure evaluate exclude exist expand expect
        explain expose fail fetch filter find finish follow format generate
        get give grant handle hold ignore import include install invoke
        issue keep limit link list load manage mark match measure merge
        migrate move note notify offer open opt parse pass permit pin
        preload present prevent print produce provide publish raise rank
        read record refer refuse register reject release remain remove
        render replace report require reset resolve restore return run save
        scan score search send set show skip sort specify split start stay
        stop store strip support test thread track train transform trigger
        trim truncate update use verify walk warn write
      ].freeze

      module_function

      # Evaluate +rule+ against +view+.
      #
      # @param rule [DocumentRule]
      # @param view [ProseView]
      # @return [Array<Hash>]
      def run(rule, view)
        method = "check_#{rule.check}"
        unless respond_to?(method)
          raise ArgumentError, "unknown document check '#{rule.check}' in rule #{rule.id}"
        end

        public_send(method, rule, view)
      end

      # Replace {{name}} placeholders in +template+.
      #
      # @param template [String, nil]
      # @param vars [Hash]
      # @return [String]
      def interpolate(template, vars)
        return template.to_s if template.nil?

        template.gsub(/\{\{(\w+)\}\}/) do
          key = Regexp.last_match(1)
          value = vars.key?(key.to_sym) ? vars[key.to_sym] : vars[key]
          value.to_s
        end
      end

      # Build a finding hash (prose offsets, end inclusive).
      #
      # @return [Hash]
      def finding(rule, view, start_offset:, end_offset:, target_word:, vars: {},
                  message: nil, suggestions: nil, tokens: nil, source_offsets: false,
                  sentence: nil)
        sentence ||= if source_offsets
                       target_word.to_s
                     else
                       sentence_containing(view, start_offset)
                     end
        result = {
          type: rule.category,
          rule_id: rule.id,
          start_offset: start_offset,
          end_offset: end_offset,
          target_word: target_word,
          tokens: tokens || [target_word],
          message: message || interpolate(rule.message, vars),
          suggestions: suggestions || expand_suggestions(rule, vars),
          sentence: sentence
        }
        result[:source_offsets] = true if source_offsets
        result
      end

      def expand_suggestions(rule, vars)
        Array(rule.suggestions).filter_map do |suggestion|
          text = suggestion.is_a?(Hash) ? (suggestion["template"] || suggestion["with"]) : suggestion
          next nil if text.nil? || text.to_s.empty?

          interpolate(text.to_s, vars)
        end
      end

      # The sentence containing prose offset +offset+ (or the trimmed
      # slice of the prose up to the next sentence boundary).
      def sentence_containing(view, offset)
        view.sentences.find do |sentence|
          offset >= sentence.start_offset && offset <= sentence.end_offset
        end&.text
      end

      # ---- headings / numbering -------------------------------------------

      def check_title_capitalisation(rule, view)
        exceptions = Array(rule.option("exceptions", [])).map(&:downcase)
        findings = []
        view.headings.each do |heading|
          words = TextSegments.words_with_offsets(heading.text)
          next if words.length < 2

          offending = words[1..].find do |entry|
            word = entry[:word]
            next false if exceptions.include?(word.downcase)
            next false if word.match?(/\A[A-Z0-9]{2,}\z/) || word.match?(/\d/)

            word[0].match?(/[[:upper:]]/)
          end
          next unless offending

          vars = { word: offending[:word] }
          findings << finding(
            rule, view,
            start_offset: heading.source_start, end_offset: heading.source_end,
            target_word: heading.text, vars: vars,
            message: interpolate(rule.message, vars),
            source_offsets: true
          )
        end
        findings
      end

      def check_heading_level_order(rule, view)
        headings = view.headings
        return [] if headings.empty?

        findings = []
        previous = 1
        seen_level_one = false
        headings.each do |heading|
          level = heading.level
          problem = if level == 1 && seen_level_one
                      "multiple level-1 headings"
                    elsif level > previous + 1
                      "level #{level} follows level #{previous}"
                    end
          if problem
            vars = { level: level, previous: previous, heading: heading.text,
                     problem: problem }
            findings << finding(
              rule, view,
              start_offset: heading.source_start, end_offset: heading.source_end,
              target_word: heading.text, vars: vars,
              message: interpolate(rule.message, vars),
              source_offsets: true
            )
          end
          seen_level_one ||= level == 1
          previous = level
        end
        findings
      end

      def check_ordered_list_sequence(rule, view)
        nodes = view.document.respond_to?(:text_nodes) ? view.document.text_nodes : []
        ordered = nodes.select { |n| n.metadata[:list] == :ordered }
        return check_ordered_list_lines(rule, view) if ordered.empty?

        # Walk the document nodes so a paragraph between two lists resets
        # the expected next number.
        findings = []
        previous = nil
        nodes.each do |node|
          meta = node.metadata
          if meta[:list] == :ordered
            number = meta[:number].to_i
            if previous && number != previous + 1
              vars = { found: number, expected: previous + 1 }
              findings << finding(
                rule, view,
                start_offset: node.source_range.start.offset,
                end_offset: node.source_range.end.offset - 1,
                target_word: node.text.strip, vars: vars,
                message: interpolate(rule.message, vars),
                source_offsets: true
              )
            end
            previous = number
          elsif node.format != :separator
            previous = nil
          end
        end
        findings
      end

      def check_ordered_list_lines(rule, view)
        findings = []
        previous = nil
        offset = 0
        view.text.each_line do |line|
          body = line.chomp
          if (match = body.match(/\A[ \t]*(\d+)\.\s+(.*)\z/))
            number = match[1].to_i
            if previous && number != previous + 1
              vars = { found: number, expected: previous + 1 }
              start = offset + match.begin(2)
              stop = offset + match.end(2) - 1
              findings << finding(
                rule, view, start_offset: start, end_offset: stop,
                            target_word: match[2], vars: vars,
                            message: interpolate(rule.message, vars)
              )
            end
            previous = number
          elsif !body.strip.empty?
            previous = nil
          end
          offset += line.length
        end
        findings
      end

      # ---- defined terms ----------------------------------------------------

      def check_defined_term_case(rule, view)
        definitions = defined_terms(view.text)
        return [] if definitions.empty?

        reported = {}
        findings = []
        definitions.each do |term, _definition_range|
          pattern = /\b#{Regexp.escape(term)}\b/i
          view.text.to_enum(:scan, pattern).each do
            match = Regexp.last_match
            found = match[0]
            next if found == term
            next if definitions.any? { |_, range| overlaps?(range, match.begin(0), match.end(0)) }

            position = match.begin(0)
            next if reported[position]

            reported[position] = true
            vars = { term: term, found: found }
            findings << finding(
              rule, view,
              start_offset: position, end_offset: match.end(0) - 1,
              target_word: found, vars: vars,
              message: interpolate(rule.message, vars),
              suggestions: [term]
            )
          end
        end
        findings.sort_by { |f| f[:start_offset] }
      end

      # Defined terms: a quoted capitalised term immediately followed
      # by a definition verb ("Agreement" means ...) or a parenthetical
      # label ((the "Agreement"), (hereinafter "Agreement")).
      def defined_terms(text)
        result = []
        patterns = [
          /"([^"]+)"\s+(?:means|refers to|shall mean|is defined as)\b/,
          /“([^”]+)”\s+(?:means|refers to|shall mean|is defined as)\b/,
          /\((?:the\s+|hereinafter\s+|referred to as\s+)?"([^"]+)"\)/i,
          /\((?:the\s+|hereinafter\s+|referred to as\s+)?”([^”]+)”\)/i
        ]
        patterns.each do |pattern|
          text.to_enum(:scan, pattern).each do
            match = Regexp.last_match
            term = match[1]
            next if term.nil? || term.strip.empty?
            next unless term.match?(/\A[A-Z]/)
            next if term.split.length == 1 && term.length < 4

            result << [term, match.begin(0)...match.end(0)]
          end
        end
        result
      end

      def overlaps?(range, start_offset, end_offset)
        range.begin < end_offset && start_offset < range.end
      end

      # ---- regex-list checks ------------------------------------------------

      def check_ambiguous_crossref(rule, view)
        regex_list_check(rule, view, rule.option("patterns", DEFAULT_CROSSREF_PATTERNS))
      end

      def check_crossref_abbreviation(rule, view)
        regex_list_check(rule, view,
                         rule.option("patterns", DEFAULT_CROSSREF_ABBREVIATIONS))
      end

      def regex_list_check(rule, view, patterns)
        findings = []
        seen = {}
        Array(patterns).each do |pattern|
          regexp = Regexp.new(pattern, Regexp::IGNORECASE)
          view.text.to_enum(:scan, regexp).each do
            match = Regexp.last_match
            key = [match.begin(0), match.end(0)]
            next if seen[key]

            seen[key] = true
            vars = { match: match[0] }
            findings << finding(
              rule, view,
              start_offset: match.begin(0), end_offset: match.end(0) - 1,
              target_word: match[0], vars: vars,
              message: interpolate(rule.message, vars)
            )
          end
        end
        findings.sort_by { |f| f[:start_offset] }
      end

      # ---- units and dates --------------------------------------------------

      def check_unit_space(rule, view)
        units = Array(rule.option("units", DEFAULT_UNITS)).map(&:to_s)
        alternation = units.sort_by { |u| -u.length }.map { |u| Regexp.escape(u) }.join("|")
        findings = []
        seen = {}
        regexp = /(?<![[:alnum:]])(\d+(?:[.,]\d+)?)(#{alternation})(?![[:alnum:]+–])/
        view.text.to_enum(:scan, regexp).each do
          match = Regexp.last_match
          number = match[1]
          unit = match[2]
          fixed = "#{number} #{unit}"
          key = [match.begin(0), match.end(0)]
          next if seen[key]

          seen[key] = true
          vars = { value: match[0], number: number, unit: unit, fixed: fixed }
          findings << finding(
            rule, view,
            start_offset: match.begin(0), end_offset: match.end(0) - 1,
            target_word: match[0], vars: vars,
            message: interpolate(rule.message, vars),
            suggestions: [fixed]
          )
        end
        # "20 deg C" / "20 degrees Celsius" -> "20 °C"
        degree = /\b(\d+(?:\.\d+)?)\s*(?:deg\.?\s*C|degrees?\s+Celsius)\b/i
        view.text.to_enum(:scan, degree).each do
          match = Regexp.last_match
          fixed = "#{match[1]} °C"
          vars = { value: match[0], number: match[1], unit: "°C", fixed: fixed }
          findings << finding(
            rule, view,
            start_offset: match.begin(0), end_offset: match.end(0) - 1,
            target_word: match[0], vars: vars,
            message: interpolate(rule.message, vars),
            suggestions: [fixed]
          )
        end
        findings.sort_by { |f| f[:start_offset] }
      end

      def check_date_format(rule, view)
        months = Array(rule.option("months", MONTHS)).map(&:to_s)
        alternation = months.map { |m| Regexp.escape(m) }.join("|")
        findings = []
        seen = {}
        patterns = [
          [/\b(#{alternation})\s+(\d{1,2})(?:st|nd|rd|th)?(?:,\s*|\s+)(\d{4})\b/i,
           ->(m) { "#{m[2]} #{canonical_month(m[1], months)} #{m[3]}" }],
          [/\b(\d{1,2})(?:st|nd|rd|th)?\s+(#{alternation}),\s+(\d{4})\b/i,
           ->(m) { "#{m[1]} #{canonical_month(m[2], months)} #{m[3]}" }],
          [/\b(\d{1,2})\/(\d{1,2})\/(\d{2,4})\b/,
           ->(_m) {}]
        ]
        patterns.each_with_index do |(pattern, builder), index|
          view.text.to_enum(:scan, pattern).each do
            match = Regexp.last_match
            key = [match.begin(0), match.end(0)]
            next if seen[key]

            seen[key] = true
            fixed = builder.call(match)
            vars = { match: match[0], fixed: fixed || "1 January 2020" }
            suggestions = if fixed
                            [fixed]
                          else
                            [interpolate(rule.option("numeric_suggestion",
                                                     "Use a written date or ISO 8601"), vars)]
                          end
            message = if index == 2 && rule.option("numeric_message")
                        interpolate(rule.option("numeric_message"), vars)
                      else
                        interpolate(rule.message, vars)
                      end
            findings << finding(
              rule, view,
              start_offset: match.begin(0), end_offset: match.end(0) - 1,
              target_word: match[0], vars: vars,
              message: message, suggestions: suggestions
            )
          end
        end
        findings.sort_by { |f| f[:start_offset] }
      end

      def canonical_month(month, months)
        months.find { |m| m.casecmp?(month) } || month.capitalize
      end

      def check_standard_reference(rule, view)
        bodies = Array(rule.option("bodies", %w[ISO IEC OIML ITU IEEE ANSI CEN CENELEC ETSI]))
        alternation = bodies.map { |b| Regexp.escape(b.to_s) }.join("|")
        findings = []
        seen = {}
        emit = lambda do |match, fixed|
          return if fixed == match[0]

          key = [match.begin(0), match.end(0)]
          return if seen[key]

          seen[key] = true
          vars = { match: match[0], fixed: fixed }
          findings << finding(
            rule, view,
            start_offset: match.begin(0), end_offset: match.end(0) - 1,
            target_word: match[0], vars: vars,
            message: interpolate(rule.message, vars),
            suggestions: [fixed]
          )
        end
        patterns = [
          [/\b(#{alternation})(\d+(?:[.-]\d+)*)/, ->(m) { "#{m[1]} #{m[2]}" }],
          [/\b(ISO)\s*\/\s*(IEC)\b/, ->(m) { "#{m[1]}/#{m[2]}" }],
          [/\b(#{alternation})\s{2,}(\d+(?:[.-]\d+)*)/, ->(m) { "#{m[1]} #{m[2]}" }],
          [/\b(#{alternation})\s+(\d+(?:[.-]\d+)*)\s+:\s*(\d{4})\b/,
           ->(m) { "#{m[1]} #{m[2]}:#{m[3]}" }]
        ]
        patterns.each do |pattern, builder|
          view.text.to_enum(:scan, pattern).each do
            match = Regexp.last_match
            emit.call(match, builder.call(match))
          end
        end
        findings.sort_by { |f| f[:start_offset] }
      end

      # ---- contractions -----------------------------------------------------

      PRONOUN_S = %w[
        it that there what he she who let here where how when everyone
        everything nothing something somebody anybody nobody everybody
      ].freeze
      PRONOUN_D = %w[
        i we you they he she it that there who what which everyone
        everything nothing something somebody anybody nobody everybody
      ].freeze

      def check_contractions(rule, view)
        policy = rule.option("policy", "forbid").to_s
        exceptions = Array(rule.option("exceptions", [])).map(&:downcase)
        patterns = []
        patterns << [/\b([[:alpha:]]+)(n['’]t)\b/i, :negative]
        unless policy == "avoid_negative"
          patterns << [/\b([[:alpha:]]+)(['’](?:s|re|ve|ll|d|m))\b/i, :other]
        end
        findings = []
        patterns.each do |pattern, kind|
          view.text.to_enum(:scan, pattern).each do
            match = Regexp.last_match
            base = match[1]
            suffix = match[2].downcase
            next if exceptions.include?(base.downcase)
            next if kind == :other && suffix.end_with?("s") && !PRONOUN_S.include?(base.downcase)
            next if kind == :other && suffix.end_with?("d") && !PRONOUN_D.include?(base.downcase)
            next if kind == :other && suffix.end_with?("m") && base.downcase != "i"

            expansion = expand_contraction(base, suffix)
            vars = { word: match[0], expansion: expansion }
            findings << finding(
              rule, view,
              start_offset: match.begin(0), end_offset: match.end(0) - 1,
              target_word: match[0], vars: vars,
              message: interpolate(rule.message, vars),
              suggestions: [expansion]
            )
          end
        end
        findings.sort_by { |f| f[:start_offset] }
      end

      def expand_contraction(base, suffix)
        lower = base.downcase
        if suffix.end_with?("n't", "n’t")
          return "cannot" if lower == "ca"
          return "will not" if lower == "wo"
          return "shall not" if lower == "sha"
          return "is not" if lower == "ai"

          "#{base} not"
        else
          verb = case suffix
                 when "'s", "’s" then "is"
                 when "'re", "’re" then "are"
                 when "'ve", "’ve" then "have"
                 when "'ll", "’ll" then "will"
                 when "'d", "’d" then "would"
                 when "'m", "’m" then "am"
                 else "is"
                 end
          "#{base} #{verb}"
        end
      end

      # ---- plain-language checks (plain profile) -----------------------------

      NOMINALISATION_SUFFIXES = %w[
        tion sion ment ance ence ity ness isation ization ification
      ].freeze

      ACRONYM_STOP_WORDS = %w[of the and for to in on a an].freeze

      def check_sentence_length(rule, view)
        limit = rule.option("max_words", 25).to_i
        view.prose_sentences.filter_map do |sentence|
          count = sentence.word_count
          next if count <= limit

          vars = { count: count, limit: limit }
          finding(
            rule, view,
            start_offset: sentence.start_offset, end_offset: sentence.end_offset,
            target_word: sentence.text, tokens: TextSegments.words(sentence.text),
            vars: vars, message: interpolate(rule.message, vars),
            sentence: sentence.text
          )
        end
      end

      def check_paragraph_length(rule, view)
        max_sentences = rule.option("max_sentences", 6).to_i
        max_words = rule.option("max_words", 150).to_i
        findings = []
        view.paragraphs.each do |para|
          words = para.word_count
          count = para.sentences.length
          next unless count > max_sentences || words > max_words

          vars = { sentences: count, words: words, limit: max_sentences,
                   word_limit: max_words }
          findings << finding(
            rule, view,
            start_offset: para.start_offset, end_offset: para.end_offset,
            target_word: para.text, tokens: TextSegments.words(para.text),
            vars: vars, message: interpolate(rule.message, vars),
            sentence: para.sentences.first&.text
          )
        end
        findings
      end

      def check_acronym_definition(rule, view)
        exceptions = Array(rule.option("exceptions", [])).map(&:upcase)
        text = view.text
        defined = defined_acronyms(text)
        reported = {}
        findings = []
        text.to_enum(:scan, /\b[A-Z]{2,}[A-Z0-9]*\b/).each do
          match = Regexp.last_match
          token = match[0]
          next if exceptions.include?(token)
          next if defined.include?(token)
          next if reported[token]

          reported[token] = true
          vars = { acronym: token }
          findings << finding(
            rule, view,
            start_offset: match.begin(0), end_offset: match.end(0) - 1,
            target_word: token, vars: vars,
            message: interpolate(rule.message, vars),
            suggestions: []
          )
        end
        findings
      end

      # Acronyms defined in the text as "full name (ACR)" or "ACR (full
      # name)" where the initials match the acronym.
      def defined_acronyms(text)
        defined = {}
        text.to_enum(:scan, /\(([A-Z]{2,}[A-Z0-9]*)\)/).each do
          match = Regexp.last_match
          acronym = match[1]
          before = text[0...match.begin(0)]
          defined[acronym] = true if defined_before?(before, acronym)
        end
        text.to_enum(:scan, /\b([A-Z]{2,}[A-Z0-9]*)\s+\(([^)]{2,})\)/).each do
          match = Regexp.last_match
          acronym = match[1]
          defined[acronym] = true if initials_match?(match[2], acronym)
        end
        defined
      end

      # True when the words just before "(ACR)" spell +acronym+ as
      # initials (trying suffixes of the preceding words, so leading
      # context words do not break the match).
      def defined_before?(before, acronym)
        words = before.scan(/[A-Za-z][A-Za-z-]*/).last(acronym.length + 4)
        (1..words.length).any? do |size|
          initials_match?(words.last(size).join(" "), acronym)
        end
      end

      def initials_match?(phrase, acronym)
        words = phrase.scan(/[A-Za-z][A-Za-z-]*/)
        return false if words.empty?

        full = words.map { |w| w[0] }.join.downcase
        trimmed = words.reject { |w| ACRONYM_STOP_WORDS.include?(w.downcase) }
          .map { |w| w[0] }.join.downcase
        [full, trimmed].include?(acronym.downcase)
      end

      def check_complex_words(rule, view)
        min_length = rule.option("min_length", 12).to_i
        band = rule.option("band", "top_1000").to_sym
        exceptions = Array(rule.option("exceptions", [])).map(&:downcase)
        ignore_suffixes = Array(rule.option("ignore_suffixes", NOMINALISATION_SUFFIXES))
          .map(&:downcase)
        tiers = Suggestions::FrozenTiers.tiers_for(view.language)
        return [] if tiers.nil?

        known = tiers[band] || tiers[:top_1000]
        return [] if known.nil?

        findings = []
        TextSegments.words_with_offsets(view.text).each do |entry|
          word = entry[:word]
          next unless word.match?(/\A[[:alpha:]]+\z/)
          next if word.length < min_length
          next if word.match?(/\A[A-Z]{2,}\z/)

          lower = word.downcase
          next if exceptions.include?(lower)
          next if known.include?(lower) || known.include?(word)
          next if nominalisation_form?(lower, ignore_suffixes)

          vars = { word: word, band: band.to_s.tr("_", " ") }
          findings << finding(
            rule, view,
            start_offset: entry[:start_offset], end_offset: entry[:end_offset],
            target_word: word, vars: vars,
            message: interpolate(rule.message, vars),
            suggestions: []
          )
        end
        findings
      end

      # True when +word+ carries a nominalisation suffix, singular or
      # plural (the nominalisation rule owns those words).
      def nominalisation_form?(word, suffixes)
        suffixes.any? do |suffix|
          plural = if suffix.end_with?("s")
                     "#{suffix}es"
                   elsif suffix.end_with?("y")
                     "#{suffix[0...-1]}ies"
                   else
                     "#{suffix}s"
                   end
          word.end_with?(suffix, plural)
        end
      end

      def check_nested_clauses(rule, view)
        limit = rule.option("max_subordinators", 3).to_i
        subordinators = Array(rule.option("subordinators", DEFAULT_SUBORDINATORS))
          .map(&:downcase)
        findings = []
        view.prose_sentences.each do |sentence|
          words = TextSegments.words(sentence.text).map(&:downcase)
          count = words.count { |word| subordinators.include?(word) }
          next unless count > limit

          vars = { count: count, limit: limit }
          findings << finding(
            rule, view,
            start_offset: sentence.start_offset, end_offset: sentence.end_offset,
            target_word: sentence.text, tokens: TextSegments.words(sentence.text),
            vars: vars, message: interpolate(rule.message, vars),
            sentence: sentence.text
          )
        end
        findings
      end

      # ---- agent stated (OIML SMART) ----------------------------------------

      MODAL_STARTS = %w[shall should must may might can will would].freeze

      def check_agent_stated(rule, view)
        findings = []
        view.prose_sentences.each do |sentence|
          next if sentence.text.end_with?("?")

          first = sentence.text[/\A[\s"'`(“\[]*([[:alpha:]]+)/, 1]
          next if first.nil?

          modal = MODAL_STARTS.find { |m| m.casecmp?(first) }
          next unless modal
          next if removed_markup_before?(view, sentence)

          vars = { modal: first, sentence: sentence.text }
          findings << finding(
            rule, view,
            start_offset: sentence.start_offset, end_offset: sentence.end_offset,
            target_word: first, tokens: TextSegments.words(sentence.text),
            vars: vars, message: interpolate(rule.message, vars),
            sentence: sentence.text
          )
        end
        findings
      end

      # ---- complete sentences (OIML SMART) ----------------------------------

      def check_terminal_punctuation(rule, view)
        findings = []
        view.prose_sentences.each do |sentence|
          next if sentence.word_count < 3
          next if terminated?(sentence.text)

          vars = { sentence: sentence.text, words: sentence.word_count }
          findings << finding(
            rule, view,
            start_offset: sentence.start_offset, end_offset: sentence.end_offset,
            target_word: sentence.text, tokens: TextSegments.words(sentence.text),
            vars: vars, message: interpolate(rule.message, vars),
            sentence: sentence.text
          )
        end
        findings
      end

      def terminated?(text)
        text.match?(/[.!?…]["'”’)\]]*\z/) || text.match?(/[:;]["'”’)\]]*\z/)
      end

      def check_sentence_fragment(rule, view)
        exceptions = Array(rule.option("verb_exception_nouns",
                                       DEFAULT_VERB_EXCEPTION_NOUNS)).map(&:downcase)
        verb_hints = Array(rule.option("verb_hints", DEFAULT_VERB_HINTS)).map(&:downcase)
        findings = []
        tagger = nil
        view.prose_sentences.each do |sentence|
          words = TextSegments.words(sentence.text)
          next if words.length < 3
          next if sentence.text.match?(/[:;]\z/)
          # A lowercase opening after inline markup was stripped means
          # the subject may have been code, not prose.
          next unless sentence.text.match?(/\A[[:upper:]"“(\[]/)
          # An imperative ("Press the button.") has its subject implied;
          # it is a complete sentence, not a fragment.
          next if sentence.text.match?(/\A[A-Z][a-z]+\s+(?:the|a|an|this|that|these|those|it|them|your|its)\b/)

          tagger ||= PosTagger.new(language: view.language)
          tagged = tagger.tag(sentence.text)
          next if verb_evidence?(tagged, words, exceptions, verb_hints)

          vars = { sentence: sentence.text }
          findings << finding(
            rule, view,
            start_offset: sentence.start_offset, end_offset: sentence.end_offset,
            target_word: sentence.text, tokens: words,
            vars: vars, message: interpolate(rule.message, vars),
            sentence: sentence.text
          )
        end
        findings
      end

      def verb_evidence?(tagged, words, exceptions, verb_hints = [])
        return true if tagged.any? { |t| FINITE_POS.include?(t[:pos]) }

        words.any? do |word|
          lower = word.downcase
          next false if exceptions.include?(lower)
          next true if verb_hints.include?(lower)
          next false if lower.length < 4
          next false if lower.end_with?("ss", "us", "is", "ous")

          lower.end_with?("s", "ed")
        end
      end

      # True when the source character before a sentence's start is
      # closing inline markup (a removed code span or link), so the
      # sentence's real first words were markup, not prose.
      def removed_markup_before?(view, sentence)
        source_offset = view.source_offset(sentence.start_offset)
        before = view.source_text[0...source_offset].to_s.rstrip
        before.end_with?("`", "]")
      end
    end
  end
end
