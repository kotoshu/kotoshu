#!/usr/bin/env ruby
# frozen_string_literal: true

# Natural-text false-positive probe.
#
# Runs the post-corrector over the repository README (English technical
# prose, no vocabulary file) with the English Hunspell dictionary from
# the sibling dictionaries repository. This is a boundary measurement,
# not an accuracy score: technical terms and product names that the
# dictionary does not cover are expected to be proposed as edits unless
# they are passed in --vocabulary.
#
# Usage:
#   ruby eval/postcorrect/realtext_probe.rb \
#     --dict-dir ../dictionaries [--file README.adoc]

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "kotoshu"
require "json"
require "optparse"
require_relative "lexicon"

if $PROGRAM_NAME == __FILE__
  options = {
    dict_dir: PostcorrectEval::Lexicon::DEFAULT_DICT_DIR,
    file: File.expand_path("../../README.adoc", __dir__)
  }
  OptionParser.new do |opts|
    opts.banner = "Usage: realtext_probe.rb [options]"
    opts.on("--dict-dir DIR", "dictionaries directory") { |v| options[:dict_dir] = v }
    opts.on("--file FILE", "text file to probe") { |v| options[:file] = v }
  end.parse!

  aff = File.join(options[:dict_dir], "en", "spelling", "index.aff")
  dic = File.join(options[:dict_dir], "en", "spelling", "index.dic")
  dictionary = Kotoshu::Dictionary::Hunspell.new(
    dic_path: dic, aff_path: aff, language_code: "en"
  )
  text = File.read(options[:file], encoding: "UTF-8")
  summary = { "file" => File.basename(options[:file]), "dictionary" => "en Hunspell stems (#{dictionary.words.length})" }
  %i[asr ocr].each do |source|
    corrector = Kotoshu::Postcorrect::Corrector.new(
      source: source, language: "en", dictionary: dictionary
    )
    result = corrector.correct(text)
    counts = result.edits.group_by(&:kind).transform_values(&:length)
    summary[source.to_s] = {
      "word_tokens" => result.token_count,
      "edits" => result.edits.length,
      "edit_rate" => (result.edits.length.to_f / result.token_count).round(4),
      "by_kind" => counts,
      "examples" => result.edits.first(20).map do |e|
        { "before" => e.before, "after" => e.after, "kind" => e.kind.to_s }
      end
    }
  end
  puts JSON.pretty_generate(summary)
end
