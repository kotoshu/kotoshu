# frozen_string_literal: true

require "lutaml/model"
Kotoshu::LutamlCompat.apply!

module Kotoshu
  module Explain
    # One explainable edit: where it applies, what changes, which class
    # it belongs to, and where the class came from.
    #
    # Serialized via lutaml-model. Offsets are character offsets into
    # the analysed text; +end_offset+ is inclusive, matching
    # {Kotoshu.grammar_correct}.
    class Edit < Lutaml::Model::Serializable
      attribute :start_offset, :integer
      attribute :end_offset, :integer
      attribute :line, :integer
      attribute :before, :string, default: ""
      attribute :after, :string, default: ""
      attribute :error_class, :string, default: "other"
      attribute :source, :string, default: "rule"
      attribute :label, :string
      attribute :rule_id, :string
      attribute :confidence, :float
      attribute :message, :string

      # Accept framework-private keywords from lutaml-model so
      # from_hash / from_json round-trips work.
      #
      # @param start_offset [Integer, nil]
      # @param end_offset [Integer, nil]
      # @param line [Integer, nil]
      # @param before [String]
      # @param after [String]
      # @param error_class [String]
      # @param source [String]
      # @param label [String, nil]
      # @param rule_id [String, nil]
      # @param confidence [Float, nil]
      # @param message [String, nil]
      def initialize(start_offset: nil, end_offset: nil, line: nil, before: "",
                     after: "", error_class: "other", source: "rule",
                     label: nil, rule_id: nil, confidence: nil, message: nil,
                     **kwargs)
        super(start_offset: start_offset, end_offset: end_offset, line: line,
              before: before.to_s, after: after.to_s,
              error_class: error_class.to_s, source: source.to_s,
              label: label, rule_id: rule_id, confidence: confidence,
              message: message, **kwargs)
      end
    end

    # One word rarer than the rest of the document, with its Kelly band.
    class FrequencyWord < Lutaml::Model::Serializable
      attribute :word, :string
      attribute :band, :string
      attribute :count, :integer, default: 1

      # @param word [String]
      # @param band [String]
      # @param count [Integer]
      def initialize(word: "", band: "rare", count: 1, **kwargs)
        super(word: word.to_s, band: band.to_s, count: count, **kwargs)
      end
    end

    # Vocabulary band summary for a document (Kelly tiers, English only).
    class FrequencyReport < Lutaml::Model::Serializable
      attribute :available, :boolean, default: false
      attribute :tiers, :string, collection: true
      attribute :counts, :hash, default: {}
      attribute :document_band, :string
      attribute :rarer_words, FrequencyWord, collection: true

      # @param available [Boolean]
      # @param tiers [Array<String>]
      # @param counts [Hash{String=>Integer}]
      # @param document_band [String, nil]
      # @param rarer_words [Array<FrequencyWord>]
      def initialize(available: false, tiers: [], counts: {}, document_band: nil,
                     rarer_words: [], **kwargs)
        super
      end
    end

    # Per-document explain report (issue #526): counts by class, the
    # edits with offsets and before/after text, a short "why" per
    # class present, and the vocabulary band summary.
    #
    # Serialized via lutaml-model; `Report.as_json(report)` is the
    # documented JSON shape (see docs/explainable-edits.md).
    class Report < Lutaml::Model::Serializable
      attribute :language, :string, default: "en"
      attribute :taxonomy_version, :string
      attribute :sources, :hash, default: {}
      attribute :counts, :hash, default: {}
      attribute :why, :hash, default: {}
      attribute :edits, Edit, collection: true
      attribute :frequency, FrequencyReport

      # @param language [String]
      # @param taxonomy_version [String]
      # @param sources [Hash{String=>Object}]
      # @param counts [Hash{String=>Integer}]
      # @param why [Hash{String=>String}]
      # @param edits [Array<Edit>]
      # @param frequency [FrequencyReport]
      def initialize(language: "en", taxonomy_version: Taxonomy::VERSION,
                     sources: {}, counts: {}, why: {}, edits: [],
                     frequency: FrequencyReport.new, **kwargs)
        super(language: language.to_s, taxonomy_version: taxonomy_version.to_s,
              sources: sources, counts: counts, why: why, edits: edits,
              frequency: frequency, **kwargs)
      end

      # Number of edits in the report.
      #
      # @return [Integer]
      def edit_count
        edits.size
      end

      # Count for one class (0 when absent).
      #
      # @param error_class [String]
      # @return [Integer]
      def count_for(error_class)
        counts.fetch(error_class.to_s, 0).to_i
      end

      # The report as a plain Hash (string keys), the same shape
      # `Report.as_json(report)` produces.
      #
      # @return [Hash]
      def to_h
        self.class.as_json(self)
      end
      alias as_json to_h
    end
  end
end
