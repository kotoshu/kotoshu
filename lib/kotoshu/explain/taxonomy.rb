# frozen_string_literal: true

module Kotoshu
  module Explain
    # The error taxonomy (version 1), its class descriptions ("why"),
    # and the word sets the label classifier and the rule-ID map share.
    #
    # The class list follows the issue #526 proposal: tense, agreement,
    # article/determiner, preposition, plural/number, word form, word
    # choice, spelling, punctuation, capitalisation, and other.
    #
    # The rationale for every mapping rule lives beside the tables in
    # {Classifier} and is reproduced for people in
    # `docs/explainable-edits.md`.
    module Taxonomy
      # Taxonomy version. Bump when a class is added, removed, renamed,
      # or when an existing label/rule maps to a different class.
      VERSION = "1"

      # Canonical class order (also the order of `counts` in reports).
      CLASSES = %w[
        tense agreement article preposition plural word_form
        word_choice spelling punctuation capitalisation other
      ].freeze

      # Human-readable names for the classes.
      NAMES = {
        "tense" => "Tense",
        "agreement" => "Agreement",
        "article" => "Article / determiner",
        "preposition" => "Preposition",
        "plural" => "Plural / number",
        "word_form" => "Word form",
        "word_choice" => "Word choice",
        "spelling" => "Spelling",
        "punctuation" => "Punctuation",
        "capitalisation" => "Capitalisation",
        "other" => "Other"
      }.freeze

      # Short "why" shown in reports for each class: what the class
      # means for a learner, not a claim about the specific edit.
      WHY = {
        "tense" => "The verb tense or aspect does not match the time or the other verbs in the sentence.",
        "agreement" => "The verb or pronoun does not agree with its subject or antecedent.",
        "article" => "An article or determiner is missing, extra, or the wrong one.",
        "preposition" => "A preposition is missing, extra, or not the one the phrase requires.",
        "plural" => "A noun is singular where it should be plural, or the reverse.",
        "word_form" => "The wrong form of a word is used: verb form, comparative, pronoun case, or derivation.",
        "word_choice" => "A real word is used where another word fits the context: confusables, collocations, fixed expressions.",
        "spelling" => "The word is not spelled in its standard form.",
        "punctuation" => "Punctuation is missing, extra, or the wrong mark.",
        "capitalisation" => "A letter should be upper case or lower case.",
        "other" => "Errors outside the classes above: redundancy, word order, style, and missing or extra words."
      }.freeze

      # One-line rationale for the class boundary, used in the docs
      # table and available to callers that list the taxonomy.
      RATIONALE = {
        "tense" => "Verb tense, aspect, and missing or extra auxiliaries that set time (have/do/modal, past and progressive forms).",
        "agreement" => "Subject-verb agreement (person and number) and be/have/do/auxiliary agreement, plus pronoun agreement.",
        "article" => "Articles and determiners: a/an/the, this/that/these/those, possessives, quantifiers.",
        "preposition" => "Prepositions: missing, extra, or wrong preposition, including fixed verb/adjective + preposition phrases.",
        "plural" => "Noun number: singular/plural noun forms.",
        "word_form" => "Other inflections and derivations: base form after a modal/to, -ing form, comparatives/superlatives, pronoun case.",
        "word_choice" => "Real words swapped for other real words: confusables, collocations, fixed expressions.",
        "spelling" => "Non-word misspellings, diacritics, and word-boundary/compound spelling (merged or split words).",
        "punctuation" => "Punctuation marks and apostrophes: missing, extra, doubled, or the wrong mark.",
        "capitalisation" => "Letter case: sentence starts, proper nouns, acronyms, and case-only changes.",
        "other" => "Redundancy, word order, style, missing or extra words, and anything without a more specific class."
      }.freeze

      # Articles and determiners ("article/determiner" class).
      ARTICLES = %w[a an the].freeze
      DETERMINERS = %w[
        this that these those my your his her its our their some any
        each every no all both either neither much many more most few
        little other another such what which whose
      ].freeze

      # Prepositions (single words plus the common two-word ones).
      PREPOSITIONS = %w[
        about above across after against along among around as at before
        behind below beneath beside between beyond by despite down during
        except for from in inside into like near of off on onto out outside
        over past per since through throughout till to toward towards under
        underneath until up upon via with within without
      ].freeze

      # Verbs and auxiliaries used by the classifier.
      BE_FORMS = %w[am is are was were be been being].freeze
      HAVE_FORMS = %w[have has had having].freeze
      DO_FORMS = %w[do does did].freeze
      MODALS = %w[will would shall should can could may might must].freeze

      # Subjects that force the verb-agreement reading of an s-form
      # replacement instead of the noun-plural reading.
      SUBJECT_PRONOUNS = %w[
        i you he she it we they there who this that these those
      ].freeze

      # Confusable word groups: a replacement between two members of the
      # same group is word choice, not article/preposition/plural.
      CONFUSABLE_GROUPS = [
        %w[their there they're there's],
        %w[its it's],
        %w[your you're],
        %w[whose who's],
        %w[to too two],
        %w[then than],
        %w[affect effect],
        %w[lose loose],
        %w[weather whether],
        %w[quiet quite],
        %w[hear here],
        %w[buy by bye],
        %w[write right],
        %w[no know],
        %w[meat meet],
        %w[brake break],
        %w[desert dessert],
        %w[principal principle],
        %w[stationary stationery],
        %w[advice advise],
        %w[accept except],
        %w[choice choose],
        %w[peace piece],
        %w[passed past],
        %w[breath breathe],
        %w[lie lay],
        %w[rise raise],
        %w[who whom],
        %w[who which],
        %w[more over],
        %w[as like]
      ].freeze

      # Word -> confusable group index for O(1) group lookup.
      CONFUSABLE_GROUP_OF = CONFUSABLE_GROUPS.each_with_index.each_with_object({}) do |(group, index), map|
        group.each { |word| map[word] = index }
      end.freeze

      module_function

      # True when +word+ (downcased) is an article or determiner.
      #
      # @param word [String]
      # @return [Boolean]
      def article_word?(word)
        w = word.to_s.downcase
        ARTICLES.include?(w) || DETERMINERS.include?(w)
      end

      # True when +word+ is a single-word article (a/an/the).
      #
      # @param word [String]
      # @return [Boolean]
      def bare_article?(word)
        ARTICLES.include?(word.to_s.downcase)
      end

      # The class of an auxiliary/verb-set word, or nil when the word is
      # not in one of the auxiliary sets.
      #
      # @param word [String]
      # @return [String, nil]
      def auxiliary_class(word)
        w = word.to_s.downcase
        return "agreement" if BE_FORMS.include?(w)
        return "tense" if HAVE_FORMS.include?(w) || DO_FORMS.include?(w) || MODALS.include?(w)

        nil
      end

      # True when two words belong to the same confusable group.
      #
      # @param a [String]
      # @param b [String]
      # @return [Boolean]
      def confusable_pair?(a, b)
        ga = CONFUSABLE_GROUP_OF[a.to_s.downcase]
        !ga.nil? && ga == CONFUSABLE_GROUP_OF[b.to_s.downcase]
      end
    end
  end
end
