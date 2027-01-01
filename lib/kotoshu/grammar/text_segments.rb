# frozen_string_literal: true

module Kotoshu
  module Grammar
    # Sentence and paragraph segmentation over plain prose, shared by
    # the document-scoped rules (plain-language, house-style and legal
    # packs). Offsets are 0-based character offsets into the prose
    # string; +end_offset+ is inclusive, matching {Grammar::Checker}'s
    # finding convention.
    module TextSegments
      # One sentence and its character span in the prose.
      Sentence = Struct.new(:text, :start_offset, :end_offset, keyword_init: true) do
        def word_count
          TextSegments.words(text).length
        end
      end

      # One paragraph and its character span in the prose.
      Paragraph = Struct.new(:text, :start_offset, :end_offset, :sentences, keyword_init: true) do
        def word_count
          TextSegments.words(text).length
        end
      end

      # Abbreviations whose trailing period does not end a sentence.
      ABBREVIATIONS = %w[
        e.g i.e etc vs cf al approx fig figs eq eqs ref refs para paras
        vol vols ch sec art nos pp ed eds
      ].freeze

      module_function

      # Words as runs of alphanumerics with internal apostrophes or
      # hyphens ("don't", "ISO/IEC" counts as two runs around "/").
      #
      # @param text [String]
      # @return [Array<String>]
      def words(text)
        text.to_s.scan(/[[:alnum:]]+(?:['’\-][[:alnum:]]+)*/)
      end

      # Words with inclusive character offsets in +text+.
      #
      # @param text [String]
      # @return [Array<Hash>] [{word:, start_offset:, end_offset:}]
      def words_with_offsets(text)
        text = text.to_s
        [].tap do |result|
          text.scan(/[[:alnum:]]+(?:['’\-][[:alnum:]]+)*/) do
            match = Regexp.last_match
            result << {
              word: match[0],
              start_offset: match.begin(0),
              end_offset: match.end(0) - 1
            }
          end
        end
      end

      # Split prose into sentences. A period does not end a sentence
      # when it is a decimal point, follows a known abbreviation, or
      # closes an initialism ("U.S.").
      #
      # @param text [String]
      # @return [Array<Sentence>]
      def sentences(text)
        text = text.to_s
        result = []
        start = 0
        pos = 0
        while pos < text.length
          ch = text[pos]
          unless ".!?".include?(ch)
            pos += 1
            next
          end

          finish = pos
          finish += 1 while finish < text.length && ".!?".include?(text[finish])
          followed = finish >= text.length || text[finish].match?(/\s/)
          boundary = followed && !(ch == "." && single_dot_continues?(text, pos, finish))
          if boundary
            append_sentence(result, text, start, finish)
            start = finish
          end
          pos = finish
        end
        append_sentence(result, text, start, text.length) if start < text.length
        result
      end

      # Split prose into paragraphs separated by blank lines, with the
      # sentences of each paragraph resolved against the same offsets.
      #
      # @param text [String]
      # @return [Array<Paragraph>]
      def paragraphs(text)
        text = text.to_s
        result = []
        pos = 0
        while pos < text.length
          pos += 1 while pos < text.length && text[pos].match?(/\s/)
          break if pos >= text.length

          stop = text.index(/\n[ \t]*\n/, pos) || text.length
          finish = stop
          finish -= 1 while finish > pos && text[finish - 1].match?(/\s/)
          body = text[pos...finish]
          unless body.empty?
            sents = sentences(body).map do |sentence|
              Sentence.new(
                text: sentence.text,
                start_offset: sentence.start_offset + pos,
                end_offset: sentence.end_offset + pos
              )
            end
            result << Paragraph.new(
              text: body, start_offset: pos, end_offset: finish - 1, sentences: sents
            )
          end
          pos = stop
        end
        result
      end

      # Append a trimmed sentence for +text[start...finish]+ (finish
      # exclusive).
      #
      # @api private
      def append_sentence(result, text, start, finish)
        left = start
        left += 1 while left < finish && text[left].match?(/\s/)
        right = finish
        right -= 1 while right > left && text[right - 1].match?(/\s/)
        return if right <= left

        result << Sentence.new(text: text[left...right], start_offset: left,
                               end_offset: right - 1)
      end

      # True when the single period at +pos+ continues the same
      # sentence (decimal number, abbreviation, or initialism).
      #
      # @api private
      def single_dot_continues?(text, pos, finish)
        return true if finish == pos + 1 && decimal_point?(text, pos)

        finish == pos + 1 && abbreviation_before?(text, pos)
      end

      # @api private
      def decimal_point?(text, pos)
        pos.positive? && pos + 1 < text.length &&
          text[pos - 1].match?(/\d/) && text[pos + 1].match?(/\d/)
      end

      # @api private
      def abbreviation_before?(text, pos)
        before = text[0...pos]
        token = before[/([[:alpha:]](?:[[:alpha:].]*[[:alpha:]])?)\z/, 1]
        return false if token.nil?

        lower = token.downcase
        return true if ABBREVIATIONS.include?(lower)
        return true if token.match?(/\A(?:[[:alpha:]]\.)+[[:alpha:]]\z/) &&
          token.scan(/[[:alpha:]]/).all? { |c| c == c.upcase }

        # Single capital initial ("J. Smith").
        token.length == 1 && token == token.upcase && text[pos + 1..].to_s.match?(/\A\s+[A-Z]/)
      end
    end
  end
end
