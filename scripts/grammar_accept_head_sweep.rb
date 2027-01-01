# frozen_string_literal: true

# Decode a sentence-per-line file with the gem's serving path and the
# sentence-level accept head, recording the head's p(accept) per sentence
# so one decode supports a threshold sweep (issue #512).
#
# Usage:
#   ROUNDS=4 MIN_CONFIDENCE=0.0 ruby -Ilib -rkotoshu \
#     scripts/grammar_accept_head_sweep.rb MODEL_DIR IN.txt OUT.jsonl HEAD.json
#
# The decoder runs with the accept head loaded at threshold 0.0, so no
# sentence is reverted: :corrected is the full greedy decode (identical to
# the decode without a head) and :accept_probability is the head's score
# for that sentence's applied edit set. `grammar_accept_head_eval.py`
# applies the threshold sweep (accept -> decoded, reject -> source).
#
# Output: one JSON object per line with id, source, corrected, prob, ms.
# MIN_CONFIDENCE is passed explicitly; unset means the artifact's
# serving.json value applies. ORT_THREADS sets intra_op_num_threads with
# inter_op_num_threads=1 (for sharded/parallel sweeps).

require "json"

model_dir, input, output, head_path = ARGV
abort "usage: grammar_accept_head_sweep.rb MODEL_DIR IN.txt OUT.jsonl HEAD.json" unless
  model_dir && input && output && head_path

rounds = (ENV["ROUNDS"] || "4").to_i
min_confidence = ENV["MIN_CONFIDENCE"]&.to_f
session_options = {}
if ENV["ORT_THREADS"] && !ENV["ORT_THREADS"].empty?
  session_options = { intra_op_num_threads: ENV["ORT_THREADS"].to_i,
                      inter_op_num_threads: 1 }
end

tagger = Kotoshu::Grammar::Tagger.from_dir(model_dir,
                                           session_options: session_options)
head = Kotoshu::Grammar::AcceptHead.from_file(head_path, threshold: 0.0)
decoder = Kotoshu::Grammar::GectorDecoder.new(
  tagger: tagger, rounds: rounds, min_confidence: min_confidence,
  accept_head: head
)

File.open(output, "w") do |out|
  File.foreach(input).with_index do |line, index|
    words = line.chomp.split
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    res = decoder.correct(words)
    ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
    out.puts JSON.generate(
      id: index, source: words, corrected: res[:corrected],
      prob: res[:accept_probability].to_f.round(6), ms: ms.round(2)
    )
  end
end

warn "decoded #{File.readlines(input).length} sentences -> #{output}"
