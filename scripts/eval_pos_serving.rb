# frozen_string_literal: true

# Serving-path evaluation of the packaged Urdu POS tagger: the exact
# shipped artifact (int8 ONNX + pruned pieces + charsmap) decoded through
# the gem's Grammar::Tagger (SpmBpe alignment, first-subtoken-per-word),
# scored against the held-out CLE eval split. Prints AGGREGATE numbers
# only (token accuracy, macro F1, per-tag P/R/F1) — evaluation results
# are a permitted derivative; no corpus text leaves this script.
#
# ENV: KOTOSHU_POS_MODEL_DIR (package dir), KOTOSHU_POS_EVAL (jsonl path)
require "json"
require "onnxruntime"
require "kotoshu/grammar"

model_dir = ENV.fetch("KOTOSHU_POS_MODEL_DIR")
eval_path = ENV.fetch("KOTOSHU_POS_EVAL")
tagger = Kotoshu::Grammar::Tagger.from_dir(model_dir)
labels = tagger.labels

tp = Hash.new(0)
fp = Hash.new(0)
fn = Hash.new(0)
total = 0
correct = 0
# x86 int8 law: profile the softmax mass — flat logits (max conf ~1/n)
# mean the gem's int8 inference is noise on this platform, not a model
# defect. Measured through the decoder's own confidence path.
conf_sum = 0.0
conf_n = 0
word_total = 0
# softmax over the first-subtoken position of every word (the serving
# alignment), measured straight from the logits — no decoder internals
profile = lambda do |words|
  ids = tagger.tokenizer.encode_words(words)
  logits = tagger.model.predict({ "input_ids" => [ids],
                                  "attention_mask" => [tagger.tokenizer.mask_for(ids)] })["logits"][0]
  seen = {}
  tagger.tokenizer.alignment(words).each_with_index do |wid, pos|
    next if wid.nil? || seen.key?(wid)

    seen[wid] = true
    row = logits[pos]
    next if row.nil?

    m = row.max
    exps = row.map { |v| Math.exp(v - m) }
    conf_sum += exps.max / exps.sum
    conf_n += 1
  end
end
File.foreach(eval_path) do |line|
  row = JSON.parse(line)
  words = row["tokens"]
  gold = row["pos"]
  word_total += words.size
  found = tagger.detect(words).to_h { |f| [f[:index], f[:label]] }
  profile.call(words)
  words.each_with_index do |_w, i|
    total += 1
    g = gold[i]
    if found.key?(i)
      pred = found[i]
      if pred == g
        correct += 1
        tp[g] += 1
      else
        fp[pred] += 1
        fn[g] += 1
      end
    else
      fn[g] += 1 # truncated / uncovered position
    end
  end
end
per_tag = labels.values.uniq.map do |t|
  p = (tp[t] + fp[t]).zero? ? 0.0 : tp[t].fdiv(tp[t] + fp[t])
  r = (tp[t] + fn[t]).zero? ? 0.0 : tp[t].fdiv(tp[t] + fn[t])
  f1 = (p + r).zero? ? 0.0 : 2 * p * r / (p + r)
  { "tag" => t, "precision" => p.round(4), "recall" => r.round(4),
    "f1" => f1.round(4), "support" => tp[t] + fn[t] }
end
macro_f1 = per_tag.sum { |t| t["f1"] } / per_tag.size
puts "POS SERVING EVAL " + JSON.generate({
                                           "token_accuracy" => correct.fdiv(total).round(4),
                                           "macro_f1" => macro_f1.round(4), "tokens" => total,
                                           "labels" => labels.size,
                                           "confidence_profile" => { "mean_max_softmax" => (conf_n.zero? ? nil : (conf_sum / conf_n).round(4)),
                                                                     "chance_level" => (1.0 / labels.size).round(4) },
                                           "per_tag" => per_tag.sort_by { |t| -t["support"] },
                                         })
