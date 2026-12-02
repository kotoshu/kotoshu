# frozen_string_literal: true

module Kotoshu
  module Grammar
    # Urdu POS tagger over the CLE tagset (issue #279).
    #
    # Two layers: the TRAINED tagger model (a model directory in the
    # grammar-tagger layout — int8/fp16 ONNX + labels.json + SPM
    # assets — served through {Tagger}) answers every word it covers;
    # the stable closed classes of Urdu grammar (postpositions,
    # auxiliaries, negation, punctuation) answer the rest. A caller
    # may pass its own `lexicon` (word → tag) for test fixtures.
    #
    # License note (CLE ⇄ Ribose agreement, Schedule C; Addendum no. 1
    # to the CLE17T015 corpus, Clause 5): the CLE corpus may NEVER be
    # compiled into a shipped word → tag list — the permitted
    # derivative is the trained model weights. No CLE-derived lexicon
    # ships in this gem.
    #
    # The serving contract matches {PosTagger}: `tag` returns
    # [{word:, pos:, index:}] per token.
    class UrPosTagger
      # Stable Urdu closed classes — safe to embed pre-lexicon.
      POSTPOSITIONS = %w[کو کی کے سے میں نے پر تک بعد بغیر جیسا جیسے لیے].freeze
      AUXILIARIES   = %w[ہے ہیں ہوں تھا تھی تھے تھاں ہوگا ہوگی رہا رہی رہے سکتا سکتی سکتے چاہئے].freeze
      NEGATIONS     = %w[نہیں نہ مت].freeze
      PRONOUNS      = %w[وہ یہ میں ہم تم آپ اس اسے اسکا اُس ہماری تمہاری انہوں نے].freeze
      PUNCT_RE      = /\A\p{P}+\z/

      # CLE tag → reduced tag for the grammar-rule consumers (the
      # reduced vocabulary the English PosTagger uses).
      REDUCED = {
        "NN" => :NOUN, "NNP" => :PROPER_NOUN,
        "VB" => :VERB_BASE, "VBF" => :VERB, "VBI" => :VERB_BASE,
        "AUXT" => :AUX, "AUXA" => :AUX, "AUXM" => :AUX, "AUXP" => :AUX,
        "PRP" => :PRON, "PRR" => :PRON, "PRS" => :PRON, "PRD" => :PRON,
        "PRF" => :PRON, "APNA" => :PRON,
        "PSP" => :ADP,
        "JJ" => :ADJ, "RB" => :ADV,
        "PRT" => :PART, "NEG" => :NEG, "PDM" => :DET, "Q" => :DET,
        "CC" => :CONJ, "SC" => :CONJ, "SCK" => :CONJ, "SCP" => :CONJ,
        "CD" => :NUM, "OD" => :NUM, "FR" => :NUM, "QM" => :NUM,
        "PU" => :PUNCT, "SYM" => :PUNCT,
        "INJ" => :INTJ, "VALA" => :PART, "FF" => :FOREIGN,
        "PRE" => :ADP
      }.freeze

      # The trained tagger's model directory, when the host has one:
      # KOTOSHU_UR_POS_MODEL (explicit opt-in — no implicit download).
      # Empty/unset → closed classes only.
      def self.default_model_dir
        dir = ENV["KOTOSHU_UR_POS_MODEL"].to_s
        dir.empty? ? nil : dir
      end

      attr_reader :lexicon

      # @param lexicon [Hash<String, String>] word => CLE tag (test
      #   fixtures; never CLE-derived data)
      # @param model_dir [String, nil] the trained tagger's model dir
      def initialize(lexicon: {}, model_dir: nil)
        @lexicon = lexicon
        @model = model_dir ? Grammar::Tagger.from_dir(model_dir) : nil
      end

      # Compile a caller-supplied lexicon from [word, tag] pairs.
      #
      # @param pairs [Array<Array<String, String>>] [word, tag] pairs
      # @return [Integer] lexicon size
      def compile_lexicon(pairs)
        pairs.each do |word, tag|
          next unless Grammar::PosTagset::Ur.tag?(tag)

          @lexicon[word] ||= tag
        end
        @lexicon.size
      end

      # Tag a sentence: token hashes matching the English tagger contract.
      # The model's answer wins; uncovered words fall through to the
      # lexicon and the closed classes.
      #
      # @param text [String]
      # @return [Array<Hash>] [{word:, pos:, index:}] where pos is the
      #   CLE tag string (or :UNKNOWN for open-class words without a
      #   model)
      def tag(text)
        words = tokenize(text)
        found = if @model
                  @model.detect(words).to_h { |f| [f[:index], f[:label]] }
                else
                  {}
                end
        words.each_with_index.map do |word, i|
          { word: word, pos: found[i] || pos_for(word), index: i }
        end
      end

      # Urdu tokenizes on whitespace; punctuation ۔ ، ؛ etc. splits off.
      #
      # @param text [String]
      # @return [Array<String>]
      def tokenize(text)
        text.split.flat_map { |tok| tok.scan(/[[:word:]‌]+|[[:punct:]]+/) }.reject(&:empty?)
      end

      # Reduced-tag view for the rule engine.
      #
      # @param text [String]
      # @return [Array<Hash>] [{word:, pos:, reduced:, index:}]
      def tag_reduced(text)
        tag(text).map do |tok|
          tok[:reduced] = REDUCED[tok[:pos]] || :UNKNOWN
          tok
        end
      end

      private

      def pos_for(word)
        return @lexicon[word] if @lexicon.key?(word)
        return "PU" if word.match?(PUNCT_RE)
        return "PSP" if POSTPOSITIONS.include?(word)
        return "NEG" if NEGATIONS.include?(word)
        return "AUXT" if AUXILIARIES.include?(word)
        return "PRP" if PRONOUNS.include?(word)

        :UNKNOWN
      end
    end
  end
end
