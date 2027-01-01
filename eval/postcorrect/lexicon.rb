# frozen_string_literal: true

require "json"
require "set"

# Shared lexicon loading for the post-correction evaluation scripts.
#
# Word lists are read from the sibling public repositories at run time;
# they are not copied into this repository. A language with a frequency
# list (kotoshu/frequency-list-kelly, data/<lang>.json) uses its ranked
# word list; a language without one (tr) uses the lowercase alphabetic
# stems of the Hunspell dictionary (kotoshu/dictionaries/<lang>).
module PostcorrectEval
  module Lexicon
    REPO_ROOT = File.expand_path("../../..", __dir__)
    DEFAULT_FREQ_DIR = File.join(REPO_ROOT, "frequency-list-kelly", "data")
    DEFAULT_DICT_DIR = File.join(REPO_ROOT, "dictionaries")

    module_function

    # Load the ordered lexicon words for +language+.
    #
    # @param language [String] language code (en, fr, de, es, pl, vi, tr, ru, el)
    # @param freq_dir [String] directory holding <lang>.json frequency lists
    # @param dict_dir [String] directory holding <lang>/index.dic Hunspell files
    # @return [Array<String>] lowercased words, most frequent first
    def load_words(language, freq_dir: DEFAULT_FREQ_DIR, dict_dir: DEFAULT_DICT_DIR)
      freq_path = File.join(freq_dir, "#{language}.json")
      if File.exist?(freq_path)
        data = JSON.parse(File.read(freq_path))
        return data.fetch("full_list").map { |entry| entry["word"].to_s.downcase }.uniq
      end

      dic_path = File.join(dict_dir, language, "index.dic")
      unless File.exist?(dic_path)
        raise "no lexicon for #{language}: neither #{freq_path} nor #{dic_path} exists"
      end

      File.readlines(dic_path, chomp: true).drop(1).filter_map do |line|
        word = line.split("/", 2).first.to_s.strip
        next unless word.match?(/\A\p{L}+\z/)

        word.downcase
      end.uniq
    end

    # Description of where the lexicon came from, recorded in results.
    def provenance(language, freq_dir: DEFAULT_FREQ_DIR, dict_dir: DEFAULT_DICT_DIR)
      freq_path = File.join(freq_dir, "#{language}.json")
      if File.exist?(freq_path)
        { "source" => "kotoshu/frequency-list-kelly data/#{language}.json" }
      else
        { "source" => "kotoshu/dictionaries #{language}/index.dic (lowercase alphabetic stems)" }
      end
    end
  end
end
