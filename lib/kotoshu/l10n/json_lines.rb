# frozen_string_literal: true

require "yeptris"

module Kotoshu
  module L10n
    # Maps JSON object keys to 1-based source lines. Callers walk the
    # parsed document in document order and ask for each key in turn; a
    # cursor advances through the raw text so repeated leaf names resolve
    # to their own occurrence.
    class JsonLines
      def initialize(text)
        @text = text.to_s
        @cursor = 0
        @newlines = []
        @text.scan("\n") { @newlines << Regexp.last_match.begin(0) }
      end

      # Line of the next occurrence of +key+ followed by a colon.
      #
      # @param key [String]
      # @return [Integer] 1-based line (1 when not found)
      def next_line(key)
        needle = Yeptris::JSON.dump(key.to_s)
        pos = find_key(needle, @cursor) || find_key(needle, 0)
        return 1 if pos.nil?

        @cursor = pos + needle.length
        idx = @newlines.bsearch_index { |offset| offset >= pos }
        (idx || @newlines.size) + 1
      end

      private

      def find_key(needle, from)
        pos = from
        loop do
          idx = @text.index(needle, pos)
          return nil if idx.nil?

          after = idx + needle.length
          return idx if @text[after..] =~ /\A\s*:/

          pos = after
        end
      end
    end
  end
end
