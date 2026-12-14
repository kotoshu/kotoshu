# frozen_string_literal: true

# Eval-side word segmentation for Chinese slices: one output line per
# input line, space-joined tokens, so the decode and the gold stay
# 1:1-aligned (zh_segment_corpus.rb skips short lines; that is right
# for corpus building and wrong for benchmark alignment).
#
# Usage: ruby -Ilib -rkotoshu scripts/zh_segment_eval.rb DICT.txt IN.txt OUT.txt
require "json"

dict, input, output = ARGV
abort "usage: zh_segment_eval.rb DICT IN OUT" unless output

seg = Kotoshu::Grammar::ZhSegmenter.new(dict)
File.open(output, "w") do |out|
  File.foreach(input) do |line|
    s = line.chomp
    out.puts(seg.segment(s).join(" ")) unless s.empty?
    out.puts if s.empty?
  end
end
warn "segmented #{input} -> #{output} (1:1 lines)"
