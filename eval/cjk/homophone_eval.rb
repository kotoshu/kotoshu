#!/usr/bin/env ruby
# frozen_string_literal: true

# Evaluate the Chinese pinyin/homophone candidate layer on real Chinese
# spelling-error sources:
#
# - CSCD-NS test split (native-speaker errors; 5,000 rows);
# - LCSTS-IME-2M (IME-injected pinyin errors; deterministic stride
#   sample across all parts).
#
# For every edited row the changed span is aligned (common prefix and
# suffix). Three measurements are reported:
#
# 1. character-pair reachability: every changed character pair
#    (wrong -> right) is checked at the strict (tone), toneless and
#    fuzzy pinyin levels;
# 2. character candidates: for each changed pair whose right character
#    is a one-character entry of the variant-pure zh-Hans-CN frequency
#    list, the layer generates one-character candidates from the wrong
#    character and records hit@1 / hit@5 / hit@10 by rank;
# 3. word candidates: for aligned spans of two or more characters whose
#    right form is in the frequency list and needs one or two
#    substitutions, the layer generates words from the wrong span and
#    records hit@1 / hit@5 / hit@10.
#
# The data lives in the private kotoshu/cscd-ns mirror; only aggregate
# counts and rates are written here, never source rows.
#
# Usage:
#   ruby eval/cjk/homophone_eval.rb \
#     --cscd-dir ../cscd-ns/data \
#     --freq-dir ../frequency-list-kelly/data \
#     --out eval/cjk/results.json

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "kotoshu"
require "json"
require "optparse"
require "time"

module CjkEval
  # Alignment helper: strip the common prefix and suffix.
  module Alignment
    module_function

    # @return [Array(String, String)] [wrong_mid, right_mid]
    def span(wrong, right)
      wc = wrong.chars
      rc = right.chars
      max_prefix = [wc.length, rc.length].min
      prefix = 0
      prefix += 1 while prefix < max_prefix && wc[prefix] == rc[prefix]
      suffix = 0
      max_suffix = max_prefix - prefix
      suffix += 1 while suffix < max_suffix &&
          wc[wc.length - 1 - suffix] == rc[rc.length - 1 - suffix]
      [wc[prefix...(wc.length - suffix)].join, rc[prefix...(rc.length - suffix)].join]
    end
  end

  # Homophone candidate evaluation over one dataset sample.
  class HomophoneEval
    LEVELS = %i[strict toneless fuzzy].freeze
    DEFAULT_STRIDE = 100
    MAX_SPAN_LENGTH = 6

    def initialize(freq_dir:, cscd_dir:, stride: DEFAULT_STRIDE)
      @freq_dir = freq_dir
      @cscd_dir = cscd_dir
      @stride = stride
    end

    def run
      words = load_lexicon
      @layers = LEVELS.to_h do |level|
        [level, Kotoshu::Cjk::HomophoneCandidates.new(
          words: words, language: "zh-Hans-CN", level: level
        )]
      end
      @word_count = words.length
      {
        "metadata" => metadata,
        "datasets" => {
          "cscd_ns_test" => evaluate_rows("CSCD-NS test", read_cscd_test),
          "lcsts_ime_2m_sample" => evaluate_rows(
            "LCSTS-IME-2M stride #{@stride}", read_lcsts_sample
          )
        }
      }
    end

    private

    def load_lexicon
      path = File.join(@freq_dir, "zh-Hans-CN.json")
      raise "missing zh-Hans-CN frequency list: #{path}" unless File.exist?(path)

      JSON.parse(File.read(path)).fetch("full_list").map { |e| e["word"].to_s }.uniq
    end

    def read_cscd_test
      path = File.join(@cscd_dir, "cscd-ns", "test.tsv")
      raise "missing CSCD-NS test split: #{path}" unless File.exist?(path)

      File.readlines(path, chomp: true).reject(&:empty?).map { |line| line.split("\t", 3) }
    end

    # Deterministic stride sample across all LCSTS-IME-2M parts.
    def read_lcsts_sample
      dir = File.join(@cscd_dir, "lcsts-ime-2m")
      files = Dir[File.join(dir, "lcsts-ime-2m.tsv.part*")]
      raise "missing LCSTS-IME-2M parts under #{dir}" if files.empty?

      rows = []
      index = 0
      files.each do |path|
        File.foreach(path, chomp: true) do |line|
          index += 1
          next unless ((index - 1) % @stride).zero?
          next if line.empty?

          rows << line.split("\t", 3)
        end
      end
      rows
    end

    def new_coverage
      LEVELS.to_h do |level|
        [level, { evaluated: 0, hits: 0, hit_at_1: 0, hit_at_5: 0, hit_at_10: 0 }]
      end
    end

    def evaluate_rows(name, rows)
      stats = {
        rows_read: rows.length,
        unchanged: 0,
        edited: 0,
        insertion_spans: 0,
        deletion_spans: 0,
        equal_length_spans: 0,
        substitution_counts: Hash.new(0),
        span_reachable: LEVELS.to_h { |level| [level, 0] },
        char_pairs: 0,
        char_reachable: LEVELS.to_h { |level| [level, 0] },
        char_candidates: new_coverage,
        word_spans_in_lexicon: 0,
        word_spans_out_of_lexicon: 0,
        word_spans_over_budget: 0,
        word_candidates: new_coverage,
        latency_ms: 0.0,
        calls: 0
      }

      rows.each do |_label, wrong, right|
        if wrong.nil? || right.nil? || wrong.empty? || right.empty? || wrong == right
          stats[:unchanged] += 1
          next
        end
        stats[:edited] += 1
        wrong_mid, right_mid = Alignment.span(wrong, right)
        if wrong_mid.length != right_mid.length
          if wrong_mid.length > right_mid.length
            stats[:deletion_spans] += 1
          else
            stats[:insertion_spans] += 1
          end
          next
        end
        stats[:equal_length_spans] += 1
        changed = []
        wrong_mid.chars.each_with_index do |ch, idx|
          changed << idx if ch != right_mid[idx]
        end
        n_subs = changed.length
        stats[:substitution_counts][n_subs] += 1

        # 1. Character-pair reachability.
        pair_reach = LEVELS.to_h { |level| [level, true] }
        changed.each do |idx|
          wch = wrong_mid[idx]
          rch = right_mid[idx]
          stats[:char_pairs] += 1
          LEVELS.each do |level|
            layer = @layers[level]
            hit = layer.homophone?(wch, rch)
            pair_reach[level] &&= hit
            stats[:char_reachable][level] += 1 if hit
            next unless n_subs == 1 # character candidates: single-char errors only

            next if layer.rank_of(rch).nil? || rch.length != 1

            entry = stats[:char_candidates][level]
            t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            candidates = layer.candidates(wch, max_substitutions: 1, limit: 10_000)
            stats[:latency_ms] += (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
            stats[:calls] += 1
            entry[:evaluated] += 1
            position = candidates.index { |cand| cand.word == rch }
            next if position.nil?

            rank = position + 1
            entry[:hits] += 1
            entry[:hit_at_1] += 1 if rank <= 1
            entry[:hit_at_5] += 1 if rank <= 5
            entry[:hit_at_10] += 1 if rank <= 10
          end
        end
        LEVELS.each { |level| stats[:span_reachable][level] += 1 if pair_reach[level] }

        # 2. Word/span candidates: spans of two or more characters.
        next if right_mid.length < 2

        if @layers[:strict].rank_of(right_mid).nil?
          stats[:word_spans_out_of_lexicon] += 1
          next
        end
        stats[:word_spans_in_lexicon] += 1
        if n_subs > 2 || wrong_mid.length > MAX_SPAN_LENGTH
          stats[:word_spans_over_budget] += 1
          next
        end
        LEVELS.each do |level|
          layer = @layers[level]
          entry = stats[:word_candidates][level]
          t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          candidates = layer.candidates(wrong_mid, max_substitutions: n_subs, limit: 10_000)
          stats[:latency_ms] += (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
          stats[:calls] += 1
          entry[:evaluated] += 1
          position = candidates.index { |cand| cand.word == right_mid }
          next if position.nil?

          rank = position + 1
          entry[:hits] += 1
          entry[:hit_at_1] += 1 if rank <= 1
          entry[:hit_at_5] += 1 if rank <= 5
          entry[:hit_at_10] += 1 if rank <= 10
        end
      end

      finalize(stats, name)
    end

    def rate(num, den)
      den.zero? ? 0.0 : (num.to_f / den).round(4)
    end

    def coverage(entries)
      LEVELS.to_h do |level|
        e = entries[level]
        [level.to_s, {
          "evaluated" => e[:evaluated],
          "hits" => e[:hits],
          "recall_at_1" => rate(e[:hit_at_1], e[:evaluated]),
          "recall_at_5" => rate(e[:hit_at_5], e[:evaluated]),
          "recall_at_10" => rate(e[:hit_at_10], e[:evaluated])
        }]
      end
    end

    def finalize(stats, name)
      equal = stats[:equal_length_spans]
      {
        "dataset" => name,
        "rows_read" => stats[:rows_read],
        "unchanged" => stats[:unchanged],
        "edited" => stats[:edited],
        "edited_rate" => rate(stats[:edited], stats[:rows_read]),
        "equal_length_spans" => equal,
        "insertion_spans" => stats[:insertion_spans],
        "deletion_spans" => stats[:deletion_spans],
        "substitution_counts" => stats[:substitution_counts].sort.to_h.transform_keys(&:to_s),
        "span_homophone_reachable" => LEVELS.to_h do |level|
          [level.to_s, {
            "count" => stats[:span_reachable][level],
            "rate_of_equal_length" => rate(stats[:span_reachable][level], equal)
          }]
        end,
        "character_pairs" => stats[:char_pairs],
        "character_pair_homophone_rate" => LEVELS.to_h do |level|
          [level.to_s, {
            "count" => stats[:char_reachable][level],
            "rate" => rate(stats[:char_reachable][level], stats[:char_pairs])
          }]
        end,
        "character_candidates_single_change" => coverage(stats[:char_candidates]),
        "word_spans_in_lexicon" => stats[:word_spans_in_lexicon],
        "word_spans_out_of_lexicon" => stats[:word_spans_out_of_lexicon],
        "word_spans_over_substitution_budget" => stats[:word_spans_over_budget],
        "word_candidates" => coverage(stats[:word_candidates]),
        "candidate_latency_ms_mean" => stats[:calls].zero? ? 0.0 : (stats[:latency_ms] / stats[:calls]).round(3)
      }
    end

    def metadata
      {
        "generated_at" => Time.now.utc.iso8601,
        "kotoshu_version" => Kotoshu::VERSION,
        "lexicon" => "kotoshu/frequency-list-kelly data/zh-Hans-CN.json",
        "lexicon_words" => @word_count,
        "variant" => "zh-Hans-CN",
        "pinyin_table" => "lib/kotoshu/data/confusion/pinyin.json (CC-CEDICT pinyin column, CC-BY-SA 4.0)",
        "method" => "error spans aligned by common prefix/suffix; equal-length spans " \
                    "classified at strict/toneless/fuzzy pinyin levels; candidates generated " \
                    "over the variant-pure frequency list ranked by (substitutions, " \
                    "frequency rank); aggregate counts only"
      }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = {
    cscd_dir: File.expand_path("../../../cscd-ns/data", __dir__),
    freq_dir: File.expand_path("../../../frequency-list-kelly/data", __dir__),
    out: File.expand_path("results.json", __dir__),
    stride: CjkEval::HomophoneEval::DEFAULT_STRIDE
  }
  OptionParser.new do |opts|
    opts.banner = "Usage: homophone_eval.rb [options]"
    opts.on("--cscd-dir DIR", "cscd-ns/data directory") { |v| options[:cscd_dir] = v }
    opts.on("--freq-dir DIR", "frequency-list-kelly data directory") { |v| options[:freq_dir] = v }
    opts.on("--stride N", Integer, "LCSTS-IME-2M sampling stride") { |v| options[:stride] = v }
    opts.on("--out FILE", "results JSON output") { |v| options[:out] = v }
  end.parse!

  runner = CjkEval::HomophoneEval.new(
    freq_dir: options[:freq_dir], cscd_dir: options[:cscd_dir], stride: options[:stride]
  )
  report = runner.run
  File.write(options[:out], JSON.pretty_generate(report) + "\n") if options[:out]

  report["datasets"].each do |key, data|
    puts "== #{key}: #{data['dataset']}"
    puts "  rows=#{data['rows_read']} edited=#{data['edited']} equal_len=#{data['equal_length_spans']} " \
         "ins=#{data['insertion_spans']} del=#{data['deletion_spans']}"
    puts "  substitutions=#{data['substitution_counts']}"
    puts "  span_reachable=#{data['span_homophone_reachable'].transform_values { |v| v['rate_of_equal_length'] }}"
    puts "  char_pair_rate=#{data['character_pair_homophone_rate'].transform_values { |v| v['rate'] }} " \
         "(n=#{data['character_pairs']})"
    data["character_candidates_single_change"].each do |level, e|
      puts "  char_candidates #{level}: n=#{e['evaluated']} R@1=#{e['recall_at_1']} " \
           "R@5=#{e['recall_at_5']} R@10=#{e['recall_at_10']}"
    end
    puts "  word_spans in_lexicon=#{data['word_spans_in_lexicon']} " \
         "out_of_lexicon=#{data['word_spans_out_of_lexicon']} over_budget=#{data['word_spans_over_substitution_budget']}"
    data["word_candidates"].each do |level, e|
      puts "  word_candidates #{level}: n=#{e['evaluated']} R@1=#{e['recall_at_1']} " \
           "R@5=#{e['recall_at_5']} R@10=#{e['recall_at_10']}"
    end
    puts "  candidate_latency_ms_mean=#{data['candidate_latency_ms_mean']}"
  end
end
