# frozen_string_literal: true

module Kotoshu
  module Grammar
    # Chinese word segmentation for the CJK GEC lane (TODO.multilang-grammar/05+07).
    #
    # Port of jieba's DAG + max-prob-path cut (HMM=False path), fixture-frozen
    # against jieba 0.42.1 output (spec/fixtures/zh_segment_fixtures.json).
    # Deviation from jieba v1: unknown multi-char buffers yield per-character
    # (jieba's finalseg Viterbi over BEMS is pending) — never fires on the
    # frozen fixtures, where every buffer is in-dictionary.
    #
    # GECToR labels are word-semantics, so segmentation precedes tagging
    # (owner law: char-level labeling does not work).
    class ZhSegmenter
      HAN = /[一-鿕]/
      # Runs are matched whole; keep the Han range literal inside the
      # character class — interpolating a Regexp there inserts its
      # `(?-mix:` syntax as class characters and drops Latin text (#489).
      RUNS = /[一-鿕]+|[^\s一-鿕]+|\s+/

      # @param dict_path [String] "word freq" lines (jieba dict.txt, POS-stripped)
      def initialize(dict_path)
        @freq = {}
        total = 0
        File.foreach(dict_path) do |line|
          parts = line.split(" ")
          next unless parts.size >= 2

          word = parts[0]
          f = parts[1].to_i
          next if f <= 0

          @freq[word] = f
          total += f
        end
        # prefix marks with freq 0 — jieba's trie containment check
        @freq.keys.each do |w|
          (1...w.length).each do |l|
            pre = w[0, l]
            @freq[pre] = 0 unless @freq.key?(pre)
          end
        end
        @log_total = Math.log(total)
        @min_log = Math.log(1) - @log_total
      end

      # @param text [String]
      # @return [Array<String>] tokens (Han segments + per-char punctuation)
      def segment(text)
        tokens = []
        text.to_s.scan(RUNS) do |run|
          if HAN.match?(run)
            tokens.concat(cut_han(run))
          elsif run.match?(/\S/)
            tokens.concat(run.each_char.select { |c| c.match?(/\S/) })
          end
        end
        tokens
      end

      private

      def cut_han(run)
        dag = build_dag(run)
        route = calc_route(run, dag)
        out = []
        buf = +""
        x = 0
        n = run.length
        while x < n
          y = route[x][1] + 1
          word = run[x...y]
          if y - x == 1
            buf << word
            x = y
          else
            flush_buf(buf, out)
            buf = +""
            out << word
            x = y
          end
        end
        flush_buf(buf, out)
        out
      end

      def flush_buf(buf, out)
        return if buf.empty?

        if buf.length == 1 || @freq[buf]
          out << buf
        else
          buf.each_char { |c| out << c }
        end
      end

      def build_dag(s)
        dag = {}
        n = s.length
        n.times do |k|
          list = []
          i = k
          frag = s[k]
          while i < n && @freq.key?(frag)
            list << i if @freq[frag] > 0
            i += 1
            frag = s[k..i]
          end
          list << k if list.empty?
          dag[k] = list
        end
        dag
      end

      def calc_route(s, dag)
        n = s.length
        route = Array.new(n + 1)
        route[n] = [0.0, 0]
        (n - 1).downto(0) do |x|
          best = nil
          dag[x].each do |y|
            f = @freq[s[x..y]] || 1
            score = Math.log(f > 0 ? f : 1) - @log_total + route[y + 1][0]
            best = [score, y] if best.nil? || score > best[0]
          end
          route[x] = best
        end
        route
      end
    end
  end
end
