#!/usr/bin/env ruby
# frozen_string_literal: true

# Re-segment the ja-v2 DeepSeek-teacher pairs with suika — the segmenter
# the serving path and the JWTD eval use.
#
# ja-v2 trained on the old scripts/ja_segment_corpus.rb chunks (mean 8.84
# tokens/sentence, 16.0% of tokens > 20 chars). Serving and eval decode
# pre-segment raw text through suika (JWTD sources: mean 36.7
# tokens/sentence, 0.04% long). The train/decode tokenization mismatch
# makes the model copy-through at decode (JWTD F0.5 0.0077, #446). Same
# root cause and same fix as scripts/ja_v3_reseg.rb (the 2026-11-17 gate
# 0.0039): join old tokens to raw text -> suika parse -> space-joined
# token stream.
#
# The teacher exact/variant gate was applied before tokenization
# (teacher/ja_v2_ds/ds_out.jsonl -> 58,193 kept rows: 19,245 verified +
# 38,948 variant). Re-segmenting the (corrupted, clean) pair does not
# re-adjudicate teacher agreement, so the kept set is unchanged; the
# script re-checks the gate in suika-token space for reporting only
# (raw-text teacher == clean, and the |delta suika tokens| <= 2 variant
# rule).
#
# Usage: ruby scripts/ja_v3_reseg_prep.rb IN_PAIRS.jsonl OUT_PAIRS.jsonl [LIMIT]

require "json"
require "suika"

in_path, out_path, limit = ARGV
abort "usage: ja_v3_reseg_prep.rb IN.jsonl OUT.jsonl [LIMIT]" unless in_path && out_path
limit = limit&.to_i

tagger = Suika::Tagger.new
reseg = ->(text) { tagger.parse(text).map { |n| n.to_s.split("\t")[0] }.join(" ") }
raw = ->(s) { s.split.join }

rows = 0
empty = 0
tok_total = 0
char_total = 0
long20 = 0
long10 = 0
max_tok_len = 0
gt90 = 0
lens = []
# suika-token delta between clean and corrupted (old tokens were 1:1)
pair_delta = Hash.new(0)
# gate in suika-token space
gate_raw_eq = 0
gate_variant_ok = 0
gate_would_drop = 0
gate_status = Hash.new(0)
delta_clean_teacher = Hash.new(0)

File.open(out_path, "w") do |out|
  File.foreach(in_path) do |line|
    next if line.strip.empty?

    r = JSON.parse(line)
    c_raw = raw.call(r["corrupted"])
    cl_raw = raw.call(r["clean"])
    t_raw = raw.call(r["teacher"].to_s)
    c = reseg.call(c_raw)
    cl = reseg.call(cl_raw)
    ct = c.split(" ")
    clt = cl.split(" ")
    if ct.empty? || clt.empty?
      empty += 1
      next
    end
    tt = reseg.call(t_raw).split(" ")

    rows += 1
    out.write(JSON.generate({ "corrupted" => c, "clean" => cl,
                              "status" => r["status"],
                              "teacher" => r["teacher"] }) + "\n")
    tok_total += ct.size
    lens << ct.size
    gt90 += 1 if ct.size > 90
    ct.each do |tok|
      tlen = tok.length
      char_total += tlen
      long20 += 1 if tlen > 20
      long10 += 1 if tlen > 10
      max_tok_len = tlen if tlen > max_tok_len
    end
    pair_delta[clt.size - ct.size] += 1

    gate_status[r["status"]] += 1
    if t_raw == cl_raw
      gate_raw_eq += 1
    end
    d = (clt.size - tt.size).abs
    delta_clean_teacher[d] += 1
    if d <= 2
      gate_variant_ok += 1
    else
      gate_would_drop += 1
    end
    break if limit && rows >= limit
  end
end

lens.sort!
pct = ->(q) { lens.empty? ? 0 : lens[[(lens.size * q).floor, lens.size - 1].min] }
stats = {
  "rows" => rows,
  "empty_skipped" => empty,
  "mean_tokens" => rows.zero? ? 0.0 : (tok_total.to_f / rows).round(2),
  "median_tokens" => pct.call(0.5),
  "p95_tokens" => pct.call(0.95),
  "max_tokens" => lens.last || 0,
  "rows_gt_90_tokens" => gt90,
  "long20_share" => tok_total.zero? ? 0.0 : (long20.to_f / tok_total).round(4),
  "long10_share" => tok_total.zero? ? 0.0 : (long10.to_f / tok_total).round(4),
  "max_token_len" => max_tok_len,
  "mean_chars_per_token" => tok_total.zero? ? 0.0 : (char_total.to_f / tok_total).round(2),
  "clean_minus_corrupted_tokens" => pair_delta.sort.to_h,
  "gate" => {
    "status" => gate_status,
    "raw_teacher_eq_clean" => gate_raw_eq,
    "suika_delta_le2" => gate_variant_ok,
    "suika_delta_gt2" => gate_would_drop,
    "suika_delta_hist" => delta_clean_teacher.sort.to_h
  }
}
File.write(out_path + ".stats.json", JSON.pretty_generate(stats) + "\n")
puts JSON.generate(stats)
puts "RESEG_PREP_DONE rows=#{rows}"
