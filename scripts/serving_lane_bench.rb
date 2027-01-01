# frozen_string_literal: true

# Serving-lane latency bench (issue #517): measures decode wall time,
# per-sentence latency distribution and peak RSS through the gem's
# serving path over a pinned input slice, with optional batch decode
# and ORT intra-op threading.
#
# Usage:
#   ROUNDS=4 MIN_CONFIDENCE=0.0 BATCH_SIZE=1 ORT_THREADS=8 \
#     ruby -Ilib -rkotoshu scripts/serving_lane_bench.rb \
#       MODEL_DIR IN.txt OUT.txt [RESULT.json]
#
# ENV:
#   ROUNDS (4), MIN_CONFIDENCE (unset: artifact serving.json),
#   BATCH_SIZE (1: GectorDecoder#correct per sentence; >1:
#     GectorDecoder#correct_batch over chunks of this size),
#   ORT_THREADS (unset: onnxruntime default; sets intra_op_num_threads
#     and inter_op_num_threads=1), WARMUP (0; 1 runs one untimed
#     sentence before the loop), SORT_BATCH (0; 1 sorts sentences by
#     token count before chunking, output restored to input order).
#
# The output file is one corrected sentence per line, identical to
# grammar_gector_decode.rb; `output_sha256` lets a lane be checked
# token-identical against the single-sentence baseline.

require "digest"
require "json"

model_dir, input, output, result_path = ARGV
abort "usage: serving_lane_bench.rb MODEL_DIR IN.txt OUT.txt [RESULT.json]" unless
  model_dir && input && output

rounds = (ENV["ROUNDS"] || "4").to_i
min_confidence = ENV["MIN_CONFIDENCE"]&.to_f
batch_size = [(ENV["BATCH_SIZE"] || "1").to_i, 1].max
warmup = ENV["WARMUP"] == "1"
sort_batch = ENV["SORT_BATCH"] == "1" && batch_size > 1
session_options = {}
if ENV["ORT_THREADS"] && !ENV["ORT_THREADS"].empty?
  session_options = { intra_op_num_threads: ENV["ORT_THREADS"].to_i,
                      inter_op_num_threads: 1 }
end

t_load = Process.clock_gettime(Process::CLOCK_MONOTONIC)
tagger = Kotoshu::Grammar::Tagger.from_dir(model_dir,
                                           session_options: session_options)
decoder = Kotoshu::Grammar::GectorDecoder.new(
  tagger: tagger, rounds: rounds, min_confidence: min_confidence
)
load_seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t_load
effective_mc = decoder.threshold_for("$__no_such_label__")

sentences = File.readlines(input, chomp: true).map(&:split)
if warmup && !sentences.empty?
  batch_size > 1 ? decoder.correct_batch(sentences.first(1)) : decoder.correct(sentences.first)
end

per_sentence_ms = []
order = (0...sentences.length).to_a
order = order.sort_by { |i| [sentences[i].length, i] } if sort_batch
results_by_index = Array.new(sentences.length)
decode_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
order.each_slice(batch_size) do |indices|
  chunk = indices.map { |i| sentences[i] }
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  results = if batch_size > 1 || chunk.length > 1
              decoder.correct_batch(chunk)
            else
              [decoder.correct(chunk.first)]
            end
  elapsed_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
  results.each_with_index do |res, slot|
    results_by_index[indices[slot]] = res
    per_sentence_ms << (elapsed_ms / chunk.length)
  end
end
decode_seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - decode_started
File.open(output, "w") do |out|
  results_by_index.each { |res| out.puts res[:corrected].join(" ") }
end

peak_rss_kb = 0
if File.readable?("/proc/self/status")
  File.foreach("/proc/self/status") do |line|
    peak_rss_kb = Regexp.last_match(1).to_i if line =~ /^VmHWM:\s+(\d+)\s+kB/
  end
end

sorted = per_sentence_ms.sort
percentile = lambda do |q|
  return 0.0 if sorted.empty?

  pos = q * (sorted.length - 1)
  lo = pos.floor
  hi = [lo + 1, sorted.length - 1].min
  sorted[lo] + ((sorted[hi] - sorted[lo]) * (pos - lo))
end

n = sentences.length
result = {
  platform: "x86-64 HF Jobs cpu-performance runner",
  model_dir: model_dir,
  slice: input,
  sentences: n,
  rounds: rounds,
  min_confidence: effective_mc,
  batch_size: batch_size,
  ort_threads: session_options[:intra_op_num_threads],
  load_seconds: load_seconds.round(2),
  decode_seconds: decode_seconds.round(1),
  ms_per_sentence_incl_load: (n.zero? ? 0.0 : (load_seconds + decode_seconds) / n * 1000.0).round(1),
  ms_per_sentence: (n.zero? ? 0.0 : decode_seconds / n * 1000.0).round(1),
  ms_per_sentence_p50: percentile.call(0.5).round(1),
  ms_per_sentence_p95: percentile.call(0.95).round(1),
  peak_rss_mb: (peak_rss_kb / 1024.0).round(1),
  output_sha256: Digest::SHA256.file(output).hexdigest
}
text = JSON.pretty_generate(result)
puts text
File.write(result_path, text + "\n") if result_path
warn "lane #{File.basename(input)}: #{n} sentences, " \
     "#{result[:ms_per_sentence]} ms/sent decode, p50 #{result[:ms_per_sentence_p50]}, " \
     "p95 #{result[:ms_per_sentence_p95]}, peak #{result[:peak_rss_mb]} MB"
