# frozen_string_literal: true

module Kotoshu
  module Postcorrect
    # Original OCR confusion table and cross-script look-alike table.
    #
    # The table is written for this project from glyph similarity, not
    # copied from a third-party rule set. Each entry names the glyph
    # sequence OCR produces (+from+), the glyphs it stands for (+to+),
    # and a weight in [0, 1] used as the heuristic confidence of a
    # candidate built from that entry.
    #
    # Two classes of confusion are modelled:
    #
    # - OCR glyph confusions (+:ocr+): multi-character splits such as
    #   +rn+ for +m+ and +vv+ for +w+, and digit-for-letter reads such
    #   as +0+ for +o+ or +1+ for +l+ / +i+ inside a word token.
    # - Cross-script look-alikes (+:homoglyph+): Latin, Cyrillic and
    #   Greek letters that share a glyph (Cyrillic a/e/o/p/c/x, Greek
    #   omicron/alpha/nu/rho/tau and so on). A token mixing scripts is
    #   normalised towards its dominant script; a token in a single
    #   script is never rewritten to another script.
    module Confusions
      OcrEntry = Struct.new(:from, :to, :weight, :rule, :scripts, keyword_init: true)

      # Single-character and multi-character OCR confusions, per token
      # script. +weight+ is the confidence a candidate from this entry
      # carries (before the multi-replacement discount).
      OCR = [
        # Latin multi-character splits.
        OcrEntry.new(from: "rn", to: "m", weight: 0.86, rule: "ocr:rn->m", scripts: %i[latin]),
        OcrEntry.new(from: "vv", to: "w", weight: 0.84, rule: "ocr:vv->w", scripts: %i[latin]),
        OcrEntry.new(from: "cl", to: "d", weight: 0.80, rule: "ocr:cl->d", scripts: %i[latin]),
        OcrEntry.new(from: "li", to: "h", weight: 0.70, rule: "ocr:li->h", scripts: %i[latin]),
        # Digit-for-letter reads inside a word token.
        OcrEntry.new(from: "0", to: "o", weight: 0.86, rule: "ocr:0->o", scripts: %i[latin]),
        OcrEntry.new(from: "1", to: "l", weight: 0.82, rule: "ocr:1->l", scripts: %i[latin]),
        OcrEntry.new(from: "1", to: "i", weight: 0.82, rule: "ocr:1->i", scripts: %i[latin]),
        OcrEntry.new(from: "5", to: "s", weight: 0.80, rule: "ocr:5->s", scripts: %i[latin]),
        OcrEntry.new(from: "8", to: "b", weight: 0.72, rule: "ocr:8->b", scripts: %i[latin]),
        OcrEntry.new(from: "6", to: "g", weight: 0.70, rule: "ocr:6->g", scripts: %i[latin]),
        OcrEntry.new(from: "9", to: "g", weight: 0.55, rule: "ocr:9->g", scripts: %i[latin]),
        OcrEntry.new(from: "2", to: "z", weight: 0.60, rule: "ocr:2->z", scripts: %i[latin]),
        # Cyrillic digit confusions (digit for a Cyrillic letter).
        OcrEntry.new(from: "0", to: "о", weight: 0.86, rule: "ocr:0->о", scripts: %i[cyrillic]),
        OcrEntry.new(from: "3", to: "з", weight: 0.78, rule: "ocr:3->з", scripts: %i[cyrillic]),
        # Greek digit confusions.
        OcrEntry.new(from: "0", to: "ο", weight: 0.86, rule: "ocr:0->ο", scripts: %i[greek]),
        OcrEntry.new(from: "1", to: "ι", weight: 0.78, rule: "ocr:1->ι", scripts: %i[greek])
      ].freeze

      # Look-alike groups across Latin, Cyrillic and Greek. Every char in
      # a group is a candidate replacement for any other char in the
      # same group when the token mixes scripts.
      LOOKALIKE_GROUPS = [
        %w[a а α], %w[A А Α],
        %w[c с], %w[C С],
        %w[e е ε], %w[E Е Ε],
        %w[o о ο], %w[O О Ο],
        %w[p р ρ], %w[P Р Ρ],
        %w[x х χ], %w[X Х Χ],
        %w[y у], %w[Y У],
        %w[i і ι], %w[I І Ι],
        %w[j ј], %w[J Ј],
        %w[s ѕ], %w[S Ѕ],
        %w[v ν], %w[V Ν],
        %w[t τ], %w[T Τ],
        %w[k κ], %w[K Κ],
        %w[u υ], %w[U Υ],
        %w[B В Β], %w[H Н Η], %w[M М Μ], %w[Z Ζ]
      ].freeze

      # char => { script => lookalike char in that script }
      LOOKALIKES = begin
        table = {}
        LOOKALIKE_GROUPS.each do |group|
          group.each do |ch|
            script = Tokenizer.script_of(ch)
            next if script.nil?

            table[ch] ||= {}
            group.each do |other|
              other_script = Tokenizer.script_of(other)
              next if other_script.nil? || table[ch].key?(other_script)

              table[ch][other_script] = other
            end
            table[ch][script] = ch unless table[ch].key?(script)
          end
        end
        table.freeze
      end

      SCRIPTS = %i[latin cyrillic greek].freeze

      module_function

      # OCR entries that apply to a token whose letter script is +script+.
      #
      # @param script [Symbol]
      # @return [Array<OcrEntry>]
      def ocr_entries_for(script)
        OCR.select { |entry| entry.scripts.include?(script) }
      end

      # Every non-overlapping candidate position in +token+ for +entries+.
      #
      # @param token [String]
      # @param entries [Array<OcrEntry>]
      # @return [Array<Hash>] each with :start, :length, :to, :weight,
      #   :rule, :distance
      def positions(token, entries)
        chars = token.chars
        hits = []
        entries.each do |entry|
          from = entry.from.chars
          next if from.empty? || from.length > chars.length

          case_sensitive = entry.from.match?(/\p{Nd}/)
          haystack = if case_sensitive
                       chars
                     else
                       # Keep one element per character: a downcase that
                       # expands (İ -> i + combining dot) falls back to
                       # the original character so positions stay aligned.
                       chars.map do |c|
                         d = c.downcase
                         d.length == 1 ? d : c
                       end
                     end
          needle = case_sensitive ? from : from.map(&:downcase)
          i = 0
          while i <= haystack.length - needle.length
            if haystack[i, needle.length] == needle
              segment = chars[i, from.length].join
              hits << {
                start: i,
                length: from.length,
                to: apply_case(entry.to, segment),
                weight: entry.weight,
                rule: entry.rule
              }
            end
            i += 1
          end
        end
        hits
      end

      # Candidate strings from replacing one or two non-overlapping
      # confusion positions in +token+.
      #
      # @param token [String]
      # @param entries [Array<OcrEntry>]
      # @param max_replacements [Integer] 1 or 2
      # @return [Array<Hash>] each with :candidate, :rule, :weight,
      #   :distance
      def replacement_candidates(token, entries, max_replacements: 2)
        chars = token.chars
        hits = positions(token, entries)
        return [] if hits.empty?

        out = []
        hits.each do |hit|
          text = replace_span(chars, [hit])
          conf = hit[:weight].round(4)
          out << { candidate: text, rule: hit[:rule], weight: conf, distance: 1 }
        end
        return out if max_replacements < 2 || hits.length < 2

        # Pairwise combinations of non-overlapping positions, bounded.
        limit = [hits.length, 12].min
        pairs = 0
        (0...limit).each do |a|
          ((a + 1)...limit).each do |b|
            ha = hits[a]
            hb = hits[b]
            next unless ha[:start] + ha[:length] <= hb[:start]

            pairs += 1
            break if pairs > 48

            text = replace_span(chars, [ha, hb].sort_by { |h| h[:start] })
            conf = (ha[:weight] * hb[:weight] * 0.9).round(4)
            rule = "#{ha[:rule]}+#{hb[:rule]}"
            out << { candidate: text, rule: rule, weight: conf, distance: 2 }
          end
        end
        out
      end

      # Normalise cross-script look-alikes towards the token's dominant
      # script. Returns [] when the token does not mix Latin, Cyrillic or
      # Greek letters.
      #
      # @param token [String]
      # @return [Array<Array(String, String)>] [candidate, rule] pairs
      def homoglyph_candidates(token)
        chars = token.chars
        counts = Hash.new(0)
        first_seen = {}
        chars.each_with_index do |ch, idx|
          script = Tokenizer.script_of(ch)
          next unless SCRIPTS.include?(script)

          counts[script] += 1
          first_seen[script] ||= idx
        end
        return [] if counts.length < 2

        dominant = counts.keys.max_by { |s| [counts[s], -first_seen[s]] }
        mapped = 0
        minority = []
        out = chars.each_with_index.map do |ch, idx|
          script = Tokenizer.script_of(ch)
          if script && script != dominant && SCRIPTS.include?(script) &&
              (replacement = LOOKALIKES.dig(ch, dominant)) && replacement != ch
            mapped += 1
            first_seen[script] ||= idx
            minority << script unless minority.include?(script)
            replacement
          else
            ch
          end
        end
        return [] if mapped.zero?

        rule = "homoglyph:#{minority.join('+')}->#{dominant}"
        [[out.join, rule]]
      end

      # Substitute +hits+ (sorted, non-overlapping) into +chars+.
      def replace_span(chars, hits)
        out = +""
        cursor = 0
        hits.each do |hit|
          out << chars[cursor...hit[:start]].join
          out << hit[:to]
          cursor = hit[:start] + hit[:length]
        end
        out << chars[cursor..].join
        out
      end

      # Preserve the case pattern of the matched segment in +replacement+.
      def apply_case(replacement, segment)
        has_upper = segment.match?(/\p{Lu}/)
        return replacement unless has_upper

        if segment.length > 1 && segment == segment.upcase
          replacement.upcase
        else
          replacement[0].upcase + replacement[1..].to_s
        end
      end
    end
  end
end
