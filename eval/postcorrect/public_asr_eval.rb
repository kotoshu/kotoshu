#!/usr/bin/env ruby
# frozen_string_literal: true

# Evaluate Kotoshu::Postcorrect (source: :asr) on RED-ACE, a public ASR
# error corpus: Google Cloud Speech-to-Text hypotheses on LibriSpeech
# with reference transcripts and word-level error labels (Gekhman et al.,
# EMNLP 2022; CC-BY-4.0).
#
# The script is in the kotoshu repository; the dataset is not. Point
# --data-dir at a directory holding dev.jsonl and test.jsonl from
# https://huggingface.co/datasets/google/red_ace_asr_error_detection_and_correction
# and --dict-dir at the kotoshu/dictionaries checkout (en/spelling).
#
# Method:
# * Input is the hypothesis words joined by single spaces; the expected
#   text is the reference transcript (`truth`).
# * Hyp words are aligned to reference words with a minimum-edit-distance
#   Levenshtein alignment on lowercased words with leading/trailing
#   punctuation stripped (internal apostrophes kept). The alignment is
#   compared against the dataset's word-level `error_labels` and the
#   agreement rate is reported.
# * Between matches, an aligned block of 1 hyp word -> 2 ref words is a
#   split gold edit and 2 hyp -> 1 ref is a merge gold edit; other blocks
#   yield one gold edit per substitution, deletion (extra hyp word) or
#   insertion (missing ref word).
# * Gold substitutions are classed by the post-corrector contract:
#   nonword_substitution (hyp token is not a dictionary word and the
#   reference word is), realword_substitution (hyp token is a dictionary
#   word), oov_to_oov (reference word is not a dictionary word either),
#   apostrophe_token, short_token. Splits/merges are in scope only when
#   the dictionary gates the corrector applies hold; the rest are
#   classed split_realword / split_other / merge_realword / merge_other.
#   Deletions and insertions are outside the corrector's contract.
# * System edits come from Kotoshu::Postcorrect::Corrector with
#   source: :asr, language: "en", max_edits: 2, edit_sweep: true and no
#   vocabulary (the stock English dictionary the server uses). A gold
#   edit matches a system edit when spans overlap and before/after are
#   equal case-insensitively (one-to-one). Precision/recall/F0.5 are
#   micro over edits; F0.5 = 1.25*P*R / (0.25*P + R). Per-class metrics
#   use the gold class for matches and the system kind's predicted class
#   for false positives (nonword_substitution for edit_sweep, homoglyph,
#   diacritic and ocr_confusion; merge; split).
#
# Usage:
#   ruby eval/postcorrect/public_asr_eval.rb \
#     --data-dir /path/to/red-ace --dict-dir ../dictionaries \
#     --splits dev,test --out eval/postcorrect/red_ace_results.json

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "kotoshu"
require "json"
require "set"
require "optparse"
require "time"

module PostcorrectEval
  # Runs the post-corrector over a RED-ACE split and scores it.
  class PublicAsrEval
    IN_SCOPE = %w[nonword_substitution merge split].freeze

    KIND_CLASS = {
      "edit_sweep" => "nonword_substitution",
      "homoglyph" => "nonword_substitution",
      "diacritic" => "nonword_substitution",
      "ocr_confusion" => "nonword_substitution",
      "merge" => "merge",
      "split" => "split"
    }.freeze

    EDGE_PUNCT = /\A[^[:alnum:]]+|[^[:alnum:]]+\z/

    def initialize(data_dir:, dict_dir:, splits:, out:, limit: nil)
      @data_dir = data_dir
      @dict_dir = dict_dir
      @splits = splits
      @out = out
      @limit = limit
      @lookup_cache = {}
      @fp_pairs = Hash.new(0)
      @missed_pairs = Hash.new(0)
    end

    def run
      load_ms = 0.0
      t0 = now
      @dictionary = load_dictionary
      load_ms = ms_since(t0)
      @corrector = Kotoshu::Postcorrect::Corrector.new(
        source: :asr, language: "en", dictionary: @dictionary,
        vocabulary: nil, max_edits: 2, edit_sweep: true,
        frequency_ranked: false
      )

      results = {}
      first = true
      @splits.each do |split|
        records = read_records(split)
        cold_ms = nil
        if first
          t0 = now
          records.each { |r| @corrector.correct(input_text(r)) }
          cold_ms = ms_since(t0)
          first = false
        end
        results[split] = evaluate_split(split, records, cold_ms, load_ms)
      end

      report = {
        "metadata" => metadata,
        "splits" => results,
        "overall" => combine(results)
      }
      File.write(@out, JSON.pretty_generate(report) + "\n") if @out
      print_tables(report)
      report
    end

    private

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def ms_since(start)
      ((now - start) * 1000.0).round(2)
    end

    def load_dictionary
      dir = File.join(@dict_dir, "en", "spelling")
      dic = File.join(dir, "index.dic")
      aff = File.join(dir, "index.aff")
      unless File.exist?(dic) && File.exist?(aff)
        raise "English dictionary not found under #{dir} (expected index.dic and index.aff)"
      end

      Kotoshu::Dictionary::Hunspell.new(
        dic_path: dic, aff_path: aff, language_code: "en"
      )
    end

    def read_records(split)
      path = File.join(@data_dir, "#{split}.jsonl")
      raise "dataset split not found: #{path} (pass --data-dir)" unless File.exist?(path)

      records = []
      File.foreach(path) do |line|
        next if line.strip.empty?

        records << JSON.parse(line)
        break if @limit && records.length >= @limit
      end
      records
    end

    def input_text(record)
      record["asr_hypothesis"].join(" ")
    end

    def normalize_word(word)
      word.to_s.downcase.gsub(EDGE_PUNCT, "")
    end

    def core_span(raw, token_start)
      prefix = raw[/\A[^[:alnum:]]*/].to_s.length
      suffix = raw[/[^[:alnum:]]*\z/].to_s.length
      core_end = raw.length - suffix
      core = raw[prefix...core_end].to_s
      [token_start + prefix, token_start + prefix + core.length, core]
    end

    def token_positions(words)
      offset = 0
      words.map do |word|
        start = offset
        offset += word.length + 1
        start
      end
    end

    # Minimum-edit-distance alignment of hyp_norm to ref_norm.
    # Returns ops in order: [:match|:sub|:del|:ins, hyp_index, ref_index].
    def align(hyp_norm, ref_norm)
      n = hyp_norm.length
      m = ref_norm.length
      dp = Array.new(n + 1) { Array.new(m + 1, 0) }
      (0..n).each { |i| dp[i][0] = i }
      (0..m).each { |j| dp[0][j] = j }
      (1..n).each do |i|
        hi = hyp_norm[i - 1]
        (1..m).each do |j|
          cost = hi == ref_norm[j - 1] ? 0 : 1
          dp[i][j] = [dp[i - 1][j - 1] + cost, dp[i - 1][j] + 1, dp[i][j - 1] + 1].min
        end
      end
      ops = []
      i = n
      j = m
      while i.positive? || j.positive?
        if i.positive? && j.positive?
          cost = hyp_norm[i - 1] == ref_norm[j - 1] ? 0 : 1
          if dp[i][j] == dp[i - 1][j - 1] + cost
            ops << [cost.zero? ? :match : :sub, i - 1, j - 1]
            i -= 1
            j -= 1
            next
          end
        end
        if i.positive? && dp[i][j] == dp[i - 1][j] + 1
          ops << [:del, i - 1, nil]
          i -= 1
        else
          ops << [:ins, nil, j - 1]
          j -= 1
        end
      end
      ops.reverse
    end

    def valid_word?(text)
      return false if text.nil? || text.empty?

      @lookup_cache.fetch(text) do
        ok = @dictionary.lookup?(text)
        if !ok && text.downcase != text
          ok = @dictionary.lookup?(text.downcase)
        end
        cap = text.capitalize
        ok = @dictionary.lookup?(cap) if !ok && cap != text
        @lookup_cache[text] = ok
      end
    end

    # Build gold edits and alignment statistics for one record.
    def gold_edits(record)
      hyp = record["asr_hypothesis"]
      refs = record["truth"].split(/\s+/)
      hyp_norm = hyp.map { |w| normalize_word(w) }
      ref_norm = refs.map { |w| normalize_word(w) }
      ops = align(hyp_norm, ref_norm)
      starts = token_positions(hyp)
      cores = hyp.each_with_index.map { |w, idx| core_span(w, starts[idx]) }

      predicted = Array.new(hyp.length, 0)
      ops.each { |op, hi, _ri| predicted[hi] = 1 if %i[sub del].include?(op) }
      labels = Array.new(record["error_labels"].length, 0)
      record["error_labels"].each_with_index { |v, idx| labels[idx] = 1 if v.to_s == "1" }
      agreement = predicted.zip(labels).count { |a, b| a == b }

      edits = []
      block = []
      input = input_text(record)
      flush = lambda do
        edits.concat(block_edits(block, input, hyp, refs, cores)) unless block.empty?
        block = []
      end
      ops.each do |op, hi, ri|
        if op == :match
          flush.call
        else
          block << [op, hi, ri]
        end
      end
      flush.call

      [edits, {
        "hyp_words" => hyp.length,
        "ref_words" => refs.length,
        "error_label_ones" => labels.sum,
        "alignment_agree_words" => agreement,
        "alignment_agreement" => (agreement.to_f / hyp.length).round(4)
      }]
    end

    def block_edits(block, input, hyp, refs, cores)
      hyp_idx = block.filter_map { |_op, hi, _ri| hi }
      ref_idx = block.filter_map { |_op, _hi, ri| ri }
      if hyp_idx.length == 1 && ref_idx.length == 2
        return [split_gold(hyp_idx.first, ref_idx, refs, cores)]
      end
      if hyp_idx.length == 2 && ref_idx.length == 1
        return [merge_gold(hyp_idx, ref_idx.first, input, refs, cores)]
      end

      block.filter_map do |op, hi, ri|
        case op
        when :sub then substitution_gold(hi, ri, refs, cores)
        when :del then deletion_gold(hi, cores)
        when :ins then insertion_gold(ri, refs)
        end
      end
    end

    def substitution_gold(hi, ri, refs, cores)
      start_c, end_c, core = cores[hi]
      after = refs[ri]
      cls =
        if core.empty? then "punctuation_token"
        elsif core.include?("'") then "apostrophe_token"
        elsif core.length < 2 then "short_token"
        elsif valid_word?(core) then "realword_substitution"
        elsif valid_word?(after) then "nonword_substitution"
        else "oov_to_oov"
        end
      {
        "class" => cls, "start" => start_c, "end" => end_c,
        "before" => core, "after" => after, "in_scope" => IN_SCOPE.include?(cls)
      }
    end

    def split_gold(hi, ref_idx, refs, cores)
      start_c, end_c, core = cores[hi]
      after = ref_idx.map { |ri| refs[ri] }.join(" ")
      cls =
        if core.include?("'") then "apostrophe_token"
        elsif valid_word?(core) then "split_realword"
        elsif core.length >= 5 &&
              ref_idx.all? { |ri| refs[ri].length >= 2 && valid_word?(refs[ri]) }
          "split"
        else "split_other"
        end
      {
        "class" => cls, "start" => start_c, "end" => end_c,
        "before" => core, "after" => after, "in_scope" => IN_SCOPE.include?(cls)
      }
    end

    def merge_gold(hyp_idx, ri, input, refs, cores)
      s1, e1, core1 = cores[hyp_idx[0]]
      s2, e2, core2 = cores[hyp_idx[1]]
      after = refs[ri]
      gap = input[e1...s2].to_s
      joined = core1 + core2
      cls =
        if core1.include?("'") || core2.include?("'") then "apostrophe_token"
        elsif gap == " " && joined.length >= 4 && valid_word?(joined) &&
              !(valid_word?(core1) && valid_word?(core2))
          "merge"
        elsif valid_word?(core1) && valid_word?(core2) then "merge_realword"
        else "merge_other"
        end
      {
        "class" => cls, "start" => s1, "end" => e2,
        "before" => "#{core1} #{core2}", "after" => after,
        "in_scope" => IN_SCOPE.include?(cls)
      }
    end

    def deletion_gold(hi, cores)
      start_c, end_c, core = cores[hi]
      {
        "class" => "deletion_extra", "start" => start_c, "end" => end_c,
        "before" => core, "after" => "", "in_scope" => false
      }
    end

    def insertion_gold(ri, refs)
      {
        "class" => "insertion_missing", "start" => 0, "end" => 0,
        "before" => "", "after" => refs[ri], "in_scope" => false
      }
    end

    def evaluate_split(split, records, cold_ms, load_ms)
      stats = new_stats
      timings = []
      records.each do |record|
        input = input_text(record)
        gold, align_stats = gold_edits(record)
        t0 = now
        result = @corrector.correct(input)
        timings << ms_since(t0)
        score_item(record, input, gold, align_stats, result, stats)
      end
      finalize_stats(stats, timings, cold_ms, load_ms, split)
    end

    def new_stats
      {
        "items" => 0, "hyp_words" => 0, "ref_words" => 0,
        "error_label_ones" => 0, "alignment_agree_words" => 0,
        "gold_errors" => 0, "system_edits" => 0, "matched" => 0,
        "in_scope_gold" => 0, "in_scope_matched" => 0,
        "exact_items" => 0, "clean_items" => 0, "clean_items_with_edits" => 0,
        "clean_false_positive_edits" => 0, "clean_system_edits" => 0,
        "by_class" => Hash.new { |h, k| h[k] = { "gold" => 0, "matched" => 0, "predicted" => 0, "false_positives" => 0 } },
        "by_kind" => Hash.new { |h, k| h[k] = { "edits" => 0, "matched" => 0 } }
      }
    end

    def score_item(record, input, gold, align_stats, result, stats)
      stats["items"] += 1
      stats["hyp_words"] += align_stats["hyp_words"]
      stats["ref_words"] += align_stats["ref_words"]
      stats["error_label_ones"] += align_stats["error_label_ones"]
      stats["alignment_agree_words"] += align_stats["alignment_agree_words"]
      stats["gold_errors"] += gold.length
      stats["system_edits"] += result.edits.length
      stats["in_scope_gold"] += gold.count { |g| g["in_scope"] }

      exact = normalized_words(result.corrected) == normalized_words(record["truth"])
      stats["exact_items"] += 1 if exact
      clean = gold.empty?
      if clean
        stats["clean_items"] += 1
        stats["clean_items_with_edits"] += 1 unless result.edits.empty?
        stats["clean_system_edits"] += result.edits.length
        stats["clean_false_positive_edits"] += result.edits.length
      end

      result.edits.each do |edit|
        kind = edit.kind.to_s
        pred_class = KIND_CLASS.fetch(kind, kind)
        stats["by_kind"][kind]["edits"] += 1
        stats["by_class"][pred_class]["predicted"] += 1
      end

      used = Set.new
      gold.each do |g|
        cls = g["class"]
        stats["by_class"][cls]["gold"] += 1
        match_index = result.edits.each_index.find do |idx|
          next false if used.include?(idx)

          edit = result.edits[idx]
          overlap = edit.char_start < g["end"] && edit.char_end > g["start"]
          overlap &&
            edit.before.downcase == g["before"].downcase &&
            edit.after.downcase == g["after"].downcase
        end
        if match_index.nil?
          key = "#{cls}|#{g['before']}|#{g['after']}"
          @missed_pairs[key] += 1
          next
        end

        used << match_index
        edit = result.edits[match_index]
        stats["matched"] += 1
        stats["in_scope_matched"] += 1 if g["in_scope"]
        stats["by_class"][cls]["matched"] += 1
        stats["by_kind"][edit.kind.to_s]["matched"] += 1
      end

      result.edits.each_with_index do |edit, idx|
        next if used.include?(idx)

        kind = edit.kind.to_s
        pred_class = KIND_CLASS.fetch(kind, kind)
        stats["by_class"][pred_class]["false_positives"] += 1
        key = "#{kind}|#{edit.before}|#{edit.after}"
        @fp_pairs[key] += 1
      end
    end

    def normalized_words(text)
      text.to_s.split(/\s+/).filter_map do |word|
        core = word.downcase.gsub(EDGE_PUNCT, "")
        core unless core.empty?
      end
    end

    def ratio(num, den)
      return 0.0 if den.zero?

      (num.to_f / den).round(4)
    end

    def f_beta(precision, recall, beta)
      return 0.0 if precision.zero? || recall.zero?

      b2 = beta * beta
      (((1 + b2) * precision * recall) / ((b2 * precision) + recall)).round(4)
    end

    def finalize_stats(s, timings, cold_ms, load_ms, split)
      matched = s["matched"]
      precision = ratio(matched, s["system_edits"])
      recall = ratio(matched, s["gold_errors"])
      in_scope_recall = ratio(s["in_scope_matched"], s["in_scope_gold"])
      by_class = s["by_class"].to_h do |cls, entry|
        gold = entry["gold"]
        matched_cls = entry["matched"]
        predicted = entry["predicted"]
        class_precision = predicted.zero? ? nil : ratio(matched_cls, predicted)
        class_recall = ratio(matched_cls, gold)
        [cls, {
          "gold" => gold,
          "matched" => matched_cls,
          "recall" => class_recall,
          "predicted_edits" => predicted,
          "false_positives" => entry["false_positives"],
          "precision" => class_precision,
          "f0.5" => class_precision.nil? ? 0.0 : f_beta(class_precision, class_recall, 0.5),
          "in_scope" => IN_SCOPE.include?(cls)
        }]
      end
      by_kind = s["by_kind"].to_h do |kind, entry|
        [kind, entry.merge(
          "precision" => ratio(entry["matched"], entry["edits"]),
          "predicted_class" => KIND_CLASS.fetch(kind, kind)
        )]
      end
      {
        "items" => s["items"],
        "hyp_words" => s["hyp_words"],
        "ref_words" => s["ref_words"],
        "alignment" => {
          "error_label_ones" => s["error_label_ones"],
          "agree_words" => s["alignment_agree_words"],
          "agreement" => ratio(s["alignment_agree_words"], s["hyp_words"])
        },
        "gold_errors" => s["gold_errors"],
        "in_scope_gold" => s["in_scope_gold"],
        "in_scope_matched" => s["in_scope_matched"],
        "system_edits" => s["system_edits"],
        "matched" => matched,
        "precision" => precision,
        "recall" => recall,
        "f1" => f_beta(precision, recall, 1.0),
        "f0.5" => f_beta(precision, recall, 0.5),
        "in_scope_recall" => in_scope_recall,
        "in_scope_f0.5" => f_beta(precision, in_scope_recall, 0.5),
        "exact_items" => s["exact_items"],
        "exact_match" => ratio(s["exact_items"], s["items"]),
        "clean_items" => s["clean_items"],
        "clean_items_with_edits" => s["clean_items_with_edits"],
        "clean_system_edits" => s["clean_system_edits"],
        "clean_false_positive_edits" => s["clean_false_positive_edits"],
        "by_class" => by_class.sort.to_h,
        "by_kind" => by_kind.sort.to_h,
        "latency" => {
          "dictionary_load_ms" => load_ms,
          "cold_pass_ms" => cold_ms,
          "warm_mean_ms" => (timings.sum / timings.length).round(4),
          "warm_total_ms" => timings.sum.round(2)
        }
      }
    end

    def combine(results)
      return {} if results.empty?

      splits = results.values
      sum = lambda do |key|
        splits.sum { |s| s[key] }
      end
      matched = sum.call("matched")
      system_edits = sum.call("system_edits")
      gold = sum.call("gold_errors")
      precision = ratio(matched, system_edits)
      recall = ratio(matched, gold)
      in_scope_gold = sum.call("in_scope_gold")
      in_scope_matched = sum.call("in_scope_matched")
      in_scope_recall = ratio(in_scope_matched, in_scope_gold)
      classes = splits.flat_map { |s| s["by_class"].keys }.uniq.sort
      by_class = classes.to_h do |cls|
        entries = splits.map do |s|
          c = s["by_class"][cls] || {}
          [c["gold"].to_i, c["matched"].to_i, c["predicted_edits"].to_i, c["false_positives"].to_i]
        end
        gold_c = entries.sum { |e| e[0] }
        matched_c = entries.sum { |e| e[1] }
        predicted = entries.sum { |e| e[2] }
        fps = entries.sum { |e| e[3] }
        class_precision = predicted.zero? ? nil : ratio(matched_c, predicted)
        class_recall = ratio(matched_c, gold_c)
        [cls, {
          "gold" => gold_c, "matched" => matched_c, "recall" => class_recall,
          "predicted_edits" => predicted, "false_positives" => fps,
          "precision" => class_precision,
          "f0.5" => class_precision.nil? ? 0.0 : f_beta(class_precision, class_recall, 0.5),
          "in_scope" => IN_SCOPE.include?(cls)
        }]
      end
      kinds = splits.flat_map { |s| s["by_kind"].keys }.uniq.sort
      by_kind = kinds.to_h do |kind|
        edits = splits.sum { |s| (s["by_kind"][kind] || {})["edits"].to_i }
        matched_k = splits.sum { |s| (s["by_kind"][kind] || {})["matched"].to_i }
        [kind, {
          "edits" => edits, "matched" => matched_k,
          "precision" => ratio(matched_k, edits),
          "predicted_class" => KIND_CLASS.fetch(kind, kind)
        }]
      end
      {
        "items" => sum.call("items"),
        "hyp_words" => sum.call("hyp_words"),
        "ref_words" => sum.call("ref_words"),
        "alignment" => {
          "error_label_ones" => splits.sum { |s| s["alignment"]["error_label_ones"] },
          "agree_words" => splits.sum { |s| s["alignment"]["agree_words"] },
          "agreement" => ratio(
            splits.sum { |s| s["alignment"]["agree_words"] }, sum.call("hyp_words")
          )
        },
        "gold_errors" => gold,
        "in_scope_gold" => in_scope_gold,
        "in_scope_matched" => in_scope_matched,
        "system_edits" => system_edits,
        "matched" => matched,
        "precision" => precision,
        "recall" => recall,
        "f1" => f_beta(precision, recall, 1.0),
        "f0.5" => f_beta(precision, recall, 0.5),
        "in_scope_recall" => in_scope_recall,
        "in_scope_f0.5" => f_beta(precision, in_scope_recall, 0.5),
        "exact_items" => sum.call("exact_items"),
        "exact_match" => ratio(sum.call("exact_items"), sum.call("items")),
        "clean_items" => sum.call("clean_items"),
        "clean_items_with_edits" => sum.call("clean_items_with_edits"),
        "clean_system_edits" => sum.call("clean_system_edits"),
        "clean_false_positive_edits" => sum.call("clean_false_positive_edits"),
        "by_class" => by_class,
        "by_kind" => by_kind,
        "top_false_positives" => top_pairs(@fp_pairs, 30),
        "top_missed_gold" => top_pairs(@missed_pairs, 30)
      }
    end

    def top_pairs(counter, limit)
      counter.sort_by { |key, count| [-count, key] }.first(limit).map do |key, count|
        parts = key.split("|", 3)
        if parts.length == 3
          { "field" => parts[0], "before" => parts[1], "after" => parts[2], "count" => count }
        else
          { "key" => key, "count" => count }
        end
      end
    end

    def metadata
      {
        "generated_at" => Time.now.utc.iso8601,
        "kotoshu_version" => Kotoshu::VERSION,
        "ruby_version" => RUBY_VERSION,
        "platform" => RUBY_PLATFORM,
        "dataset" => {
          "name" => "RED-ACE (google/red_ace_asr_error_detection_and_correction)",
          "url" => "https://huggingface.co/datasets/google/red_ace_asr_error_detection_and_correction",
          "licence" => "CC-BY-4.0",
          "citation" => "Gekhman et al., RED-ACE: Robust Error Detection for ASR using Confidence Embeddings, EMNLP 2022; Panayotov et al., LibriSpeech, 2015",
          "splits" => @splits.map { |s| "#{s}.jsonl" },
          "description" => "Google Cloud Speech-to-Text hypotheses (default and video models) on LibriSpeech with reference transcripts (truth) and word-level error labels"
        },
        "dictionary" => {
          "language" => "en",
          "source" => "kotoshu/dictionaries en/spelling (dictionary-en 4.0.0, SCOWL en_US size 60)",
          "licence" => "MIT AND BSD (see en/spelling/license in kotoshu/dictionaries)",
          "stems" => @dictionary.words.length
        },
        "settings" => {
          "source" => "asr", "language" => "en", "max_edits" => 2,
          "edit_sweep" => true, "frequency_ranked" => false, "vocabulary" => []
        },
        "limit" => @limit,
        "method" => "input = asr_hypothesis joined by single spaces; minimum-edit-distance " \
                    "word alignment on lowercased words with edge punctuation stripped; " \
                    "1->2 blocks are split gold edits, 2->1 blocks merge gold edits, other " \
                    "blocks give substitution/deletion/insertion gold edits; span-overlap + " \
                    "case-insensitive exact before/after matching one-to-one; micro " \
                    "precision/recall/F0.5 (F0.5 = 1.25*P*R/(0.25*P+R)); exact = corrected " \
                    "and reference have the same normalized word sequence; per-class " \
                    "precision counts a false-positive edit under its kind's class; the " \
                    "corrector runs with the stock English Hunspell dictionary and no " \
                    "vocabulary; real-word corrections are disabled by the gem"
      }
    end

    def print_tables(report)
      puts "| split | items | gold | sys edits | matched | P | R | F0.5 | F1 | in-scope R | exact | clean FP | warm ms |"
      puts "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
      report["splits"].each do |split, s|
        puts format(
          "| %s | %d | %d | %d | %d | %.4f | %.4f | %.4f | %.4f | %.4f | %.4f | %d/%d | %.3f |",
          split, s["items"], s["gold_errors"], s["system_edits"], s["matched"],
          s["precision"], s["recall"], s["f0.5"], s["f1"], s["in_scope_recall"],
          s["exact_match"], s["clean_false_positive_edits"], s["clean_items"],
          s["latency"]["warm_mean_ms"]
        )
      end
      o = report["overall"]
      puts format(
        "| **overall** | %d | %d | %d | %d | %.4f | %.4f | %.4f | %.4f | %.4f | %.4f | %d/%d | - |",
        o["items"], o["gold_errors"], o["system_edits"], o["matched"],
        o["precision"], o["recall"], o["f0.5"], o["f1"], o["in_scope_recall"],
        o["exact_match"], o["clean_false_positive_edits"], o["clean_items"]
      )
      puts
      puts "| gold class | in scope | gold | matched | recall | predicted edits | FP | precision | F0.5 |"
      puts "|---|---|---:|---:|---:|---:|---:|---:|---:|"
      o["by_class"].each do |cls, c|
        puts format(
          "| %s | %s | %d | %d | %.4f | %d | %d | %s | %.4f |",
          cls, c["in_scope"] ? "yes" : "no", c["gold"], c["matched"], c["recall"],
          c["predicted_edits"], c["false_positives"],
          c["precision"].nil? ? "-" : format("%.4f", c["precision"]), c["f0.5"]
        )
      end
      puts
      puts "| system kind | edits | matched | precision | class |"
      puts "|---|---:|---:|---:|---|"
      o["by_kind"].each do |kind, k|
        puts format("| %s | %d | %d | %.4f | %s |",
                    kind, k["edits"], k["matched"], k["precision"], k["predicted_class"])
      end
      puts
      puts format("alignment agreement with RED-ACE error_labels: %.4f (%d/%d hyp words)",
                  o["alignment"]["agreement"], o["alignment"]["agree_words"], o["hyp_words"])
    end
  end
end

if $PROGRAM_NAME == __FILE__
  repo_parent = File.expand_path("../../..", __dir__)
  options = {
    dict_dir: File.join(repo_parent, "dictionaries"),
    splits: %w[dev test],
    out: File.expand_path("red_ace_results.json", __dir__),
    limit: nil
  }
  OptionParser.new do |opts|
    opts.banner = "Usage: public_asr_eval.rb --data-dir DIR [options]"
    opts.on("--data-dir DIR", "directory holding dev.jsonl and test.jsonl") { |v| options[:data_dir] = v }
    opts.on("--dict-dir DIR", "kotoshu/dictionaries checkout") { |v| options[:dict_dir] = v }
    opts.on("--splits LIST", "comma-separated splits (default dev,test)") do |v|
      options[:splits] = v.split(",").map(&:strip).reject(&:empty?)
    end
    opts.on("--out FILE", "results JSON output") { |v| options[:out] = v }
    opts.on("--limit N", Integer, "evaluate the first N records per split") { |v| options[:limit] = v }
  end.parse!

  abort "pass --data-dir DIR holding dev.jsonl and test.jsonl (RED-ACE)" unless options[:data_dir]

  runner = PostcorrectEval::PublicAsrEval.new(
    data_dir: options[:data_dir], dict_dir: options[:dict_dir],
    splits: options[:splits], out: options[:out], limit: options[:limit]
  )
  runner.run
end
