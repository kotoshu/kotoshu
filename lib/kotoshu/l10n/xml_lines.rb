# frozen_string_literal: true

module Kotoshu
  module L10n
    # Locates the 1-based source line of every opening XML tag in a
    # document. Neither Moxml nor REXML exposes line numbers, so the raw
    # text is scanned with comments, CDATA sections, processing
    # instructions and doctype declarations skipped before tag matching.
    module XmlLines
      Entry = Struct.new(:name, :text, :line, keyword_init: true)

      TOKEN = /<!--.*?-->|<!\[CDATA\[.*?\]\]>|<\?.*?\?>|<!DOCTYPE[^>]*>|<\/?([A-Za-z_][\w:.-]*)(?:[^>"']|"[^"]*"|'[^']*')*\/?>/m

      class << self
        # @param xml [String] raw XML document
        # @return [Array<Entry>] opening tags in document order
        def index(xml)
          newlines = newline_offsets(xml)
          entries = []
          pos = 0
          while (match = xml.match(TOKEN, pos))
            pos = match.end(0)
            name = match[1]
            next if name.nil? || match[0].start_with?("</")

            entries << Entry.new(name: name, text: match[0], line: line_at(newlines, match.begin(0)))
          end
          entries
        end

        private

        def newline_offsets(text)
          offsets = []
          text.scan("\n") { offsets << Regexp.last_match.begin(0) }
          offsets
        end

        def line_at(newlines, pos)
          idx = newlines.bsearch_index { |offset| offset >= pos }
          (idx || newlines.size) + 1
        end
      end
    end
  end
end
