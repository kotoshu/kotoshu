#!/usr/bin/env ruby
# frozen_string_literal: true

# Build a CJK spelling task from real learner/error edits with
# provenance.
#
# Each output record is one aligned edit span: the minimal span that
# differs between the wrong and the right sentence (common prefix and
# suffix stripped), with the sentence pair, character offsets, the
# substitution count and (when a lexicon is given) whether the gold
# span is a lexicon word and its rank. A "word-level" typo is a span of
# two or more characters whose gold form is in the lexicon
# (--word-level-only keeps just those).
#
# Input formats:
#   cscd_tsv   label <TAB> wrong <TAB> right   (CSCD-NS, LCSTS-IME-2M)
#   pairs_tsv  wrong <TAB> right
#   jsonl      {"wrong": "...", "right": "..."} per line
#
# The output contains source text. For the private kotoshu/cscd-ns
# mirror the output must stay local and must not be committed or
# published; only aggregate counts may be reported.
#
# Usage:
#   ruby eval/cjk/build_cjk_spelling_task.rb \
#     --format cscd_tsv --input ../cscd-ns/data/cscd-ns/test.tsv \
#     --dataset cscd-ns --split test --language zh --variant zh-Hans-CN \
#     --lexicon ../frequency-list-kelly/data/zh-Hans-CN.json \
#     --out /path/to/local/task.jsonl
#
# Other inputs (for example cleared Korean or Japanese learner edits)
# use --format pairs_tsv or --format jsonl.

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "kotoshu"
require "json"
require "optparse"
require "digest"
require "time"

module CjkTask
  # Builds aligned-edit task records with provenance.
  class Builder
    WORD_LEVEL_MIN_LENGTH = 2

    def initialize(input:, dataset:, language:, format:, split: "train",
                   variant: nil, lexicon_path: nil, stride: 1, max_rows: nil,
                   word_level_only: false)
      @inputs = Array(input)
      @dataset = dataset
      @language = language
      @format = format
      @split = split
      @variant = variant
      @stride = Integer(stride)
      @max_rows = max_rows
      @word_level_only = word_level_only
      @lexicon = load_lexicon(lexicon_path)
      @source_files = @inputs.map do |path|
        { "name" => File.basename(path), "sha256" => Digest::SHA256.file(path).hexdigest }
      end
      @extracted_at = Time.now.utc.iso8601
    end

    def run
      records = []
      row = 0
      each_pair do |wrong, right|
        row += 1
        next unless ((row - 1) % @stride).zero?
        next if wrong.nil? || right.nil? || wrong.empty? || right.empty? || wrong == right

        record = build_record(row, wrong, right)
        next if record.nil?
        next if @word_level_only && !record[:word_level]

        records << record
        break if @max_rows && records.length >= @max_rows
      end
      records
    end

    private

    def load_lexicon(path)
      return nil if path.nil?

      entries = JSON.parse(File.read(path)).fetch("full_list")
      rank = {}
      entries.each_with_index { |entry, idx| rank[entry["word"].to_s] ||= idx + 1 }
      rank
    end

    def each_pair
      @inputs.each do |path|
        case @format
        when "cscd_tsv"
          File.foreach(path, chomp: true) do |line|
            next if line.empty?

            _label, wrong, right = line.split("\t", 3)
            yield wrong, right
          end
        when "pairs_tsv"
          File.foreach(path, chomp: true) do |line|
            next if line.empty? || line.start_with?("#")

            wrong, right = line.split("\t", 2)
            yield wrong, right
          end
        when "jsonl"
          File.foreach(path, chomp: true) do |line|
            next if line.empty?

            row = JSON.parse(line)
            yield row["wrong"], row["right"]
          end
        else
          raise ArgumentError, "unknown format #{@format.inspect}"
        end
      end
    end

    # Character offset of +offset+ in +text+ (the input file uses
    # characters, not bytes).
    def alignment(wrong, right)
      wc = wrong.chars
      rc = right.chars
      max_prefix = [wc.length, rc.length].min
      prefix = 0
      prefix += 1 while prefix < max_prefix && wc[prefix] == rc[prefix]
      suffix = 0
      max_suffix = max_prefix - prefix
      suffix += 1 while suffix < max_suffix &&
          wc[wc.length - 1 - suffix] == rc[rc.length - 1 - suffix]
      end_prefix = wc.length - suffix
      end_right_prefix = rc.length - suffix
      [prefix, end_prefix, end_right_prefix]
    end

    def build_record(row, wrong, right)
      prefix, end_wrong, end_right = alignment(wrong, right)
      before = wrong[prefix...end_wrong].chars.join
      after = right[prefix...end_right].chars.join
      return nil if before.empty? && after.empty?

      substitutions = if before.length == after.length
                        before.chars.zip(after.chars).count { |a, b| a != b }
                      end
      rank = @lexicon ? @lexicon[after] : nil
      in_lexicon = @lexicon ? !rank.nil? : nil
      word_level = before.length == after.length &&
        after.length >= WORD_LEVEL_MIN_LENGTH &&
        in_lexicon == true

      {
        "id" => format("%s-%s-%06d", @dataset, @split, row),
        "language" => @language,
        "variant" => @variant,
        "dataset" => @dataset,
        "split" => @split,
        "row" => row,
        "char_start" => prefix,
        "char_end" => end_wrong,
        "before" => before,
        "after" => after,
        "wrong_sentence" => wrong,
        "right_sentence" => right,
        "equal_length" => before.length == after.length,
        "substitutions" => substitutions,
        "in_lexicon" => in_lexicon,
        "lexicon_rank" => rank,
        "word_level" => word_level,
        "provenance" => {
          "source" => @source_files.map { |f| f["name"] },
          "source_sha256" => @source_files.map { |f| f["sha256"] },
          "row" => row,
          "extracted_by" => "eval/cjk/build_cjk_spelling_task.rb",
          "extracted_at" => @extracted_at,
          "note" => "aligned minimal edit span; contains source text — keep local for private mirrors"
        }
      }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = {
    format: "cscd_tsv", split: "train", language: "zh", variant: nil,
    stride: 1, max_rows: nil, lexicon: nil, word_level_only: false,
    dataset: nil, input: nil, out: nil
  }
  OptionParser.new do |opts|
    opts.banner = "Usage: build_cjk_spelling_task.rb --input FILE --dataset NAME --out FILE [options]"
    opts.on("--format FORMAT", %w[cscd_tsv pairs_tsv jsonl], "input format") { |v| options[:format] = v }
    opts.on("--input FILES", "input file, or comma-separated files read as one stream") { |v| options[:input] = v.split(",") }
    opts.on("--out FILE", "output JSONL task file (local only for private sources)") { |v| options[:out] = v }
    opts.on("--dataset NAME", "dataset name recorded in provenance") { |v| options[:dataset] = v }
    opts.on("--split NAME", "split name (train/dev/test)") { |v| options[:split] = v }
    opts.on("--language LANG", "zh, ko or ja") { |v| options[:language] = v }
    opts.on("--variant CODE", "Chinese variant (zh-Hans-CN, zh-Hant-TW, ...)") { |v| options[:variant] = v }
    opts.on("--lexicon FILE", "frequency list JSON for in-lexicon / word-level tagging") { |v| options[:lexicon] = v }
    opts.on("--stride N", Integer, "deterministic row sampling stride") { |v| options[:stride] = v }
    opts.on("--max-rows N", Integer, "maximum output records") { |v| options[:max_rows] = v }
    opts.on("--word-level-only", "emit only spans of >= 2 chars in the lexicon") { options[:word_level_only] = true }
  end.parse!

  required = %i[input out dataset]
  missing = required.select { |key| options[key].nil? }
  raise OptionParser::MissingArgument, missing.join(", ") unless missing.empty?
  if options[:language] == "zh" && options[:variant].nil?
    raise OptionParser::MissingArgument, "--variant is required for Chinese (variants are never mixed)"
  end

  builder = CjkTask::Builder.new(
    input: options[:input], dataset: options[:dataset], language: options[:language],
    format: options[:format], split: options[:split], variant: options[:variant],
    lexicon_path: options[:lexicon], stride: options[:stride],
    max_rows: options[:max_rows], word_level_only: options[:word_level_only]
  )
  records = builder.run
  File.write(options[:out], records.map { |record| JSON.generate(record) }.join("\n") + "\n")

  edited = records.length
  equal = records.count { |r| r["equal_length"] }
  in_lex = records.count { |r| r["in_lexicon"] == true }
  word_level = records.count { |r| r["word_level"] }
  single = records.count { |r| r["equal_length"] && r["substitutions"] == 1 }
  summary = {
    "dataset" => options[:dataset], "split" => options[:split],
    "language" => options[:language], "variant" => options[:variant],
    "format" => options[:format], "stride" => options[:stride],
    "records" => edited, "equal_length" => equal, "single_change" => single,
    "in_lexicon" => in_lex, "word_level" => word_level,
    "out" => options[:out]
  }
  puts JSON.pretty_generate(summary)
end
