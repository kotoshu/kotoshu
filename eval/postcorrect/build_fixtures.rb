#!/usr/bin/env ruby
# frozen_string_literal: true

# Build the synthetic ASR/OCR post-correction fixtures.
#
# Deterministic (fixed seed). Every target word is drawn from the
# language's lexicon and every corruption is checked to be a non-word
# (not in the lexicon) so the fixture only exercises the non-word
# contract of Kotoshu::Postcorrect: real-word edits are out of scope.
# Sentences are synthetic: 2-3 context words from the common pool around
# one corrupted target (or none for clean controls).
#
# Usage:
#   ruby eval/postcorrect/build_fixtures.rb \
#     --freq-dir ../frequency-list-kelly/data --dict-dir ../dictionaries
#
# The fixtures are committed; this script documents how they were made.

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "kotoshu"
require "json"
require "set"
require "optparse"
require_relative "lexicon"

module PostcorrectEval
  # Deterministic fixture generator.
  class FixtureBuilder
    DEFAULT_SEED = 20_270_102
    LATIN_LANGUAGES = %w[en fr de es pl vi tr].freeze
    HOMOPHONE_PAIRS = [
      %w[their there], %w[to too], %w[then than], %w[form from],
      %w[affect effect]
    ].freeze

    attr_reader :seed

    def initialize(language:, freq_dir:, dict_dir:, seed: DEFAULT_SEED)
      @language = language
      @seed = seed
      @words = Lexicon.load_words(language, freq_dir: freq_dir, dict_dir: dict_dir)
      @set = @words.to_set
      # Frequency order when the list is ranked; a stable deterministic
      # shuffle for an alphabetical dictionary stem list.
      @ordered = if File.exist?(File.join(freq_dir, "#{language}.json"))
                   @words
                 else
                   @words.shuffle(random: Random.new(seed + 17))
                 end
      @fold_index = build_fold_index
      @fold_groups = build_fold_groups
    end

    def build
      @rng = Random.new(@seed)
      fixtures = {}
      case @language
      when "en"
        fixtures["en.asr"] = build_asr_fixture("asr")
        fixtures["en.ocr"] = build_ocr_fixture("ocr")
      when "ru", "el"
        fixtures["#{@language}.ocr"] = build_homoglyph_fixture("ocr")
      else
        fixtures["#{@language}.ocr"] = build_diacritic_fixture("ocr")
      end
      fixtures
    end

    private

    def alpha?(word)
      word.match?(/\A\p{L}+\z/)
    end

    def common_words(min_len, max_len, limit)
      @ordered.first(limit).select { |w| alpha?(w) && w.length.between?(min_len, max_len) }.uniq
    end

    def build_fold_index
      return {} unless Kotoshu::Postcorrect::Diacritics.language?(@language)

      index = {}
      @words.each do |word|
        key = Kotoshu::Postcorrect::Diacritics.fold(word, @language)
        index[key] ||= word
      end
      index
    end

    def build_fold_groups
      return {} unless Kotoshu::Postcorrect::Diacritics.language?(@language)

      groups = Hash.new { |h, k| h[k] = [] }
      @words.first(20_000).each do |word|
        next unless alpha?(word) && word.length.between?(3, 10)

        groups[Kotoshu::Postcorrect::Diacritics.fold(word, @language)] << word
      end
      groups.each_value(&:uniq!)
      groups.select { |_key, words| words.length > 1 }
    end

    def context_words(count)
      pool = common_words(3, 10, 3000)
      Array.new(count) { pool[@rng.rand(pool.length)] }
    end

    def take(candidates, count)
      candidates.uniq { |before, _after| before }.shuffle(random: @rng).first(count)
    end

    # --- candidate builders: each returns [[before, after], ...] ---

    def asr_nonword_candidates
      neighbours = qwerty_neighbours
      out = []
      common_words(5, 11, 12_000).each do |word|
        chars = word.chars
        op = @rng.rand(3)
        corrupted = case op
                    when 0 # adjacent transposition of two interior letters
                      i = 1 + @rng.rand([chars.length - 3, 1].max)
                      next if chars[i] == chars[i + 1]

                      copy = chars.dup
                      copy[i], copy[i + 1] = copy[i + 1], copy[i]
                      copy.join
                    when 1 # interior deletion
                      i = 1 + @rng.rand(chars.length - 2)
                      (chars[0...i] + chars[(i + 1)..]).join
                    else # keyboard-neighbour substitution (not the first letter)
                      i = 1 + @rng.rand(chars.length - 1)
                      nbrs = neighbours[chars[i]]
                      next if nbrs.nil? || nbrs.empty?

                      copy = chars.dup
                      copy[i] = nbrs[@rng.rand(nbrs.length)]
                      copy.join
                    end
        next if corrupted == word || corrupted.length < 4
        next unless alpha?(corrupted)
        next if @set.include?(corrupted)

        out << [corrupted, word]
        break if out.length >= 60
      end
      out
    end

    def qwerty_neighbours
      positions = Kotoshu::Keyboard::Layouts::QWERTY::KEY_POSITIONS
      letters = positions.select { |ch, _pos| ch.match?(/\A[a-z]\z/) }
      neighbours = {}
      letters.each do |ch, (row, col)|
        neighbours[ch] = letters.filter_map do |other, (orow, ocol)|
          next if other == ch
          next unless (row - orow).abs <= 1 && (col - ocol).abs <= 1

          other
        end
      end
      neighbours
    end

    def ocr_confusion_candidates(script)
      entries = Kotoshu::Postcorrect::Confusions::OCR.select { |e| e.scripts.include?(script) }
      words = common_words(4, 12, 15_000)
      per_entry = entries.map do |entry|
        hits = []
        words.each do |word|
          idx = word.index(entry.to)
          next if idx.nil?

          corrupted = word.dup
          corrupted[idx, entry.to.length] = entry.from
          next if corrupted == word
          next if @set.include?(corrupted)
          next unless corrupted.match?(/\A[\p{L}\p{Nd}]+\z/)
          next unless corrupted.match?(/\p{L}/)

          hits << [corrupted, word]
          break if hits.length >= 12
        end
        hits
      end
      # Interleave the entries so the fixture covers the table.
      interleaved = []
      index = 0
      loop do
        added = false
        per_entry.each do |hits|
          next if index >= hits.length

          interleaved << hits[index]
          added = true
        end
        break unless added

        index += 1
      end
      interleaved
    end

    def diacritic_candidates
      out = []
      common_words(4, 12, 20_000).each do |word|
        folded = Kotoshu::Postcorrect::Diacritics.fold(word, @language)
        next if folded == word || folded.length < 4
        next unless alpha?(folded)
        next if @set.include?(folded)
        next unless @fold_index[folded] == word

        out << [folded, word]
        break if out.length >= 60
      end
      out
    end

    def homoglyph_candidates(script)
      lookalikes = Kotoshu::Postcorrect::Confusions::LOOKALIKES
      out = []
      common_words(4, 12, 15_000).each do |word|
        chars = word.chars
        eligible = chars.each_index.select do |i|
          mapping = lookalikes[chars[i]]
          mapping && mapping[:latin] && mapping[:latin] != chars[i]
        end
        next if eligible.empty?

        # Prefer a position after the first character.
        i = eligible.find(&:positive?) || eligible.first
        latin = lookalikes[chars[i]][:latin]
        corrupted = chars.dup
        corrupted[i] = latin
        corrupted = corrupted.join
        next if corrupted == word || @set.include?(corrupted)

        out << [corrupted, word]
        break if out.length >= 60
      end
      out
    end

    def split_candidates
      pool = common_words(2, 6, 800)
      out = []
      pool.each do |left|
        pool.each do |right|
          joined = left + right
          next unless joined.length.between?(7, 12)
          next if @set.include?(joined)
          next unless alpha?(joined)

          # The corrector takes the earliest cut whose two parts are both
          # words; the generated pair must already be that earliest cut.
          earlier = (2...left.length).none? do |cut|
            @set.include?(left[0...cut]) && @set.include?(left[cut..] + right)
          end
          next unless earlier

          out << [joined, "#{left} #{right}"]
          break if out.length >= 20
        end
        break if out.length >= 20
      end
      out
    end

    def merge_candidates
      out = []
      common_words(6, 14, 8000).each do |word|
        next unless alpha?(word)

        cut = (2..(word.length - 2)).find do |c|
          left = word[0...c]
          right = word[c..]
          next false if @set.include?(left) && @set.include?(right)

          # Keep the join from being pre-empted by a strong single-token
          # fix (OCR table patterns in either part).
          !strong_pattern?(left) && !strong_pattern?(right)
        end
        next if cut.nil?

        left = word[0...cut]
        right = word[cut..]
        out << ["#{left} #{right}", word]
        break if out.length >= 20
      end
      out
    end

    def strong_pattern?(text)
      %w[rn vv cl li].any? { |pat| text.include?(pat) }
    end

    # --- fixture assembly ---

    def provenance
      { "generator" => "eval/postcorrect/build_fixtures.rb", "seed" => @seed }
    end

    def make_item(id, source, klass, context, before, after)
      pos = @rng.rand(context.length + 1)
      tokens = context.dup.insert(pos, before)
      prefix = tokens[0...pos].join(" ")
      start = prefix.empty? ? 0 : prefix.length + 1
      byte_start = prefix.bytesize + (prefix.empty? ? 0 : 1)
      input = tokens.join(" ")
      expected_tokens = context.dup.insert(pos, after)
      {
        "id" => id,
        "source" => source,
        "language" => @language,
        "class" => klass,
        "input" => input,
        "expected" => expected_tokens.join(" "),
        "errors" => [{
          "class" => klass,
          "start" => start,
          "end" => start + before.length,
          "byteStart" => byte_start,
          "byteEnd" => byte_start + before.bytesize,
          "before" => before,
          "after" => after
        }],
        "provenance" => provenance
      }
    end

    def make_clean(id, source, klass, words)
      {
        "id" => id,
        "source" => source,
        "language" => @language,
        "class" => klass,
        "input" => words.join(" "),
        "expected" => words.join(" "),
        "errors" => [],
        "provenance" => provenance
      }
    end

    def add_edits(records, source, klass, pairs, count)
      take(pairs, count).each do |before, after|
        id = format("%s.%s.%03d", @language, source, records.length + 1)
        context = context_words(2 + @rng.rand(2))
        records << make_item(id, source, klass, context, before, after)
      end
    end

    def add_clean(records, source, count)
      count.times do
        id = format("%s.%s.%03d", @language, source, records.length + 1)
        records << make_clean(id, source, "clean", context_words(3 + @rng.rand(2)))
      end
    end

    def add_clean_realword(records, source, count)
      pairs = clean_realword_pairs
      take(pairs, count).each do |pair|
        id = format("%s.%s.%03d", @language, source, records.length + 1)
        context = context_words(2 + @rng.rand(2))
        records << make_clean(id, source, "clean_realword", context + pair)
      end
    end

    def clean_realword_pairs
      if @fold_groups.any?
        @fold_groups.values.select { |words| words.length >= 2 }
          .map { |words| words.first(2) }
          .select { |pair| pair.length == 2 }
          .shuffle(random: Random.new(@seed + 3))
      else
        HOMOPHONE_PAIRS.select { |a, b| @set.include?(a) && @set.include?(b) }
          .map { |pair| pair.map(&:downcase) }
      end
    end

    def build_asr_fixture(source)
      records = []
      add_edits(records, source, "asr_nonword", asr_nonword_candidates, 10)
      add_edits(records, source, "split", split_candidates, 4)
      add_edits(records, source, "merge", merge_candidates, 4)
      add_clean(records, source, 4)
      add_clean_realword(records, source, 2)
      records
    end

    def build_ocr_fixture(source)
      records = []
      add_edits(records, source, "ocr_confusion", ocr_confusion_candidates(:latin), 14)
      add_edits(records, source, "split", split_candidates, 3)
      add_edits(records, source, "merge", merge_candidates, 3)
      add_clean(records, source, 4)
      add_clean_realword(records, source, 2)
      records
    end

    def build_diacritic_fixture(source)
      records = []
      add_edits(records, source, "diacritic_drop", diacritic_candidates, 8)
      add_edits(records, source, "ocr_confusion", ocr_confusion_candidates(:latin), 6)
      add_clean(records, source, 3)
      add_clean_realword(records, source, 2)
      records
    end

    def build_homoglyph_fixture(source)
      script = @language == "ru" ? :cyrillic : :greek
      records = []
      add_edits(records, source, "homoglyph", homoglyph_candidates(script), 8)
      add_edits(records, source, "ocr_confusion", ocr_confusion_candidates(script), 6)
      add_clean(records, source, 4)
      records
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = {
    freq_dir: PostcorrectEval::Lexicon::DEFAULT_FREQ_DIR,
    dict_dir: PostcorrectEval::Lexicon::DEFAULT_DICT_DIR,
    out: File.expand_path("fixtures", __dir__),
    seed: PostcorrectEval::FixtureBuilder::DEFAULT_SEED,
    languages: %w[en fr de es pl vi tr ru el]
  }
  OptionParser.new do |opts|
    opts.banner = "Usage: build_fixtures.rb [options]"
    opts.on("--freq-dir DIR", "frequency-list-kelly data directory") { |v| options[:freq_dir] = v }
    opts.on("--dict-dir DIR", "dictionaries directory (for tr)") { |v| options[:dict_dir] = v }
    opts.on("--out DIR", "output fixture directory") { |v| options[:out] = v }
    opts.on("--seed N", Integer, "random seed") { |v| options[:seed] = v }
    opts.on("--languages LIST", "comma-separated languages") { |v| options[:languages] = v.split(",") }
  end.parse!

  require "fileutils"
  FileUtils.mkdir_p(options[:out])
  summary = {}
  options[:languages].each do |language|
    builder = PostcorrectEval::FixtureBuilder.new(
      language: language, freq_dir: options[:freq_dir],
      dict_dir: options[:dict_dir], seed: options[:seed]
    )
    builder.build.each do |name, records|
      path = File.join(options[:out], "#{name}.jsonl")
      File.write(path, records.map { |record| JSON.generate(record) }.join("\n") + "\n")
      counts = records.group_by { |r| r["class"] }.transform_values(&:length)
      summary[name] = { "items" => records.length, "classes" => counts }
      puts "#{name}: #{records.length} items #{counts.inspect} -> #{path}"
    end
  end
  File.write(File.join(options[:out], "manifest.json"),
             JSON.pretty_generate("seed" => options[:seed],
                                  "generator" => "eval/postcorrect/build_fixtures.rb",
                                  "fixtures" => summary))
end
