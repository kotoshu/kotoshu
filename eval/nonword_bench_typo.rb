# frozen_string_literal: true

# The plan-151/254 variant of nonword_bench.rb: identical pipeline with
# the opt-in typo-biencoder layer ARMED (config.typo_retrieval = true),
# measuring the layer's delta on whatever split is passed in.
#
# Usage: ruby -Ilib -rkotoshu eval/nonword_bench_typo.rb SPLIT.json OUT.json
require "kotoshu"
require "json"

split_path, out_path = ARGV
abort "usage: nonword_bench_typo.rb SPLIT.json OUT.json" unless split_path && out_path

Kotoshu.configuration.typo_retrieval = true
engine = Kotoshu::Typo::Engine.for(:en)
warn "typo engine: #{engine ? "armed via #{engine.armed_via}" : "NOT ARMED"}"

split = JSON.parse(File.read(split_path))
slates = split["pairs"].map do |p|
  sugg = Kotoshu.suggest(p["typo"], language: :en) || []
  { "typo" => p["typo"], "correction" => p["correction"],
    "class" => p["class"], "top5" => sugg.top(5).map(&:word) }
end
File.write(out_path, JSON.pretty_generate(slates))
warn "slates: #{slates.size} -> #{out_path}"
