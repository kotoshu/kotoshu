# frozen_string_literal: true

module Kotoshu
  module Grammar
    # Iterative GECToR-style decoding (Omelianchuk et al. 2020):
    # predict labels, apply confident corrections, re-tag, repeat —
    # multi-edit sentences converge across rounds.
    class GectorDecoder
      # @param tagger [Tagger] the trained label tagger
      # @param rounds [Integer] apply-and-retag iterations
      # @param min_confidence [Float] skip labels below this softmax
      # @param label_thresholds [Hash{String=>Float}, nil] per-label minimum
      #   confidence (GECToR's dev-tuned thresholds); labels absent
      #   fall back to min_confidence. nil defers to the artifact's
      #   serving.json label_thresholds (issue #462); an explicit hash
      #   wins over the artifact.
      # @param margin [Float, nil] when set, fire an edit only if
      #   p(edit) >= margin * p($KEEP). Keeps mid-confidence models
      #   honest where the KEEP prior crushes absolute softmax mass
      #   (the 2026-10-31 ru v8 finding: absolute thresholds were
      #   anti-correlated with correctness).
      # min_confidence: nil defers to the artifact's serving.json
      # calibration (issue #292) before falling back to 0.0.
      def initialize(tagger:, rounds: 2, min_confidence: nil,
                     label_thresholds: nil, margin: nil)
        @tagger = tagger
        @rounds = rounds
        @min_confidence = if min_confidence.nil?
                            tagger.serving_config&.fetch("min_confidence", 0.0) || 0.0
                          else
                            min_confidence
                          end
        @label_thresholds = if label_thresholds.nil?
                              tagger.serving_config&.fetch("label_thresholds", {}) || {}
                            else
                              label_thresholds
                            end
        @margin = margin
      end

      # The effective confidence floor for a label.
      def threshold_for(label)
        @label_thresholds.fetch(label, @min_confidence)
      end

      # Correct a sentence: returns the corrected token list and the
      # per-round predictions.
      #
      # @param words [Array<String>]
      # @return [Hash] { corrected:, rounds: [ {index, label, confidence} ] }
      def correct(words)
        tokens = words.dup
        applied = []
        @rounds.times do
          findings = detect_with_confidence(tokens)
          changed = false
          # One round's edits land against that round's original positions:
          # apply right-to-left so DELETE/APPEND/MERGE shifts never stale the
          # indices of edits still to their left (GECToR reference semantics).
          findings.select do |f|
            gate = f[:confidence] >= threshold_for(f[:label])
            gate &&= f[:confidence] >= @margin * f[:keep_confidence] if @margin
            gate && f[:index] < tokens.length
          end
            .sort_by { |f| -f[:index] }
            .each do |f|
            result = apply(f[:label], tokens, f[:index])
            next if result.nil?

            tokens = result
            applied << f
            changed = true
          end
          break unless changed
        end
        { corrected: tokens, applied: applied }
      end

      # Deduplicated candidate list keyed by the token sequence.
      class CandidateSet
        def initialize
          @entries = []
          @seen = {}
        end

        attr_reader :entries

        def add(kind, tokens, delta_channel, changes, extra = {})
          key = tokens.join("\u0000")
          return if @seen.key?(key)

          @seen[key] = true
          @entries << { kind: kind.to_s, tokens: tokens,
                        delta_channel: delta_channel.round(6),
                        changes: changes }.merge(extra)
        end
      end

      # N-best decode: runs the same iterative greedy decode while
      # retaining the tagger's per-word label distributions, then emits
      # the greedy output plus single-decision edit variants — revert a
      # fired edit, take a runner-up label, promote a rejected edit —
      # and the earlier round snapshots.
      #
      # Every candidate carries `delta_channel`, the log-probability of
      # its edit decisions relative to the greedy decode (0 for the
      # baseline). Later-round decisions are replayed onto a variant by
      # aligning tokens; a recorded decision whose token was changed by
      # the variant is dropped.
      #
      # @param words [Array<String>]
      # @param top_k [Integer] non-$KEEP labels retained per word
      # @param gray_floor [Float] minimum label probability for promoting
      #   a non-fired edit to a candidate
      # @param max_promote [Integer] max promoted edits per round
      # @return [Hash] { baseline:, candidates:, rounds_executed: }
      def correct_nbest(words, top_k: 3, gray_floor: 0.05, max_promote: 2)
        trace, snapshots = trace_rounds(words, top_k)
        builder = CandidateSet.new
        builder.add("baseline", snapshots.last, 0.0, [], { rounds: trace.length })
        add_round_stops(builder, trace, snapshots)
        add_edit_flips(builder, words, trace, top_k)
        add_promotions(builder, words, trace, gray_floor, max_promote)
        { baseline: snapshots.last, candidates: builder.entries,
          rounds_executed: trace.length }
      end

      private

      # Run the greedy round loop, keeping each round's token state, the
      # gated findings it applied, and the tagger's per-word label
      # distributions. Decisions match #correct exactly (same gating,
      # same right-to-left application).
      def trace_rounds(words, top_k)
        tokens = words.dup
        trace = []
        snapshots = [words.dup]
        @rounds.times do |round|
          dists = detect_distributions(tokens, top_k)
          findings = dists.filter_map do |d|
            best = d[:top].first
            next if best.nil? || d[:keep_confidence] >= best[:confidence]

            { index: d[:index], label: best[:label],
              confidence: best[:confidence].round(4),
              keep_confidence: d[:keep_confidence].round(4) }
          end
          gated = findings.select do |f|
            gate = f[:confidence] >= threshold_for(f[:label])
            gate &&= f[:confidence] >= @margin * f[:keep_confidence] if @margin
            gate && f[:index] < tokens.length
          end.sort_by { |f| -f[:index] }
          before = tokens.dup
          fired = []
          gated.each do |f|
            result = apply(f[:label], tokens, f[:index])
            next if result.nil?

            tokens = result
            fired << f
          end
          trace << { round: round, before: before, fired: fired,
                     dists: dists, after: tokens.dup }
          snapshots << tokens.dup
          break if fired.empty?
        end
        [trace, snapshots]
      end

      def detect_distributions(words, top_k)
        @tagger.label_distributions(words, top_k: top_k)
      end

      # Earlier round outputs: every fired edit from round `stop` on is
      # reverted (its channel mass folds into $KEEP).
      def add_round_stops(builder, trace, snapshots)
        trace.each_index do |stop|
          delta = 0.0
          changes = []
          trace[stop..].each do |rd|
            rd[:fired].each do |f|
              delta += log_prob(1.0 - f[:confidence]) - log_prob(f[:confidence])
              changes << change_entry(rd[:round], f[:index], f[:label], "$KEEP",
                                      f[:confidence], 1.0 - f[:confidence])
            end
          end
          builder.add("round_stop", snapshots[stop], delta, changes,
                      { rounds: stop })
        end
      end

      # One fired edit reverted to $KEEP, or swapped for a runner-up label.
      def add_edit_flips(builder, words, trace, top_k)
        trace.each do |rd|
          rd[:fired].each_with_index do |f, slot|
            delta = log_prob(1.0 - f[:confidence]) - log_prob(f[:confidence])
            builder.add("flip_keep",
                        replay_rounds(words, trace, { [rd[:round], slot] => :keep }),
                        delta,
                        [change_entry(rd[:round], f[:index], f[:label], "$KEEP",
                                      f[:confidence], 1.0 - f[:confidence])])
            dist = rd[:dists].find { |d| d[:index] == f[:index] }
            next if dist.nil?

            alternatives = dist[:top].reject do |t|
              t[:label] == f[:label] || t[:confidence] <= 0.0
            end.first(top_k - 1)
            alternatives.each do |alt|
              delta = log_prob(alt[:confidence]) - log_prob(f[:confidence])
              builder.add("flip_label",
                          replay_rounds(words, trace,
                                        { [rd[:round], slot] => alt[:label] }),
                          delta,
                          [change_entry(rd[:round], f[:index], f[:label],
                                        alt[:label], f[:confidence], alt[:confidence])])
            end
          end
        end
      end

      # The most probable gated-out / KEEP decisions promoted to edits.
      def add_promotions(builder, words, trace, gray_floor, max_promote)
        trace.each do |rd|
          fired = rd[:fired].map { |f| f[:index] }
          promoted = rd[:dists].filter_map do |d|
            next if fired.include?(d[:index])

            best = d[:top].first
            next if best.nil? || best[:confidence] < gray_floor ||
              best[:confidence] <= 0.0

            [best[:confidence], d[:index], best[:label]]
          end
          promoted.sort_by { |confidence, index, _| [-confidence, index] }
            .first(max_promote).each do |confidence, index, label|
            tokens = replay_rounds(words, trace, {},
                                   { rd[:round] => [{ index: index,
                                                      label: label }] })
            builder.add("promote", tokens, log_prob(confidence),
                        [change_entry(rd[:round], index, "$KEEP", label,
                                      1.0, confidence)])
          end
        end
      end

      # Re-apply the recorded round decisions onto a variant of the
      # sentence, with optional per-decision overrides and additions.
      def replay_rounds(words, trace, mods = {}, additions = {})
        tokens = words.dup
        trace.each do |rd|
          map = align_tokens(rd[:before], tokens)
          actions = rd[:fired].each_with_index.filter_map do |f, slot|
            mod = mods[[rd[:round], slot]]
            next if mod == :keep

            [f[:index], mod || f[:label]]
          end
          (additions[rd[:round]] || []).each do |a|
            actions << [a[:index], a[:label]]
          end
          actions.filter_map do |orig_index, label|
            index = map[orig_index]
            next if index.nil? || index >= tokens.length

            [index, label]
          end.sort_by { |index, _| -index }.each do |index, label|
            result = apply(label, tokens, index)
            tokens = result unless result.nil?
          end
        end
        tokens
      end

      # Longest-common-subsequence mapping: each index of `orig` to its
      # index in `cur`, or nil when the token has no counterpart.
      def align_tokens(orig, cur)
        n = orig.length
        m = cur.length
        dp = Array.new(n + 1) { Array.new(m + 1, 0) }
        (n - 1).downto(0) do |i|
          (m - 1).downto(0) do |j|
            dp[i][j] = if orig[i] == cur[j]
                         dp[i + 1][j + 1] + 1
                       else
                         [dp[i + 1][j], dp[i][j + 1]].max
                       end
          end
        end
        map = Array.new(n)
        i = 0
        j = 0
        while i < n && j < m
          if orig[i] == cur[j]
            map[i] = j
            i += 1
            j += 1
          elsif dp[i + 1][j] >= dp[i][j + 1]
            i += 1
          else
            j += 1
          end
        end
        map
      end

      def log_prob(value)
        Math.log(value.clamp(1e-9, 1.0))
      end

      def change_entry(round, index, from, to, from_prob, to_prob)
        { round: round, index: index, from: from, to: to,
          p_from: from_prob.round(6), p_to: to_prob.round(6) }
      end

      # detect() plus softmax confidence per finding.
      def detect_with_confidence(words)
        ids = tokenizer.encode_words(words)
        align = tokenizer.alignment(words)
        if tokenizer.is_a?(ByteBpe) && ids.length > 512
          # roberta learned positions cap at 514 incl BOS/EOS; beyond the
          # window ORT returns short logits and logits[pos] goes nil
          # (CoNLL-14 long sentences). Training ran at max_len 96 anyway.
          ids = ids.take(512)
          align = align.take(512)
        end
        logits = model.predict({
                                 "input_ids" => [ids],
                                 "attention_mask" => [tokenizer.mask_for(ids)]
                               })["logits"][0]
        per_word = {}
        keep_id = labels.key("$KEEP").to_i
        align.each_with_index do |word_index, pos|
          next if word_index.nil?
          next if per_word.key?(word_index)

          row = logits[pos]
          next if row.nil? # beyond the returned window: no prediction exists

          max = row.max
          exps = row.map { |v| Math.exp(v - max) }
          sum = exps.sum
          best = row.each_with_index.max_by { |v, _| v }[1]
          per_word[word_index] = { label_id: best, confidence: exps[best] / sum,
                                   keep_confidence: exps[keep_id] / sum }
        end
        per_word.filter_map do |index, pred|
          label = labels[pred[:label_id].to_s]
          next if label.nil? || label == "$KEEP"

          { index: index, label: label, confidence: pred[:confidence].round(4),
            keep_confidence: pred[:keep_confidence].round(4) }
        end
      end

      # Apply one label; returns the new token list or nil.
      def apply(label, tokens, index)
        case label
        when /\A\$REPLACE_(.+)\z/ then tokens.dup.tap { |t| t[index] = Regexp.last_match(1) }
        when /\A\$APPEND_(.+)\z/
          out = tokens.dup
          out.insert(index + 1, *Regexp.last_match(1).split)
          out
        when "$DELETE" then tokens.dup.tap { |t| t.delete_at(index) }
        when "$TRANSFORM_VERB_S" then tokens.dup.tap { |t| t[index] = Morphology.inflect_3sg(t[index]) }
        when "$TRANSFORM_VERB_ED"
          tokens.dup.tap { |t| t[index] = inflect_past(t[index]) }
        when "$TRANSFORM_VERB_ING"
          tokens.dup.tap { |t| t[index] = inflect_ing(t[index]) }
        when "$TRANSFORM_VERB_BASE" then tokens.dup.tap { |t| t[index] = Morphology.uninflect_3sg(t[index]) }
        when "$TRANSFORM_CASE_CAPITALIZE" then tokens.dup.tap { |t| t[index] = t[index].capitalize }
        when "$TRANSFORM_CASE_LOWER" then tokens.dup.tap { |t| t[index] = t[index].downcase }
        when /\A\$MERGE_(.+)\z/
          return nil if index + 1 >= tokens.length

          out = tokens.dup
          out[index] = Regexp.last_match(1)
          out.delete_at(index + 1)
          out
        end
      end

      def inflect_past(word)
        base = word.downcase
        ["d", "ed"].each do |suffix|
          stem = base[0...-suffix.length]
          if base.end_with?(suffix) && !stem.empty?
            irregular = Morphology::PAST_OF[base]
            return irregular if irregular
          end
        end
        if base.end_with?("e") then "#{base}d"
        elsif base.match?(/[^aeiou]y\z/) then "#{base[0..-2]}ied"
        else "#{base}ed"
        end
      end

      def inflect_ing(word)
        base = word.downcase
        return "#{base[0..-2]}ing" if base.end_with?("e") && !base.end_with?("ee")
        return "#{base}#{base[-1]}ing" if base.match?(/[aeiou][bcdfgklmnprstvz]\z/) && base.length <= 4

        "#{base}ing"
      end

      def tokenizer
        @tagger.tokenizer
      end

      def model
        @tagger.model
      end

      def labels
        @tagger.labels
      end
    end
  end
end
