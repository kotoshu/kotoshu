# frozen_string_literal: true

# Reproduces the measured sample behind Kotoshu::Fixer::DEFAULT_THRESHOLD
# (0.55), issue #527. Corrupts the first 150 Kelly top-1000 words
# (length >= 4) with one adjacent transposition each, asks the shipped
# en suggest pipeline for the top suggestions, and reports top-1
# accuracy by the top suggestion's distance and whether another
# suggestion ties at that distance.
#
# Usage (after `kotoshu setup en`):
#   ruby -Ilib script/fix_threshold.rb
#
# The result recorded in docs/developer-workflow.md (2027-01-02,
# 140 samples): distance-1 unique 42/42 (100.0%), distance-1 tied
# 94/98 (95.9%). Suggestion generation dominates the runtime.

require "kotoshu"

def main
  Kotoshu::Configuration.reset
  Kotoshu.reset_spellchecker
  checker = Kotoshu.spellchecker_for("en")
  tiers = Kotoshu::Suggestions::FrozenTiers.tiers_for("en")
  abort "no frozen Kelly tiers for en" unless tiers

  words = tiers[:top_1000].to_a.select { |word| word =~ /\A[a-z]{4,}\z/ }.sort.first(150)
  srand(42)
  stats = Hash.new { |hash, key| hash[key] = { total: 0, hit: 0 } }
  samples = 0
  words.each do |word|
    next unless checker.correct?(word)

    index = 1 + rand(word.length - 2)
    typo = word.dup
    typo[index], typo[index + 1] = typo[index + 1], typo[index]
    next if typo == word || checker.correct?(typo)

    set = checker.suggest(typo)
    top = set.first
    next unless top

    second = set.to_a[1]
    ambiguous = !second.nil? && second.distance == top.distance
    bucket = "distance_#{top.distance}_#{ambiguous ? 'tied' : 'unique'}"
    stats[bucket][:total] += 1
    stats[bucket][:hit] += 1 if top.word.downcase == word
    samples += 1
  end

  puts "samples: #{samples}"
  stats.sort.each do |bucket, values|
    rate = (100.0 * values[:hit] / values[:total]).round(1)
    puts format("%-22s %d/%d  %.1f%%", bucket, values[:hit], values[:total], rate)
  end
  puts ""
  puts "Threshold 0.55 accepts distance-1 unique (0.95), distance-1 tied (0.57),"
  puts "and distance-2 unique (0.75); rejects distance-2 tied (0.45) and distance-3."
end

main if $PROGRAM_NAME == __FILE__
