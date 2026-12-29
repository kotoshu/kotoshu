# frozen_string_literal: true

module Kotoshu
  module Grammar
    # SentencePiece Unigram tokenizer (DeBERTa-v3 family) — the Ruby
    # twin needed to run a deberta grammar tagger fully locally.
    #
    # Semantics are frozen by fixtures generated from HuggingFace
    # DebertaV2TokenizerFast (scripts/deberta_spm_convert.py):
    # - per-word encoding prefixes "▁" (metaspace, per word)
    # - normalization is the precompiled charsmap ONLY — despite the
    #   proto's "nmt_nfkc" name it is weaker than full NFKC ("ﬁ",
    #   "…", fullwidth forms pass through and hit [UNK])
    # - segmentation is Unigram Viterbi over piece scores (NOT pair
    #   BPE — pieces like "ström" are reachable only via Viterbi)
    # - a chunk present in the vocab is returned whole
    # - unknown characters take the minimum vocab score; consecutive
    #   unknowns fuse into a single [UNK] (the 256 <0xXX> pieces are
    #   dead entries in the HF-converted fast tokenizer)
    class SpmBpe
      CLS = 1
      SEP = 2
      METASPACE = "▁"
      MAX_PIECE_CHARS = 32

      # @param pieces_path [String] pieces.json from deberta_spm_convert
      # @param charsmap_path [String] charsmap.json (per-codepoint)
      def initialize(pieces_path, charsmap_path)
        require "yeptris"
        @piece_id = {}
        @piece_score = {}
        scores = []
        Yeptris::JSON.load(File.read(pieces_path)).each_with_index do |p, i|
          next if p["type"] == 6 # dead byte pieces in the HF-fast path

          @piece_id[p["piece"]] = i
          @piece_score[p["piece"]] = p["score"]
          scores << p["score"]
        end
        @unk_score = scores.min
        @unk = @piece_id["[UNK]"]
        @chars = Yeptris::JSON.load(File.read(charsmap_path))
        @cache = {}
      end

      # Token ids for a word list (HF is_split_into_words semantics:
      # each word encodes with its own "▁" prefix — fixture-frozen).
      #
      # @param words [Array<String>]
      # @return [Array<Integer>] with [CLS]/[SEP] framing
      def encode_words(words)
        ids = [CLS]
        words.each { |w| ids.concat(word_ids(w.to_s)) }
        ids << SEP
      end

      # Token ids for raw text: charsmap, spaces -> "▁", dummy prefix.
      def encode(text)
        ids = [CLS]
        piece = "#{METASPACE}#{normalize(text).tr(' ', METASPACE)}"
        ids.concat(segment_ids(piece))
        ids << SEP
      end

      # Word-piece alignment for encode_words output.
      #
      # @param words [Array<String>]
      # @return [Array<Integer, nil>]
      def alignment(words)
        align = [nil]
        words.each_with_index do |w, i|
          align.concat(word_ids(w.to_s).map { i })
        end
        align << nil
      end

      def mask_for(ids)
        ids.map { 1 }
      end

      private

      def word_ids(word)
        @cache[word] ||= segment_ids("#{METASPACE}#{normalize(word).tr(' ', METASPACE)}")
      end

      def normalize(text)
        # canonical composition only — the precompiled charsmap
        # composes e+U+0301 -> é but leaves compatibility forms
        # (ﬁ, …, fullwidth) untouched (fixture-frozen)
        text = UnicodeNormalization.nfc(text)
        text.each_char.map { |c| @chars.fetch(format("%04X", c.ord), c) }.join
      end

      # Unigram Viterbi: best[end] is the max total score of any
      # segmentation of piece[0...end]. Unknown single characters
      # take the minimum vocab score.
      def segment_ids(piece)
        whole = @piece_id[piece]
        return [whole] if whole

        n = piece.length
        best = Array.new(n + 1, -Float::INFINITY)
        best[0] = 0.0
        back = Array.new(n + 1) # piece length ending at this position
        (1..n).each do |end_i|
          lo = [end_i - MAX_PIECE_CHARS, 0].max
          (lo...end_i).each do |start|
            prev = best[start]
            next if prev == -Float::INFINITY

            sub = piece[start...end_i]
            id = @piece_id[sub]
            score = if id
                      @piece_score[sub]
                    else
                      (end_i - start == 1 ? @unk_score : nil)
                    end
            next if score.nil?

            total = prev + score
            next if total <= best[end_i]

            best[end_i] = total
            back[end_i] = end_i - start
          end
        end
        segments = []
        pos = n
        while pos.positive?
          len = back[pos]
          segments.unshift(piece[(pos - len)...pos])
          pos -= len
        end
        fuse_unknown(segments)
      end

      # Consecutive unknown segments collapse into a single [UNK].
      def fuse_unknown(segments)
        out = []
        unknown_run = false
        segments.each do |seg|
          if @piece_id[seg]
            out << @piece_id[seg]
            unknown_run = false
          else
            unless unknown_run
              out << @unk
              unknown_run = true
            end
          end
        end
        out
      end
    end
  end
end
