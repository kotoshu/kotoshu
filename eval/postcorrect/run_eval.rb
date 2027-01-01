#!/usr/bin/env ruby
# frozen_string_literal: true

# Evaluate Kotoshu::Postcorrect on the synthetic ASR/OCR fixtures.
#
# Matching: a gold error matches a system edit when the character spans
# overlap and both the before and after strings are equal. Metrics are
# micro precision / recall / F1 over edits, exact-match rate over items
# (corrected text equals expected), per-class recall, per-kind
# precision, and clean-control false positives.
#
# Usage:
#   ruby eval/postcorrect/run_eval.rb \
#     --freq-dir ../frequency-list-kelly/data --dict-dir ../dictionaries \
#     --fixtures eval/postcorrect/fixtures \
#     --out eval/postcorrect/results.json

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "kotoshu"
require "json"
require "set"
require "optparse"
require "time"
require_relative "lexicon"

module PostcorrectEval
  # Runs the corrector over every fixture file and writes the report.
  class Runner
    CLEAN_CLASSES = %w[clean clean_realword].freeze

    def initialize(fixtures_dir:, freq_dir:, dict_dir:, out:)
      @fixtures_dir = fixtures_dir
      @freq_dir = freq_dir
      @dict_dir = dict_dir
      @out = out
      @lexicons = {}
      @dictionaries = {}
      @lexicon_stats = {}
      @class_totals = Hash.new { |h, k| h[k] = { "gold" => 0, "matched" => 0 } }
      @kind_totals = Hash.new { |h, k| h[k] = { "edits" => 0, "matched" => 0 } }
      @overall = {
        "items" => 0, "gold_errors" => 0, "system_edits" => 0, "matched" => 0,
        "exact_items" => 0, "clean_items" => 0, "clean_false_positive_edits" => 0,
        "gold_in_alternatives" => 0
      }
      @latencies = []
    end

    def run
      files = Dir[File.join(@fixtures_dir, "*.jsonl")]
      raise "no fixture files under #{@fixtures_dir}" if files.empty?

      fixtures = {}
      files.each do |path|
        name = File.basename(path, ".jsonl")
        records = File.readlines(path, chomp: true).reject(&:empty?).map { |line| JSON.parse(line) }
        fixtures[name] = evaluate_fixture(name, records)
      end

      report = {
        "metadata" => metadata(files),
        "fixtures" => fixtures,
        "overall" => overall_report
      }
      File.write(@out, JSON.pretty_generate(report) + "\n") if @out
      print_tables(fixtures, report["overall"])
      report
    end

    private

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def ms_since(start)
      ((now - start) * 1000.0).round(2)
    end

    def evaluate_fixture(name, records)
      by_pair = records.group_by { |r| [r["language"], r["source"]] }
      raise "#{name}: expected one language/source pair, got #{by_pair.keys.inspect}" if by_pair.length != 1

      (language, source), items = by_pair.first
      lexicon_ms = 0
      unless @lexicons.key?(language)
        t0 = now
        words = Lexicon.load_words(language, freq_dir: @freq_dir, dict_dir: @dict_dir)
        lexicon_ms = ms_since(t0)
        @lexicons[language] = words
        @lexicon_stats[language] = Lexicon.provenance(
          language, freq_dir: @freq_dir, dict_dir: @dict_dir
        ).merge("words" => words.length)
      end
      words = @lexicons[language]
      dict_build_ms = 0
      unless @dictionaries.key?(language)
        t0 = now
        @dictionaries[language] = Kotoshu::Dictionary::PlainText.from_words(
          words, language_code: language
        )
        dict_build_ms = ms_since(t0)
      end
      dictionary = @dictionaries[language]
      corrector = Kotoshu::Postcorrect::Corrector.new(
        source: source.to_sym, language: language, dictionary: dictionary,
        frequency_ranked: true
      )

      # One untimed pass builds the lazy indices (edit sweep, folded
      # dictionary, word ranks); the timed pass measures warm latency.
      t0 = now
      items.each { |item| corrector.correct(item["input"]) }
      cold_pass_ms = ms_since(t0)

      stats = new_stats(items)
      timings = []
      items.each do |item|
        t0 = now
        result = corrector.correct(item["input"])
        timings << ms_since(t0)
        score_item(item, result, stats)
      end
      stats[:latency] = latency_stats(timings, lexicon_ms, dict_build_ms, cold_pass_ms)
      @latencies.concat(timings)
      finalize_stats(stats)
    end

    def new_stats(items)
      {
        items: items.length,
        classes: items.group_by { |i| i["class"] }.transform_values(&:length),
        gold_errors: 0,
        system_edits: 0,
        matched: 0,
        exact_items: 0,
        clean_items: 0,
        clean_false_positive_edits: 0,
        gold_in_alternatives: 0,
        by_class: Hash.new { |h, k| h[k] = { "gold" => 0, "matched" => 0 } },
        by_kind: Hash.new { |h, k| h[k] = { "edits" => 0, "matched" => 0 } }
      }
    end

    def score_item(item, result, stats)
      gold = item["errors"] || []
      edits = result.edits
      stats[:gold_errors] += gold.length
      stats[:system_edits] += edits.length
      stats[:exact_items] += 1 if result.corrected == item["expected"]
      clean = CLEAN_CLASSES.include?(item["class"])
      stats[:clean_items] += 1 if clean
      stats[:clean_false_positive_edits] += edits.length if clean && gold.empty?

      edits.each do |edit|
        entry = stats[:by_kind][edit.kind.to_s]
        entry["edits"] += 1
        @kind_totals[edit.kind.to_s]["edits"] += 1
      end

      used = Set.new
      gold.each do |g|
        cls = g["class"]
        stats[:by_class][cls]["gold"] += 1
        @class_totals[cls]["gold"] += 1
        match_index = edits.each_index.find do |idx|
          next false if used.include?(idx)

          edit = edits[idx]
          overlap = edit.char_start < g["end"] && edit.char_end > g["start"]
          overlap && edit.before == g["before"] && edit.after == g["after"]
        end
        if match_index.nil?
          alt = edits.any? do |edit|
            overlap = edit.char_start < g["end"] && edit.char_end > g["start"]
            overlap && edit.alternatives.any? { |a| a[:text] == g["after"] }
          end
          if alt
            stats[:gold_in_alternatives] += 1
            @overall["gold_in_alternatives"] += 1
          end
          next
        end

        used << match_index
        edit = edits[match_index]
        stats[:matched] += 1
        stats[:by_class][cls]["matched"] += 1
        @class_totals[cls]["matched"] += 1
        stats[:by_kind][edit.kind.to_s]["matched"] += 1
        @kind_totals[edit.kind.to_s]["matched"] += 1
      end

      @overall["items"] += 1
      @overall["gold_errors"] += gold.length
      @overall["system_edits"] += edits.length
      @overall["exact_items"] += 1 if result.corrected == item["expected"]
      if clean && gold.empty?
        @overall["clean_items"] += 1
        @overall["clean_false_positive_edits"] += edits.length
      end
    end

    def latency_stats(timings, lexicon_ms, dict_build_ms, cold_pass_ms)
      {
        "lexicon_load_ms" => lexicon_ms,
        "dictionary_build_ms" => dict_build_ms,
        "cold_pass_ms" => cold_pass_ms,
        "warm_mean_ms" => (timings.sum / timings.length).round(2),
        "warm_total_ms" => timings.sum.round(2)
      }
    end

    def ratio(numerator, denominator)
      return 0.0 if denominator.zero?

      (numerator.to_f / denominator).round(4)
    end

    def finalize_stats(stats)
      matched = stats[:matched]
      stats[:precision] = ratio(matched, stats[:system_edits])
      stats[:recall] = ratio(matched, stats[:gold_errors])
      p_rec = stats[:precision]
      r_rec = stats[:recall]
      stats[:f1] = (p_rec + r_rec).zero? ? 0.0 : (2 * p_rec * r_rec / (p_rec + r_rec)).round(4)
      stats[:exact_match] = ratio(stats[:exact_items], stats[:items])
      stats[:by_class] = stats[:by_class].to_h do |cls, entry|
        [cls, entry.merge("recall" => ratio(entry["matched"], entry["gold"]))]
      end
      stats[:by_kind] = stats[:by_kind].to_h do |kind, entry|
        [kind, entry.merge("precision" => ratio(entry["matched"], entry["edits"]))]
      end
      stats
    end

    def overall_report
      # recompute overall matched from class totals (score_item only
      # accumulates the shared fields)
      matched = @class_totals.values.sum { |e| e["matched"] }
      @overall["matched"] = matched
      precision = ratio(matched, @overall["system_edits"])
      recall = ratio(matched, @overall["gold_errors"])
      f1 = (precision + recall).zero? ? 0.0 : (2 * precision * recall / (precision + recall)).round(4)
      alt_covered = @overall["gold_in_alternatives"]
      {
        "items" => @overall["items"],
        "gold_errors" => @overall["gold_errors"],
        "system_edits" => @overall["system_edits"],
        "matched" => matched,
        "precision" => precision,
        "recall" => recall,
        "f1" => f1,
        "gold_in_alternatives" => alt_covered,
        "top3_coverage" => ratio(matched + alt_covered, @overall["gold_errors"]),
        "exact_items" => @overall["exact_items"],
        "exact_match" => ratio(@overall["exact_items"], @overall["items"]),
        "clean_items" => @overall["clean_items"],
        "clean_false_positive_edits" => @overall["clean_false_positive_edits"],
        "warm_mean_ms" => (@latencies.sum / @latencies.length).round(2),
        "by_class" => @class_totals.to_h do |cls, entry|
          [cls, entry.merge("recall" => ratio(entry["matched"], entry["gold"]))]
        end,
        "by_kind" => @kind_totals.to_h do |kind, entry|
          [kind, entry.merge("precision" => ratio(entry["matched"], entry["edits"]))]
        end
      }
    end

    def metadata(files)
      manifest = File.join(@fixtures_dir, "manifest.json")
      seed = File.exist?(manifest) ? JSON.parse(File.read(manifest))["seed"] : nil
      {
        "generated_at" => Time.now.utc.iso8601,
        "kotoshu_version" => Kotoshu::VERSION,
        "ruby_version" => RUBY_VERSION,
        "platform" => RUBY_PLATFORM,
        "fixture_files" => files.map { |f| File.basename(f) },
        "fixture_generator" => "eval/postcorrect/build_fixtures.rb",
        "seed" => seed,
        "method" => "synthetic ASR/OCR noise over lexicon words: one edit per item " \
                    "(context words are valid lexicon words), plus clean and clean_realword " \
                    "controls; span-overlap + exact before/after matching; micro P/R/F1; " \
                    "top3_coverage counts gold edits matched by the chosen edit or present " \
                    "in its up-to-three alternatives; latency is a warm second pass",
        "lexicon" => @lexicon_stats
      }
    end

    def print_tables(fixtures, overall)
      puts "| fixture | items | gold | edits | P | R | F1 | exact | clean FP | cold ms | warm ms |"
      puts "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
      fixtures.each do |name, s|
        puts format("| %s | %d | %d | %d | %.4f | %.4f | %.4f | %.4f | %d/%d | %.0f | %.2f |",
                    name, s[:items], s[:gold_errors], s[:system_edits], s[:precision],
                    s[:recall], s[:f1], s[:exact_match],
                    s[:clean_false_positive_edits], s[:clean_items],
                    s[:latency]["cold_pass_ms"], s[:latency]["warm_mean_ms"])
      end
      puts format("| **overall** | %d | %d | %d | %.4f | %.4f | %.4f | %.4f | %d/%d | - | %.2f |",
                  overall["items"], overall["gold_errors"], overall["system_edits"],
                  overall["precision"], overall["recall"], overall["f1"],
                  overall["exact_match"], overall["clean_false_positive_edits"],
                  overall["clean_items"], overall["warm_mean_ms"])
      puts
      puts format("top-3 candidate coverage: %.4f (%d matched + %d in alternatives of %d gold errors)",
                  overall["top3_coverage"], overall["matched"],
                  overall["gold_in_alternatives"], overall["gold_errors"])
      puts
      puts "| gold class | gold | matched | recall |"
      puts "|---|---:|---:|---:|"
      overall["by_class"].sort.each do |cls, entry|
        puts format("| %s | %d | %d | %.4f |", cls, entry["gold"], entry["matched"], entry["recall"])
      end
      puts
      puts "| system kind | edits | matched | precision |"
      puts "|---|---:|---:|---:|"
      overall["by_kind"].sort.each do |kind, entry|
        puts format("| %s | %d | %d | %.4f |", kind, entry["edits"], entry["matched"], entry["precision"])
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = {
    fixtures_dir: File.expand_path("fixtures", __dir__),
    freq_dir: PostcorrectEval::Lexicon::DEFAULT_FREQ_DIR,
    dict_dir: PostcorrectEval::Lexicon::DEFAULT_DICT_DIR,
    out: File.expand_path("results.json", __dir__)
  }
  OptionParser.new do |opts|
    opts.banner = "Usage: run_eval.rb [options]"
    opts.on("--freq-dir DIR", "frequency-list-kelly data directory") { |v| options[:freq_dir] = v }
    opts.on("--dict-dir DIR", "dictionaries directory (for tr)") { |v| options[:dict_dir] = v }
    opts.on("--fixtures DIR", "fixture directory") { |v| options[:fixtures_dir] = v }
    opts.on("--out FILE", "results JSON output") { |v| options[:out] = v }
  end.parse!

  runner = PostcorrectEval::Runner.new(
    fixtures_dir: options[:fixtures_dir], freq_dir: options[:freq_dir],
    dict_dir: options[:dict_dir], out: options[:out]
  )
  runner.run
end
