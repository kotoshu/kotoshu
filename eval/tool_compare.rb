# frozen_string_literal: true

# Corpus-based comparison of kotoshu check against typos-cli and
# codespell on identical text (issue #527): true positives, false
# positives (corrupted and clean corpus), wall time and peak RSS.
#
# Usage (from the repository root):
#   ruby -Ilib eval/tool_compare.rb [--out DIR] [--injections N]
#
# Prerequisites:
#   - `kotoshu setup en` (the cached en dictionary; no network here)
#   - `typos` on PATH
#   - codespell on PATH (or pass --codespell PATH)
#
# The clean corpus is eval/tool_compare/corpus.txt; the script injects
# deterministic adjacent-letter transpositions (seed 20270102) and
# records every injected typo in the output JSON, so the run is
# reproducible. Results are written to <out>/result.json.

require "json"
require "open3"
require "fileutils"
require "rbconfig"
require "optparse"
require "set"

module ToolCompare
  ROOT = File.expand_path("..", __dir__)
  CORPUS = File.join(__dir__, "tool_compare", "corpus.txt")
  SEED = 20_270_102
  DEFAULT_INJECTIONS = 12
  DEFAULT_OUT = File.join(Dir.home, ".cache", "kotoshu-2027", "tool-compare")

  module_function

  def main(argv)
    options = parse_options(argv)
    out_dir = options[:out]
    FileUtils.mkdir_p(out_dir)

    clean = File.read(CORPUS, encoding: "UTF-8")
    corrupted, injected, rejected = corrupt(clean, options[:injections])
    clean_path = File.join(out_dir, "corpus.clean.txt")
    typos_path = File.join(out_dir, "corpus.typos.txt")
    File.write(clean_path, clean, encoding: "UTF-8")
    File.write(typos_path, corrupted, encoding: "UTF-8")

    injected_words = injected.map { |item| item["typo"].downcase }
    tools = {
      "kotoshu" => kotoshu_command,
      "typos" => [options[:typos], "--format", "json"],
      "codespell" => [options[:codespell], "--quiet-level", "3"]
    }

    results = {}
    tools.each do |name, base_cmd|
      clean_words = run_tool(base_cmd + [clean_path], name, out_dir)[:words]
      corrupted_run = run_tool(base_cmd + [typos_path], name, out_dir)
      words = corrupted_run[:words].map(&:downcase)
      tp = words.count { |word| injected_words.include?(word) }
      results[name] = {
        "true_positives" => tp,
        "injected" => injected_words.size,
        "false_positives" => (words.size - tp),
        "clean_false_positives" => clean_words.size,
        "clean_flagged" => clean_words,
        "flagged" => corrupted_run[:words],
        "missed" => injected_words - words,
        "wall_ms" => corrupted_run[:wall_ms],
        "peak_rss_kb" => corrupted_run[:peak_rss_kb],
        "exit_status" => corrupted_run[:status]
      }
    end

    payload = {
      "corpus" => "eval/tool_compare/corpus.txt",
      "corpus_words" => clean.split.length,
      "seed" => SEED,
      "injections_requested" => options[:injections],
      "injected" => injected,
      "rejected_candidates" => rejected,
      "method" => {
        "corruption" => "adjacent-letter transposition in a word of 5+ letters",
        "true_positive" => "a flagged word equal (case-insensitive) to an injected typo",
        "false_positive" => "a flag on the corrupted corpus whose word is not an injected typo",
        "clean_false_positive" => "a flag on the clean corpus",
        "wall_ms" => "monotonic wall time of one process run (cold process, warm OS cache)",
        "peak_rss_kb" => "maximum resident set size reported by /usr/bin/time"
      },
      "tools" => {
        "kotoshu" => kotoshu_version_for_report,
        "typos" => tool_version(tools["typos"].first, ["--version"]),
        "codespell" => tool_version(tools["codespell"].first, ["--version"])
      },
      "results" => results
    }
    File.write(File.join(out_dir, "result.json"), JSON.pretty_generate(payload))
    puts JSON.pretty_generate(payload)
    payload
  end

  def parse_options(argv)
    options = {
      out: DEFAULT_OUT,
      injections: DEFAULT_INJECTIONS,
      typos: "typos",
      codespell: "codespell"
    }
    OptionParser.new do |parser|
      parser.on("--out DIR", "output directory") { |value| options[:out] = File.expand_path(value) }
      parser.on("--injections N", Integer, "number of typos to inject") { |value| options[:injections] = value }
      parser.on("--typos PATH", "typos executable") { |value| options[:typos] = value }
      parser.on("--codespell PATH", "codespell executable") { |value| options[:codespell] = value }
    end.parse!(argv)
    options
  end

  def corrupt(text, count)
    rng = Random.new(SEED)
    words = text.scan(/[A-Za-z]+/).select { |word| word.length >= 5 && word == word.downcase }
    candidates = words.uniq.shuffle(random: rng)
    injected = []
    rejected = []
    corrupted = text.dup
    used_corpus_words = Set.new(text.scan(/[A-Za-z]+/).map(&:downcase))
    candidates.each do |word|
      break if injected.size >= count

      typo = transposed(word, rng)
      if typo.nil? || used_corpus_words.include?(typo) || injected.any? { |item| item["typo"] == typo }
        rejected << word
        next
      end
      target = corrupted.sub(/\b#{Regexp.escape(word)}\b/, typo)
      next if target == corrupted

      injected << { "word" => word, "typo" => typo }
      corrupted = target
      used_corpus_words << typo
    end
    [corrupted, injected, rejected]
  end

  def transposed(word, rng)
    positions = (1...(word.length - 1)).to_a
    return nil if positions.empty?

    10.times do
      index = positions[rng.rand(positions.length)]
      chars = word.chars
      chars[index], chars[index + 1] = chars[index + 1], chars[index]
      candidate = chars.join
      return candidate if candidate != word
    end
    nil
  end

  def kotoshu_command
    [RbConfig.ruby, "-I", File.join(ROOT, "lib"), File.join(ROOT, "exe", "kotoshu"),
     "check", "--language", "en", "--format", "json"]
  end

  def kotoshu_version_for_report
    stdout, _stderr, _status = Open3.capture3(RbConfig.ruby, "-I", File.join(ROOT, "lib"),
                                              File.join(ROOT, "exe", "kotoshu"), "version")
    stdout.lines.first.to_s.strip
  end

  def tool_version(command, args)
    stdout, _stderr, _status = Open3.capture3(command, *args)
    stdout.lines.first.to_s.strip
  rescue Errno::ENOENT
    nil
  end

  # Run one tool and parse the flagged words.
  def run_tool(cmd, name, out_dir)
    env = tool_env(out_dir)
    timed = time_command(cmd)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    stdout, stderr, status = if timed
                               Open3.capture3(env, *timed)
                             else
                               Open3.capture3(env, *cmd)
                             end
    elapsed = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(1)
    words = parse_output(name, stdout)
    { words: words, wall_ms: elapsed, status: status.exitstatus,
      peak_rss_kb: parse_rss(stderr, timed) }
  end

  def tool_env(out_dir)
    {
      "XDG_CONFIG_HOME" => File.join(out_dir, "isolated-config"),
      "KOTOSHU_PERSONAL_DIC" => File.join(out_dir, "no-personal.dic")
    }
  end

  # Prefix the command with /usr/bin/time when available so peak RSS
  # can be read from stderr. Returns nil when time is unavailable.
  def time_command(cmd)
    time_bin = ["/usr/bin/time", "/bin/time"].find { |path| File.executable?(path) }
    return nil unless time_bin

    flag = RUBY_PLATFORM.include?("darwin") ? "-l" : "-v"
    [time_bin, flag, *cmd]
  end

  def parse_rss(stderr, timed)
    return nil unless timed
    return nil if stderr.nil? || stderr.empty?

    if RUBY_PLATFORM.include?("darwin") && stderr =~ /(\d+)\s+maximum resident set size/
      Regexp.last_match(1).to_i / 1024
    elsif stderr =~ /Maximum resident set size \(kbytes\):\s+(\d+)/
      Regexp.last_match(1).to_i
    end
  end

  def parse_output(name, stdout)
    case name
    when "kotoshu"
      payload = JSON.parse(stdout)
      payload.fetch("errors").map { |error| error["word"] }
    when "typos"
      stdout.lines.filter_map do |line|
        next nil if line.strip.empty?

        entry = JSON.parse(line)
        entry["typo"] if entry["type"] == "typo"
      end
    when "codespell"
      stdout.lines.filter_map do |line|
        match = line.match(/:\d+: (.+?) ==> /)
        match && match[1].strip
      end
    else
      raise ArgumentError, "unknown tool #{name}"
    end
  rescue JSON::ParserError, KeyError => e
    raise "cannot parse #{name} output: #{e.message}\n#{stdout[0, 500]}"
  end
end

ToolCompare.main(ARGV) if $PROGRAM_NAME == __FILE__
