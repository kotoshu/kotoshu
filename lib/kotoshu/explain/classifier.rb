# frozen_string_literal: true

require "set"

module Kotoshu
  module Explain
    # Maps GECToR edit labels and grammar rule IDs to taxonomy classes.
    #
    # Every method is deterministic. The label mapping uses the label
    # shape, the before/after strings, the preceding word when the
    # caller has it, and an optional dictionary predicate
    # (+known_word+) that separates non-word corrections (spelling)
    # from real-word substitutions (word choice).
    #
    # Rationale, in one table:
    #
    # | edit | class | reason |
    # |---|---|---|
    # | `$KEEP` | none | not an edit |
    # | `$TRANSFORM_CASE_CAPITALIZE`, `$TRANSFORM_CASE_LOWER` | capitalisation | case only |
    # | `$TRANSFORM_VERB_S` | agreement | third-person -s is subject-verb agreement |
    # | `$TRANSFORM_VERB_ED`, `$TRANSFORM_VERB_ING` | tense | past and progressive set tense/aspect |
    # | `$TRANSFORM_VERB_BASE` | word_form | base form after modal/to, not tense |
    # | `$APPEND_` of article/determiner | article | missing determiner |
    # | `$APPEND_` of preposition | preposition | missing preposition |
    # | `$APPEND_` of punctuation | punctuation | missing mark |
    # | `$APPEND_` of be/have/do/modal | agreement (be) / tense (have, do, modal) | missing auxiliary |
    # | `$APPEND_` of anything else | other | missing word without a more specific class |
    # | `$DELETE` of article/determiner/preposition/punctuation/auxiliary | that class | extra word |
    # | `$DELETE` of anything else | other | redundant or extra word |
    # | `$MERGE_x` with punctuation or apostrophe | punctuation | contraction/joiner mark |
    # | `$MERGE_x` otherwise | spelling | word-boundary/compound spelling |
    # | `$REPLACE_x` case-only | capitalisation | letters unchanged |
    # | `$REPLACE_x` to/from punctuation | punctuation | mark changed |
    # | `$REPLACE_x` between confusables | word_choice | real word for real word |
    # | `$REPLACE_x` to/from article/determiner | article | determiner changed |
    # | `$REPLACE_x` to/from preposition | preposition | preposition changed |
    # | `$REPLACE_x` 3sg form | agreement with a subject pronoun, else plural | verb -s vs noun plural |
    # | `$REPLACE_x` past/participle form | tense | verb time changed |
    # | `$REPLACE_x` -ing/base/comparative | word_form | non-finite or derived form |
    # | `$REPLACE_x` unknown word -> known word | spelling | non-word corrected |
    # | `$REPLACE_x` known word -> known word | word_choice | real-word substitution |
    # | `$REPLACE_x` with no dictionary | word_choice | conservative default |
    module Classifier
      PUNCT_ONLY = /\A[[:punct:]]+\z/
      APOSTROPHE_TOKEN = /\A'(?:s|m|re|ve|ll|d)?\z/i
      SUBJECT_PRONOUN_SET = Taxonomy::SUBJECT_PRONOUNS.to_set
      LETTERS_ONLY = /\A[[:alpha:]]+\z/

      module_function

      # Classify an edit label.
      #
      # @param label [String, nil] the decoder label, e.g. "$REPLACE_were"
      # @param before [String, nil] the source surface span
      # @param after [String, nil] the corrected surface span
      # @param prev_word [String, nil] the word immediately before the
      #   edit in the sentence (helps agreement vs plural)
      # @param known_word [#call, nil] predicate: word -> true when it
      #   is a dictionary word
      # @return [String, nil] a taxonomy class, or nil for "$KEEP"
      def classify_label(label, before: nil, after: nil, prev_word: nil, known_word: nil)
        text = label.to_s
        return nil if text.empty? || text == "$KEEP"

        case text
        when "$DELETE" then classify_delete(before)
        when /\A\$REPLACE_(.+)\z/m
          payload = Regexp.last_match(1)
          classify_replace(payload, before, after, prev_word, known_word)
        when /\A\$APPEND_(.+)\z/m
          classify_append(Regexp.last_match(1))
        when /\A\$MERGE_(.+)\z/m
          classify_merge(Regexp.last_match(1))
        when "$TRANSFORM_CASE_CAPITALIZE", "$TRANSFORM_CASE_LOWER", "$TRANSFORM_CASE_UPPER"
          "capitalisation"
        when "$TRANSFORM_VERB_S" then "agreement"
        when "$TRANSFORM_VERB_ED", "$TRANSFORM_VERB_ING" then "tense"
        when "$TRANSFORM_VERB_BASE" then "word_form"
        else classify_named_label(text)
        end
      end

      # Classify a grammar rule ID, using its YAML category when given.
      #
      # @param rule_id [String] e.g. "EN_SV_AGREEMENT_3SG"
      # @param category [String, nil] the rule's category from YAML
      # @return [String] a taxonomy class
      def classify_rule(rule_id, category: nil)
        id = rule_id.to_s
        override = RULE_OVERRIDES[id]
        return override if override

        mapped = CATEGORY_TO_CLASS[category.to_s.downcase]
        return mapped if mapped

        classify_rule_id_shape(id)
      end

      # Category -> class map shared by every shipped language pack.
      CATEGORY_TO_CLASS = {
        "agreement" => "agreement",
        "articles" => "article",
        "article" => "article",
        "prepositions" => "preposition",
        "preposition" => "preposition",
        "capitalization" => "capitalisation",
        "capitalisation" => "capitalisation",
        "punctuation" => "punctuation",
        "apostrophes" => "punctuation",
        "confusion" => "word_choice",
        "verb-choice" => "word_choice",
        "word-choice" => "word_choice",
        "spelling" => "spelling",
        "accents" => "spelling",
        "comparison" => "word_form",
        "contractions" => "word_form",
        "grammar" => "other",
        "style" => "other",
        "redundancy" => "other",
        "doubled" => "other",
        "word-order" => "other"
      }.freeze

      # Rule IDs whose class is more specific than their YAML category.
      RULE_OVERRIDES = {
        # agreement category: noun number / tense / word form rules
        "EN_HAS_PLURAL" => "plural",
        "EN_DOES_PLURAL" => "plural",
        "EN_A_PLURAL" => "plural",
        "EN_A_PLURAL_NOUN" => "plural",
        "EN_IS_ATE" => "tense",
        "EN_HAVE_WENT" => "tense",
        "EN_HAVE_SAW" => "tense",
        "EN_HAVE_DID" => "tense",
        "EN_HAVE_CAME" => "tense",
        "EN_HAVE_TOOK" => "tense",
        "EN_IS_BEEN" => "tense",
        "EN_MY_FRIEND_AND_ME" => "word_form",
        "EN_THEM_SUBJECT" => "word_form",
        "EN_MYSELF_SUBJECT" => "word_form",
        "EN_ONE_OF_THE_ONLY" => "other",
        # confusion category: verb tense and form mixups
        "EN_LOST_LOSE_TENSE" => "tense",
        "EN_SEEN_SAW" => "tense",
        "EN_DONE_DID" => "tense",
        "EN_GONE_WENT" => "tense",
        "EN_BEEN_BEING" => "word_form",
        # style category
        "EN_IN_REGARDS_TO" => "preposition",
        "EN_OFF_OF" => "preposition",
        "EN_MORE_BETTER" => "word_form",
        "EN_MOST_BEST" => "word_form",
        "EN_MORE_PERFECT" => "word_form",
        "EN_VERY_UNIQUE" => "word_form",
        "EN_BETWEEN_YOU_AND_I" => "word_form",
        "EN_EACHOTHER" => "spelling",
        "EN_INCASE" => "spelling",
        "EN_ASWELL" => "spelling",
        "EN_A_LOT_OF_WORD" => "spelling",
        "EN_AIN_T" => "spelling",
        "EN_ALOT" => "spelling",
        # envelope rules (data/en/grammar/rules.yaml, category "grammar")
        "EN_COULD_OF" => "word_choice",
        "EN_COULD_OF_STYLE" => "word_choice",
        "EN_SHOULD_OF" => "word_choice",
        "EN_WOULD_OF" => "word_choice",
        "EN_MUST_OF" => "word_choice",
        "EN_MIGHT_OF" => "word_choice",
        "EN_MORE_THEN" => "word_choice",
        "EN_LESS_THEN" => "word_choice",
        "EN_RATHER_THEN" => "word_choice",
        "EN_OTHER_THEN" => "word_choice",
        "EN_TO_MUCH" => "word_choice",
        "EN_TO_MANY" => "word_choice",
        "EN_SUPPOSE_TO" => "word_form",
        "EN_USE_TO" => "word_form",
        "EN_AS_FOLLOW" => "word_form",
        "EN_IN_SPITE" => "other",
        "EN_A_PART" => "other",
        "EN_ALRIGHT" => "spelling"
      }.freeze

      # --- label helpers -------------------------------------------------

      # Classify "$NAME_..." labels emitted by closed-class taggers.
      def classify_named_label(text)
        case text
        when /\A\$AGREEMENT/i then "agreement"
        when /\A\$TENSE/i then "tense"
        when /\A\$ARTICLE/i, /\A\$DETERMINER/i then "article"
        when /\A\$PREPOSITION/i then "preposition"
        when /\A\$PLURAL/i then "plural"
        when /\A\$WORD_FORM/i then "word_form"
        when /\A\$WORD_CHOICE/i then "word_choice"
        when /\A\$SPELLING/i then "spelling"
        when /\A\$PUNCT/i then "punctuation"
        when /\A\$CAPITALI[ZS]ATION/i, /\A\$CASE/i then "capitalisation"
        else "other"
        end
      end

      def classify_delete(before)
        tokens = word_tokens(before)
        return "other" if tokens.empty?
        return "punctuation" if tokens.all? { |t| punctuation_token?(t) }

        first = tokens.first
        return "article" if Taxonomy.article_word?(first)
        return "preposition" if Taxonomy::PREPOSITIONS.include?(first)

        aux = Taxonomy.auxiliary_class(first)
        return aux if aux

        "other"
      end

      def classify_append(payload)
        text = payload.to_s.strip
        return "punctuation" if punctuation_text?(text)

        first = first_word(text)
        return "article" if Taxonomy.article_word?(first)
        return "preposition" if Taxonomy::PREPOSITIONS.include?(first)

        aux = Taxonomy.auxiliary_class(first)
        return aux if aux
        return "other" if %w[not n't].include?(first)

        # A missing content word has no more specific class.
        "other"
      end

      def classify_merge(payload)
        text = payload.to_s.strip
        return "punctuation" if punctuation_text?(text) || text.match?(/[[:punct:]]/)

        "spelling"
      end

      def classify_replace(payload, before, after, prev_word, known_word)
        b = before.to_s.strip
        a = after.to_s.strip
        a = payload.to_s.strip if a.empty?
        return "other" if a.empty? && b.empty?

        return "punctuation" if punctuation_text?(b) || punctuation_text?(a)
        return "capitalisation" if !b.empty? && !a.empty? && b.downcase == a.downcase && b != a

        # Contract/expand to or from multiple words: keep function-word
        # classes when the head word is functional, otherwise treat the
        # merge/split as spelling (word boundary).
        if a.include?(" ") || b.include?(" ")
          head_a = first_word(a)
          head_b = first_word(b)
          return "article" if Taxonomy.article_word?(head_a) && !Taxonomy.bare_article?(head_a)
          return "preposition" if Taxonomy::PREPOSITIONS.include?(head_a) &&
            (head_b.empty? || !Taxonomy.article_word?(head_b))

          return "word_choice" if Taxonomy.confusable_pair?(head_a, head_b)
        end

        b_first = first_word(b)
        a_first = first_word(a)

        return "word_choice" if Taxonomy.confusable_pair?(a_first, b_first)

        article = article_replacement_class(a_first, b_first, a, b, known_word)
        return article if article

        preposition = preposition_replacement_class(a_first, b_first, a, b, known_word)
        return preposition if preposition

        if LETTERS_ONLY.match?(b_first) && LETTERS_ONLY.match?(a_first)
          verb_class = inflection_class(b_first, a_first, prev_word)
          return verb_class if verb_class
        end

        if known_word
          b_known = LETTERS_ONLY.match?(b) ? known_word.call(b) : nil
          a_known = LETTERS_ONLY.match?(a) ? known_word.call(a) : nil
          return "spelling" if a_known && !b_known
          return "word_choice" if a_known && b_known
        end

        "word_choice"
      end

      # Article/determiner replacements: both sides article/determiner is
      # an article edit; a one-sided match defers to the dictionary when
      # it is available (so "the" -> "they" or "form" -> "from" is not
      # counted as an article/preposition edit).
      def article_replacement_class(a_first, b_first, a, b, known_word)
        a_article = Taxonomy.article_word?(a_first)
        b_article = Taxonomy.article_word?(b_first)
        return nil unless a_article || b_article
        return "article" if a_article && b_article

        other = a_article ? b : a
        return "article" unless known_word && LETTERS_ONLY.match?(other)

        known_word.call(other) ? "word_choice" : "spelling"
      end

      # Preposition replacements: same rule as articles — both sides a
      # preposition is a preposition edit ("in" -> "on"); one side defers
      # to the dictionary when present.
      def preposition_replacement_class(a_first, b_first, a, b, known_word)
        a_prep = Taxonomy::PREPOSITIONS.include?(a_first)
        b_prep = Taxonomy::PREPOSITIONS.include?(b_first)
        return nil unless a_prep || b_prep
        return "preposition" if a_prep && b_prep

        other = a_prep ? b : a
        return "preposition" unless known_word && LETTERS_ONLY.match?(other)

        known_word.call(other) ? "word_choice" : "spelling"
      end

      # Verb/noun inflection relationship between two words, or nil.
      # Uses the shared English morphology table (Kotoshu's tagger and
      # pattern rules use the same inflection code).
      def inflection_class(before, after, prev_word)
        return nil if before == after

        b = before.downcase
        a = after.downcase
        pronoun_subject = !prev_word.nil? && SUBJECT_PRONOUN_SET.include?(prev_word.to_s.downcase)
        prev = prev_word.to_s.downcase

        # Third-person -s: "go" -> "goes", "make" -> "makes". With a
        # subject pronoun this is subject-verb agreement; otherwise the
        # noun-plural reading is the common learner case.
        if inflect_3sg(b) == a
          return "agreement" if pronoun_subject
          return "plural" unless verb_like?(b)

          return "agreement"
        end

        # Reverse: "goes" -> "go", "books" -> "book".
        if uninflect_3sg(b) == a
          return "agreement" if pronoun_subject || verb_like?(a)

          return "plural"
        end

        return "tense" if past_relation?(b, a)
        return "tense" if past_relation?(a, b)
        return "word_form" if ing_relation?(b, a)
        return "word_form" if comparative_relation?(b, a) || comparative_relation?(a, b)

        # A verb after a modal, "to", or a be-form is a base form.
        return "word_form" if %w[to].include?(prev)

        nil
      end

      # Category-based fallback for rule IDs without an override.
      def classify_rule_id_shape(id)
        up = id.upcase
        return "agreement" if up.include?("AGREEMENT")
        return "article" if up.match?(/(^|_)ARTICLES?($|_)/)
        return "preposition" if up.match?(/(^|_)PREPOSITION/)
        return "punctuation" if up.include?("PUNCT")
        return "capitalisation" if up.match?(/(^|_)CAP(ITALI[ZS]ATION)?($|_)/) || up.include?("CASE_")
        return "plural" if up.include?("PLURAL")
        return "tense" if up.include?("TENSE")
        return "spelling" if up.include?("SPELL")

        "other"
      end

      # --- token helpers -------------------------------------------------

      def word_tokens(text)
        text.to_s.downcase.scan(/[[:alpha:]']+|[[:punct:]]/)
      end

      def first_word(text)
        tokens = word_tokens(text)
        tokens.first.to_s
      end

      def punctuation_token?(token)
        token.to_s.match?(PUNCT_ONLY) || token.to_s.match?(APOSTROPHE_TOKEN)
      end

      def punctuation_text?(text)
        stripped = text.to_s.strip
        return true if stripped.empty?
        return true if stripped.match?(PUNCT_ONLY) || stripped.match?(APOSTROPHE_TOKEN)

        tokens = stripped.scan(/[[:alpha:]]+|[[:punct:]]/)
        tokens.any? && tokens.all? { |t| t.match?(/\A[[:punct:]]+\z/) }
      end

      def inflect_3sg(word)
        Grammar::Morphology.inflect_3sg(word)
      end

      def uninflect_3sg(word)
        Grammar::Morphology.uninflect_3sg(word)
      end

      def past_relation?(base, past)
        return false if past.nil? || past.empty?
        return true if irregular_forms(base).include?(past)

        regular_past(base) == past
      end

      def irregular_forms(base)
        forms = Grammar::PosTagger::IRREGULAR_VERBS[base]
        return [] unless forms

        [forms[1], forms[2]].compact
      end

      def regular_past(base)
        return "#{base}d" if base.end_with?("e")
        return "#{base[0..-2]}ied" if base.match?(/[^aeiou]y\z/)

        "#{base}ed"
      end

      def ing_relation?(base, ing)
        return false unless ing.end_with?("ing")

        stem = ing[0..-4]
        return true if stem == base
        return true if base.end_with?("e") && "#{base[0..-2]}ing" == ing
        return true if stem.length >= 3 && stem[-1] == base[-1] && stem[0..-2] == base

        false
      end

      def comparative_relation?(base, derived)
        return false if base.empty? || derived.empty?
        return true if ["#{base}er", "#{base}est"].include?(derived)
        return true if base.end_with?("y") &&
          ["#{base[0..-2]}ier", "#{base[0..-2]}iest"].include?(derived)

        %w[er est].any? do |suffix|
          next false unless derived.end_with?(suffix) && derived.length > suffix.length + 1

          stem = derived[0...-suffix.length]
          stem == base || (stem.length == base.length + 1 && stem[0..-2] == base && stem[-1] == base[-1])
        end
      end

      # Small verb heuristic: these bases are almost always verbs in
      # learner text, so an s-form is agreement even without context.
      COMMON_VERBS = %w[
        be have do go come make take see know get give find think say
        tell become leave feel put bring begin keep hold write stand
        hear let mean set meet run pay sit speak lie lead read grow
        lose fall send build understand draw break spend cut rise drive
        buy wear choose seek throw catch deal win forget lay sell fight
        bear teach eat sing drink sleep walk talk look want need like
        live work play try use call ask seem help show move turn start
        stop open close love hate hope wish agree appear believe belong
        happen include continue change create follow allow add consider
        expect explain offer remember return suggest watch
      ].to_set.freeze

      def verb_like?(word)
        COMMON_VERBS.include?(word) || irregular_forms(word).any? || word.end_with?("ize", "ise")
      end
    end
  end
end
