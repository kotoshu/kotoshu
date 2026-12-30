# frozen_string_literal: true

require "yeptris"

module Kotoshu
  module Grammar
    # Sentence-level edit-acceptance head (issues #459, #477).
    #
    # A linear logistic model over a 59-feature trace of a decode:
    # after GectorDecoder has collected a sentence's proposed edit set,
    # the feature vector is extracted from the applied edits and the
    # head scores p(accept). Sentences below the operating threshold
    # revert to the source sentence.
    #
    # Weights ship next to the artifact's serving.json as
    # `accept_head.json` (format "linear": features, weights, means,
    # scales, intercept, and the unigram log-frequency table the
    # frequency features read). serving.json enables the head with
    #   "accept_head": { "enabled": true, "threshold": 0.25 }
    # The feature names and extraction are a direct port of
    # `EnAcceptGate` in models-fasttext-onnx scripts/en_accept_gate_decode.rb,
    # which produced the features the #459 head was trained on.
    class AcceptHead
      ARTIFACT_FILE = "accept_head.json"
      DEFAULT_THRESHOLD = 0.5

      # Canonical feature order (training and serving share this list;
      # the Python trainer asserts the same ordering).
      FEATURES = %w[
        n_edits log_n_edits n_rounds max_round frac_round1
        min_conf mean_conf max_conf sum_log_conf mean_log_conf
        min_keep_conf mean_keep_conf max_keep_conf sum_log_keep
        min_margin mean_margin max_margin sum_log_margin_ratio
        n_replace n_append n_delete n_transform_case n_transform_verb n_merge
        n_punct_edit n_closed_edit n_open_replace n_word_append n_punct_append
        n_conf_lt_03 n_conf_lt_05 n_conf_lt_07
        n_tokens edit_density unk_rate_source
        mean_freq_before min_freq_before mean_freq_after min_freq_after
        mean_delta_freq min_delta_freq
        n_freq_before_zero n_freq_after_zero n_freq_increased
        n_case_only_change n_repeat_before_token
        mean_len_before mean_len_after mean_len_delta
        mean_conf_replace mean_conf_append mean_conf_delete
        has_delete has_append has_merge has_transform
        mean_conf_gap min_conf_gap n_before_cap_midsent
      ].freeze

      CLOSED_WORDS = %w[
        a an the is are was were be been being am has have had do does did
        this that these those in on at to of for with by from and or but not
        no so as if than then there their they're its it's your you're his
        her him he she it we they i you me my our us them who whom whose which
        what when where why how will would can could should may might must
        shall
      ].to_h { |w| [w, true] }.freeze

      attr_reader :threshold, :freq

      # Load the head named by an artifact's serving.json accept_head
      # block. Returns nil unless the block enables it; raises when
      # enabled but the weights file is missing.
      #
      # @param dir [String] model directory (home of serving.json)
      # @param config [Hash, nil] the serving.json accept_head block
      # @return [AcceptHead, nil]
      def self.load(dir, config)
        return nil unless config.is_a?(Hash) && config["enabled"]

        file = config["path"] || ARTIFACT_FILE
        path = File.absolute_path(file) == file ? file : File.join(dir, file)
        unless File.exist?(path)
          raise ArgumentError, "accept head enabled but #{path} is missing"
        end

        from_file(path, threshold: (config["threshold"] || DEFAULT_THRESHOLD).to_f)
      end

      # @param path [String] accept_head.json
      # @param threshold [Float] operating threshold on p(accept)
      # @return [AcceptHead]
      def self.from_file(path, threshold: DEFAULT_THRESHOLD)
        from_json(File.read(path), threshold: threshold)
      end

      # Parse the gate JSON exported by en_accept_gate_train.py.
      #
      # @param json [String]
      # @param threshold [Float]
      # @return [AcceptHead]
      def self.from_json(json, threshold: DEFAULT_THRESHOLD)
        data = Yeptris::JSON.load(json)
        unless data["format"] == "linear"
          raise ArgumentError, "unsupported accept head format: #{data['format'].inspect}"
        end

        new(features: data.fetch("features"), weights: data.fetch("weights"),
            means: data.fetch("means"), scales: data.fetch("scales"),
            intercept: data.fetch("intercept"), freq: data.fetch("freq", {}),
            threshold: threshold)
      end

      # log10 unigram frequency lookup (0.0 for unseen tokens).
      def self.logfreq(word, freq)
        return 0.0 if freq.nil? || word.nil?

        freq[word.downcase] || 0.0
      end

      def self.punct?(text)
        !text.nil? && !text.empty? && text.match?(/\A[[:punct:]]+\z/)
      end

      def self.label_kind(label)
        case label
        when /\A\$REPLACE_/ then :replace
        when /\A\$APPEND_/ then :append
        when "$DELETE" then :delete
        when /\A\$MERGE_/ then :merge
        when "$TRANSFORM_CASE_CAPITALIZE", "$TRANSFORM_CASE_LOWER" then :transform_case
        when /\A\$TRANSFORM_VERB_/ then :transform_verb
        else :other
        end
      end

      # Sentence feature vector from the applied edits.
      #
      # @param src [Array<String>] source tokens
      # @param applied [Array<Hash>] edit trace records
      #   each: { round:, index:, label:, confidence:,
      #           keep_confidence:, second_confidence:, before:,
      #           after: [tokens] }
      # @param freq [Hash, nil] lowercase word -> log10(count + 1)
      # @return [Hash{String=>Float}]
      def self.feature_vector(src, applied, freq)
        fs = FEATURES.to_h { |name| [name, 0.0] }
        n = applied.length
        return fs if n.zero?

        confs = applied.map { |e| e[:confidence].to_f }
        keeps = applied.map { |e| e[:keep_confidence].to_f }
        margins = confs.zip(keeps).map { |c, k| c - k }
        n_tokens = [src.length, 1].max

        fs["n_edits"] = n.to_f
        fs["log_n_edits"] = Math.log(1 + n)
        rounds = applied.map { |e| e[:round].to_i }
        fs["n_rounds"] = rounds.uniq.length.to_f
        fs["max_round"] = rounds.max.to_f
        fs["frac_round1"] = rounds.count(1).to_f / n

        fs["min_conf"] = confs.min
        fs["mean_conf"] = confs.sum / n
        fs["max_conf"] = confs.max
        fs["sum_log_conf"] = confs.sum { |c| Math.log([c, 1e-4].max) }
        fs["mean_log_conf"] = fs["sum_log_conf"] / n
        fs["min_keep_conf"] = keeps.min
        fs["mean_keep_conf"] = keeps.sum / n
        fs["max_keep_conf"] = keeps.max
        fs["sum_log_keep"] = keeps.sum { |k| Math.log([k, 1e-4].max) }
        fs["min_margin"] = margins.min
        fs["mean_margin"] = margins.sum / n
        fs["max_margin"] = margins.max
        fs["sum_log_margin_ratio"] = confs.zip(keeps).sum do |c, k|
          Math.log([c, 1e-4].max) - Math.log([k, 1e-4].max)
        end

        kinds = applied.map { |e| label_kind(e[:label]) }
        fs["n_replace"] = kinds.count(:replace).to_f
        fs["n_append"] = kinds.count(:append).to_f
        fs["n_delete"] = kinds.count(:delete).to_f
        fs["n_transform_case"] = kinds.count(:transform_case).to_f
        fs["n_transform_verb"] = kinds.count(:transform_verb).to_f
        fs["n_merge"] = kinds.count(:merge).to_f
        fs["has_delete"] = fs["n_delete"].positive? ? 1.0 : 0.0
        fs["has_append"] = fs["n_append"].positive? ? 1.0 : 0.0
        fs["has_merge"] = fs["n_merge"].positive? ? 1.0 : 0.0
        fs["has_transform"] =
          (fs["n_transform_case"] + fs["n_transform_verb"]).positive? ? 1.0 : 0.0

        src_lower_counts = Hash.new(0)
        src.each { |w| src_lower_counts[w.downcase] += 1 }

        n_punct = 0
        n_closed = 0
        n_open_replace = 0
        n_word_append = 0
        n_punct_append = 0
        n_lt03 = 0
        n_lt05 = 0
        n_lt07 = 0
        freq_before = []
        freq_after = []
        deltas = []
        n_after_zero = 0
        n_increased = 0
        n_case_only = 0
        n_repeat = 0
        len_before = []
        len_after = []
        conf_replace = []
        conf_append = []
        conf_delete = []
        gaps = []
        n_before_cap_midsent = 0

        applied.each do |e|
          c = e[:confidence].to_f
          c2 = e[:second_confidence]
          gaps << (c - c2.to_f) if c2
          before = e[:before].to_s
          if e[:index].to_i.positive? && before.match?(/\A[A-Z]/)
            n_before_cap_midsent += 1
          end
          n_lt03 += 1 if c < 0.3
          n_lt05 += 1 if c < 0.5
          n_lt07 += 1 if c < 0.7
          kind = label_kind(e[:label])
          after_tokens = Array(e[:after])
          first_after = after_tokens.first.to_s

          all_punct = !after_tokens.empty? && after_tokens.all? { |t| punct?(t) }
          n_punct += 1 if all_punct
          if %i[replace merge].include?(kind) && !first_after.empty?
            if CLOSED_WORDS[first_after.downcase]
              n_closed += 1
            elsif kind == :replace && !all_punct
              n_open_replace += 1
            end
          end
          if kind == :append
            if all_punct
              n_punct_append += 1
            else
              n_word_append += 1
            end
          end

          fb = logfreq(before, freq)
          added_tokens = after_tokens.reject(&:empty?)
          fa_mean = if kind == :delete || added_tokens.empty?
                      0.0
                    else
                      added_tokens.sum { |t| logfreq(t, freq) } / added_tokens.length
                    end
          freq_before << fb
          freq_after << fa_mean
          deltas << (fa_mean - fb)
          n_after_zero += 1 if fa_mean.zero? && kind != :delete
          n_increased += 1 if fa_mean > fb
          if after_tokens.length == 1 && before.downcase == first_after.downcase && before != first_after
            n_case_only += 1
          end
          n_repeat += 1 if src_lower_counts[before.downcase] > 1
          len_before << before.length
          len_after << first_after.length
          conf_replace << c if kind == :replace
          conf_append << c if kind == :append
          conf_delete << c if kind == :delete
        end

        fs["n_punct_edit"] = n_punct.to_f
        fs["n_closed_edit"] = n_closed.to_f
        fs["n_open_replace"] = n_open_replace.to_f
        fs["n_word_append"] = n_word_append.to_f
        fs["n_punct_append"] = n_punct_append.to_f
        fs["n_conf_lt_03"] = n_lt03.to_f
        fs["n_conf_lt_05"] = n_lt05.to_f
        fs["n_conf_lt_07"] = n_lt07.to_f
        fs["n_tokens"] = n_tokens.to_f
        fs["edit_density"] = n.to_f / n_tokens
        unk = src.count { |w| logfreq(w, freq).zero? }
        fs["unk_rate_source"] = unk.to_f / n_tokens

        fs["mean_freq_before"] = freq_before.sum / n
        fs["min_freq_before"] = freq_before.min
        fs["mean_freq_after"] = freq_after.sum / n
        fs["min_freq_after"] = freq_after.min
        fs["mean_delta_freq"] = deltas.sum / n
        fs["min_delta_freq"] = deltas.min
        fs["n_freq_before_zero"] = freq_before.count(&:zero?).to_f
        fs["n_freq_after_zero"] = n_after_zero.to_f
        fs["n_freq_increased"] = n_increased.to_f
        fs["n_case_only_change"] = n_case_only.to_f
        fs["n_repeat_before_token"] = n_repeat.to_f
        fs["mean_len_before"] = len_before.sum.to_f / n
        fs["mean_len_after"] = len_after.sum.to_f / n
        fs["mean_len_delta"] = len_after.zip(len_before).sum { |a, b| a - b }.to_f / n
        fs["mean_conf_replace"] = conf_replace.empty? ? 0.0 : conf_replace.sum / conf_replace.length
        fs["mean_conf_append"] = conf_append.empty? ? 0.0 : conf_append.sum / conf_append.length
        fs["mean_conf_delete"] = conf_delete.empty? ? 0.0 : conf_delete.sum / conf_delete.length
        fs["mean_conf_gap"] = gaps.empty? ? 0.0 : gaps.sum / gaps.length
        fs["min_conf_gap"] = gaps.empty? ? 0.0 : gaps.min
        fs["n_before_cap_midsent"] = n_before_cap_midsent.to_f
        fs
      end

      # @param features [Array<String>] feature names in weight order
      # @param weights [Array<Float>]
      # @param means [Array<Float>] standardization means
      # @param scales [Array<Float>] standardization scales
      # @param intercept [Float]
      # @param freq [Hash{String=>Float}] unigram log-frequency table
      # @param threshold [Float] operating threshold on p(accept)
      def initialize(features:, weights:, means:, scales:, intercept:,
                     freq: {}, threshold: DEFAULT_THRESHOLD)
        @feature_names = features
        @weights = weights
        @means = means
        @scales = scales
        @intercept = intercept.to_f
        @freq = freq || {}
        @threshold = threshold.to_f
      end

      # Score a feature vector; returns p(accept) in [0, 1].
      # Sentences with no edits score 1.0.
      #
      # @param feat [Hash{String=>Float}]
      # @return [Float]
      def probability(feat)
        return 1.0 if feat["n_edits"].to_f.zero?

        raw = @intercept
        @feature_names.each_with_index do |name, i|
          x = feat.fetch(name, 0.0).to_f
          scale = @scales[i].to_f
          scale = 1.0 if scale.zero?
          raw += @weights[i].to_f * ((x - @means[i].to_f) / scale)
        end
        1.0 / (1.0 + Math.exp(-raw))
      end

      # Whether a feature vector clears the operating threshold.
      #
      # @param feat [Hash{String=>Float}]
      # @return [Boolean]
      def accept?(feat)
        probability(feat) >= @threshold
      end
    end
  end
end
