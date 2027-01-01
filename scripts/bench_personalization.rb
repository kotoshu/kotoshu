#!/usr/bin/env ruby
# frozen_string_literal: true

# Synthetic user-edit-log evaluation of the opt-in local learner
# (Kotoshu::Personalization, issue #532).
#
# For every (typo, correction) pair in a public suggest split:
#
#   1. baseline = Kotoshu.suggest(typo) with nothing learned;
#   2. simulate the user accepting `correction` once for that exact
#      typo (Personalization#record_accept), then query again;
#   3. score top-1 / top-3 / top-5 of the accepted correction before
#      and after the simulated acceptance.
#
# The log is synthetic: it models a user who makes the same typo again
# after accepting a correction once. No real user data is involved.
#
# Usage:
#   BENCH_LANG=en ruby -Ilib scripts/bench_personalization.rb \
#     --nonword ~/.cache/kotoshu-2027/ranking/en.suggest-nonword.json \
#     --realword ~/.cache/kotoshu-2027/ranking/en.suggest-realword.json \
#     --max 250
#
# Requires the language dictionary and frequency list to be set up
# (`kotoshu setup en --want spelling,frequency`). Prints one JSON
# object to stdout.

require "json"
require "optparse"
require "tmpdir"
require "fileutils"
require "kotoshu"

options = {
  lang: ENV.fetch("BENCH_LANG", "en"),
  max: 250,
  max_suggestions: 10,
  half_life: Kotoshu::Personalization::DEFAULT_HALF_LIFE_DAYS,
  nonword: nil,
  realword: nil
}

OptionParser.new do |opts|
  opts.banner = "Usage: bench_personalization.rb --nonword FILE --realword FILE [options]"
  opts.on("--nonword FILE", "en.suggest-nonword.json split") { |v| options[:nonword] = v }
  opts.on("--realword FILE", "en.suggest-realword.json split") { |v| options[:realword] = v }
  opts.on("--lang LANG", "Language code (default en)") { |v| options[:lang] = v }
  opts.on("--max N", Integer, "Max pairs per class (default 250)") { |v| options[:max] = v }
  opts.on("--max-suggestions N", Integer, "Suggestion slate size (default 10)") do |v|
    options[:max_suggestions] = v
  end
  opts.on("--half-life DAYS", Float, "Decay half-life in days") { |v| options[:half_life] = v }
end.parse!

abort("--nonword and --realword split files are required") unless options[:nonword] && options[:realword]

lang = options[:lang]
max_n = options[:max]

def load_pairs(path, max_n)
  data = JSON.parse(File.read(path))
  data.fetch("pairs").first(max_n)
end

# 1-based rank of +word+ in +suggestions+, or nil when absent.
def rank_of(word, suggestions)
  target = word.to_s.downcase
  suggestions.index { |s| s.to_s.downcase == target }&.+(1)
end

def hit?(rank, cutoff)
  !rank.nil? && rank <= cutoff
end

Dir.mktmpdir("kotoshu-bench-personalization") do |tmpdir|
  learner_path = File.join(tmpdir, "personalization.json")
  old_switch = ENV.fetch("KOTOSHU_PERSONALIZATION", nil)
  old_path = ENV.fetch("KOTOSHU_PERSONALIZATION_PATH", nil)
  ENV["KOTOSHU_PERSONALIZATION"] = "true"
  ENV["KOTOSHU_PERSONALIZATION_PATH"] = learner_path
  learner = Kotoshu::Personalization.new(
    path: learner_path, half_life_days: options[:half_life]
  )

  report = {
    "spec" => "kotoshu.personalization-benchmark/v1",
    "language" => lang,
    "kind" => "synthetic user-edit log (accept-once / personal-word signals)",
    "max_suggestions" => options[:max_suggestions],
    "half_life_days" => options[:half_life],
    "classes" => {}
  }

  begin
    { "nonword" => options[:nonword], "realword" => options[:realword] }.each do |klass, path|
      pairs = load_pairs(path, max_n)
      counts = {
        "n" => pairs.size,
        "baseline" => { "top1" => 0, "top3" => 0, "top5" => 0 },
        "after_accept" => { "top1" => 0, "top3" => 0, "top5" => 0 },
        "after_personal_word" => { "top1" => 0, "top3" => 0, "top5" => 0 },
        "improved_top1" => 0,
        "worsened_top1" => 0,
        "baseline_nonempty" => 0,
        "top1_misses" => 0,
        "top1_misses_rerankable" => 0,
        "top1_misses_fixed" => 0,
        "personal_word_calls" => 0,
        "personal_word_fixed" => 0,
        "second_queries" => 0
      }

      pairs.each do |pair|
        typo = pair["typo"].to_s
        correction = pair["correction"].to_s
        next if typo.empty? || correction.empty?

        baseline = Kotoshu.suggest(
          typo, language: lang, max_suggestions: options[:max_suggestions]
        ).to_words
        base_rank = rank_of(correction, baseline)
        counts["baseline_nonempty"] += 1 unless baseline.empty?

        # (1) Accept-once signal: the user accepted `correction` for
        # this exact typo once. A correction already at top-1 cannot
        # improve further, so skip the second query (the boost only
        # keeps it first).
        if base_rank == 1
          after_rank = 1
        else
          counts["second_queries"] += 1
          learner.reset!
          learner.record_accept(typo, correction, language: lang)
          after = Kotoshu.suggest(
            typo, language: lang, max_suggestions: options[:max_suggestions]
          ).to_words
          after_rank = rank_of(correction, after)
          learner.reset!
        end

        # (2) Personal-word signal: the user added `correction` to
        # personal.dic / `kotoshu personal add`. It can only boost a
        # candidate the base slate already proposes (rank 2..max).
        word_rank = base_rank
        if base_rank && base_rank > 1
          counts["personal_word_calls"] += 1
          learner.reset!
          learner.record_word(correction, language: lang)
          after_word = Kotoshu.suggest(
            typo, language: lang, max_suggestions: options[:max_suggestions]
          ).to_words
          word_rank = rank_of(correction, after_word)
          learner.reset!
          counts["personal_word_fixed"] += 1 if word_rank == 1
        end

        [1, 3, 5].each do |k|
          counts["baseline"]["top#{k}"] += 1 if hit?(base_rank, k)
          counts["after_accept"]["top#{k}"] += 1 if hit?(after_rank, k)
          counts["after_personal_word"]["top#{k}"] += 1 if hit?(word_rank, k)
        end

        counts["top1_misses"] += 1 unless base_rank == 1
        counts["top1_misses_rerankable"] += 1 if base_rank != 1 && !baseline.empty?
        counts["top1_misses_fixed"] += 1 if base_rank != 1 && after_rank == 1
        counts["improved_top1"] += 1 if (after_rank || 99) < (base_rank || 99)
        counts["worsened_top1"] += 1 if (after_rank || 99) > (base_rank || 99)
      end

      n = counts["n"].to_f
      n = 1.0 if n.zero?
      %w[baseline after_accept after_personal_word].each do |key|
        %w[top1 top3 top5].each do |cut|
          counts[key][cut] = (counts[key][cut] / n).round(4)
        end
      end
      counts["delta_top1"] = (counts["after_accept"]["top1"] - counts["baseline"]["top1"]).round(4)
      counts["delta_top3"] = (counts["after_accept"]["top3"] - counts["baseline"]["top3"]).round(4)
      counts["delta_top5"] = (counts["after_accept"]["top5"] - counts["baseline"]["top5"]).round(4)
      counts["personal_word_delta_top1"] =
        (counts["after_personal_word"]["top1"] - counts["baseline"]["top1"]).round(4)
      report["classes"][klass] = counts
      warn "#{klass}: n=#{counts['n']} baseline=#{counts['baseline']} " \
           "after_accept=#{counts['after_accept']} after_personal_word=#{counts['after_personal_word']}"
    end
  ensure
    ENV["KOTOSHU_PERSONALIZATION"] = old_switch
    ENV["KOTOSHU_PERSONALIZATION_PATH"] = old_path
  end

  puts JSON.pretty_generate(report)
end
