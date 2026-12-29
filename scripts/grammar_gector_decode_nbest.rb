# frozen_string_literal: true

# Decode a sentence-per-line file to n-best candidates with the GECToR
# tagger: the greedy ROUNDS decode plus single-decision edit variants
# (revert a fired edit, take a runner-up label, promote a rejected edit)
# and earlier round snapshots. Each candidate carries its channel
# log-probability relative to the greedy decode. One JSON object per line.
#
# Usage: ruby -Ilib -rkotoshu scripts/grammar_gector_decode_nbest.rb \
#          MODEL_DIR IN.txt OUT.jsonl [SHARD_INDEX SHARD_COUNT]
#
# ENV: ROUNDS (4), MIN_CONFIDENCE (0.5), TOP_K (3), GRAY_FLOOR (0.05),
#      MAX_PROMOTE (2), ORT_THREADS (unset: onnxruntime default),
#      BASELINE_ONLY=1 records the greedy decode only (latency baseline),
#      GREEDY_FAST=1 records the greedy decode through the n-best trace
#      path without candidates (de-bugged greedy latency control),
#      WARMUP=1 runs one untimed decode before the loop.

require "json"

model_dir = ARGV[0]
input = ARGV[1]
output = ARGV[2]
abort "usage: gector_decode_nbest MODEL_DIR IN OUT [SHARD_INDEX SHARD_COUNT]" unless
  model_dir && input && output

shard_index = (ARGV[3] || "0").to_i
shard_count = (ARGV[4] || "1").to_i
rounds = (ENV["ROUNDS"] || "4").to_i
min_confidence = ENV.fetch("MIN_CONFIDENCE", "0.5").to_f
top_k = ENV.fetch("TOP_K", "3").to_i
gray_floor = ENV.fetch("GRAY_FLOOR", "0.05").to_f
max_promote = ENV.fetch("MAX_PROMOTE", "2").to_i
baseline_only = ENV["BASELINE_ONLY"] == "1"
greedy_fast = ENV["GREEDY_FAST"] == "1"
session_options = {}
if ENV["ORT_THREADS"]
  session_options = { intra_op_num_threads: ENV["ORT_THREADS"].to_i,
                      inter_op_num_threads: 1 }
end

tagger = Kotoshu::Grammar::Tagger.from_dir(model_dir,
                                           session_options: session_options)
decoder = Kotoshu::Grammar::GectorDecoder.new(tagger: tagger, rounds: rounds,
                                              min_confidence: min_confidence)

if ENV["WARMUP"] == "1"
  first = File.foreach(input).first
  unless first.nil?
    words = first.chomp.split
    if baseline_only
      decoder.correct(words)
    elsif greedy_fast
      decoder.correct_nbest(words, top_k: 1, gray_floor: 2.0, max_promote: 0)
    else
      decoder.correct_nbest(words, top_k: top_k, gray_floor: gray_floor,
                                   max_promote: max_promote)
    end
  end
end

started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
File.open(output, "w") do |out|
  File.foreach(input).with_index do |line, index|
    next unless index % shard_count == shard_index

    words = line.chomp.split
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    if baseline_only
      corrected = decoder.correct(words)[:corrected]
      elapsed = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
      out.puts JSON.generate({ id: index, baseline: corrected,
                               decode_ms: elapsed.round(2) })
    elsif greedy_fast
      result = decoder.correct_nbest(words, top_k: 1, gray_floor: 2.0,
                                            max_promote: 0)
      elapsed = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
      out.puts JSON.generate({ id: index, baseline: result[:baseline],
                               decode_ms: elapsed.round(2) })
    else
      result = decoder.correct_nbest(words, top_k: top_k,
                                            gray_floor: gray_floor,
                                            max_promote: max_promote)
      elapsed = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
      out.puts JSON.generate({
                               id: index, source: words,
                               baseline: result[:baseline],
                               candidates: result[:candidates],
                               rounds_executed: result[:rounds_executed],
                               decode_ms: elapsed.round(2)
                             })
    end
    out.flush
  end
end
warn "shard #{shard_index}/#{shard_count}: " \
     "#{(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)}s"
