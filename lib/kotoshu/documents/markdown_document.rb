# frozen_string_literal: true

require_relative "document"

module Kotoshu
  module Documents
    # Built-in {Document} tokenizer for Markdown sources.
    #
    # Extracts prose — paragraphs, ATX headings, list items, blockquote
    # text and table cells — into {TextNode}s whose +text+ is an exact
    # slice of the source. Skipped markup:
    #
    # - fenced code blocks (``` or ~~~) and their delimiters
    # - inline code spans, images, link targets, bare URLs, HTML tags
    # - YAML front matter (--- ... ---) at the top of the file
    # - HTML comments (<!-- ... -->)
    # - link reference definitions ([id]: url) and horizontal rules
    #
    # Headings get format :heading with metadata { level: }; list items
    # get :list_item with { list: :ordered|:unordered, number: }.
    class MarkdownDocument < Document
      FENCE = /\A[ \t]{0,3}(`{3,}|~{3,})/
      HEADING = /\A[ \t]{0,3}(\#{1,6})[ \t]+(.+?)[ \t]*#*[ \t]*\z/
      LIST_DEFINITION = /\A[ \t]{0,3}\[[^\]]+\]:[ \t]+\S/
      RULE = /\A[ \t]{0,3}(?:[-*_][ \t]*){3,}\z/
      UNORDERED_ITEM = /\A([ \t]*)([-*+])[ \t]+/
      ORDERED_ITEM = /\A([ \t]*)(\d+)[.)][ \t]+/
      BLOCKQUOTE = /\A([ \t]*>[ \t]?)+/
      TABLE_SEPARATOR = /\A[ \t]*\|?[ \t]*:?-{2,}:?[ \t]*(?:\|[ \t]*:?-{2,}:?[ \t]*)+\|?[ \t]*\z/
      CELL_PREFIX = /\A/

      INLINE = /
        (?<link>
          \[(?<ltext>[^\]]+)\]\((?:[^()\s]|\([^)]*\))*\)
          | \[(?<rtext>[^\]]+)\]\[[^\]]*\]
          | \[\^(?<ftext>[^\]]+)\]
        )
        |
        (?<skip>
          `+[^`]+`+
          | !\[[^\]]*\]\([^)]*\)
          | <[^>]+>
          | https?:\/\/[^\s)\]>]+
        )
        |
        (?<fmt>
          \*\*(?<btext>[^*]+)\*\*
          | __(?<itext>[^_]+)__
          | ~~(?<stext>[^~]+)~~
          | \\\\(?<esctext>.)
          | (?<![[:alnum:]])\*(?<b1>[^*\s][^*]*?)\*(?![[:alnum:]])
          | (?<![[:alnum:]])_(?<i1>[^_\s][^_]*?)_(?![[:alnum:]])
        )
      /x

      # Build a document from a Markdown source string.
      #
      # @param source [String]
      # @param language_code [String, nil]
      # @param suppressions [Array, nil]
      # @return [MarkdownDocument]
      def self.from_string(source, language_code: nil, suppressions: nil)
        source = source.to_s
        nodes = Scanner.new(source).call
        nodes = [AsciidocDocument.empty_node] if nodes.empty?
        new(
          text_nodes: nodes,
          source: source,
          format: :markdown,
          language_code: language_code,
          suppressions: suppressions
        )
      end

      # Build a document from a Markdown file.
      #
      # @param path [String]
      # @param language_code [String, nil]
      # @return [MarkdownDocument]
      def self.from_file(path, language_code: nil)
        from_string(File.read(path), language_code: language_code)
      end

      # Line-oriented Markdown prose scanner.
      #
      # @api private
      class Scanner
        def initialize(source)
          @source = source
          @nodes = []
          @flattened = 0
          @line_starts = [0]
          source.each_char.with_index do |ch, index|
            @line_starts << (index + 1) if ch == "\n"
          end
        end

        # @return [Array<TextNode>]
        def call
          @fence = nil
          @prev_nonblank = false
          @in_frontmatter = false
          offset = 0
          lines = @source.each_line.to_a
          lines.each_with_index do |line, index|
            body = line.chomp
            newline_offset = offset + body.length
            emit_synthetic_break(offset - 1) if offset.positive? && @prev_nonblank &&
              !@fence && !@in_frontmatter &&
              block_start?(body)
            @prose_line = false
            before_nodes = @nodes.length
            if index.zero? && body.strip == "---"
              @in_frontmatter = true
            elsif @in_frontmatter
              @in_frontmatter = false if body.strip == "---"
            elsif @fence
              @fence = nil if body.match?(/\A[ \t]{0,3}#{Regexp.escape(@fence[0])}{#{@fence.size},}[ \t]*\z/)
            else
              scan_line(body, offset)
            end
            produced = @nodes.length > before_nodes
            if newline_offset < @source.length && (produced || !@prose_line)
              emit_separator(newline_offset)
            end
            @prev_nonblank = !body.strip.empty?
            offset += line.length
          end
          @nodes
        end

        private

        # True when +body+ starts a block-level prose element (heading,
        # list item or table row), which gets a paragraph break before it.
        def block_start?(body)
          return false if body.strip.empty?
          return false if body.match?(RULE) || body.match?(LIST_DEFINITION) ||
            body.match?(TABLE_SEPARATOR) || comment_line?(body)

          body.match?(HEADING) || body.match?(ORDERED_ITEM) ||
            body.match?(UNORDERED_ITEM) || body.lstrip.start_with?("|")
        end

        def emit_synthetic_break(newline_offset)
          emit(newline_offset, newline_offset + 1, format: :separator)
        end

        def scan_line(body, offset)
          if (match = body.match(FENCE))
            @fence = match[1]
            return
          end
          return if body.strip.empty?
          return if body.match?(RULE)
          return if body.match?(LIST_DEFINITION)
          return if body.match?(TABLE_SEPARATOR)
          return if comment_line?(body)

          if (match = body.match(HEADING))
            start = offset + match.begin(2)
            finish = offset + match.end(2)
            emit(start, finish, format: :heading, metadata: { level: match[1].length })
            return
          end

          @prose_line = true
          if (match = body.match(ORDERED_ITEM))
            emit_inline(body, offset, match.end(0), format: :list_item,
                                                    metadata: { list: :ordered,
                                                                number: match[2].to_i },
                                                    metadata_only_first: true)
            return
          end

          @prose_line = true
          if (match = body.match(UNORDERED_ITEM))
            text_start = match.end(0)
            if (task = body[text_start..].match(/\A\[[ xX]\][ \t]+/))
              text_start += task.end(0)
            end
            emit_inline(body, offset, text_start, format: :list_item,
                                                  metadata: { list: :unordered },
                                                  metadata_only_first: true)
            return
          end

          @prose_line = true
          stripped = body.sub(BLOCKQUOTE, "")
          if stripped.length < body.length
            emit_inline(body, offset, body.length - stripped.length)
            return
          end

          @prose_line = true
          if body.lstrip.start_with?("|")
            scan_table_row(body, offset)
            return
          end

          @prose_line = true
          emit_inline(body, offset, 0)
        end

        def comment_line?(body)
          stripped = body.lstrip
          (stripped.start_with?("<!--") && stripped.end_with?("-->")) ||
            stripped.match?(/\A<!--.*?-->\z/)
        end

        def scan_table_row(body, offset)
          return unless body.include?("|")

          positions = []
          body.to_enum(:scan, /(?<!\\)\|/).each { positions << Regexp.last_match.begin(0) }
          positions << body.length
          cells = []
          (0...(positions.length - 1)).each do |i|
            cell_start = positions[i] + 1
            cell_end = positions[i + 1]
            cell = body[cell_start...cell_end]
            next if cell.nil?

            s = 0
            s += 1 while s < cell.length && cell[s].match?(/\s/)
            e = cell.length
            e -= 1 while e > s && cell[e - 1].match?(/\s/)
            next if e <= s

            cells << [cell_start + s, cell_start + e]
          end
          cells.each_with_index do |(s, e), index|
            emit_inline(body, offset, s, limit: e, format: :cell,
                                         metadata_only_first: true)
            next_cell = cells[index + 1]
            next unless next_cell

            emit_gap(body, offset, e, next_cell[0])
          end
        end

        def emit_gap(body, offset, from, to)
          pos = from
          while pos < to
            if body[pos] == "|"
              pos += 1
              next
            end
            finish = pos
            finish += 1 while finish < to && body[finish] != "|"
            emit_plain(offset + pos, offset + finish, :separator, {})
            pos = finish
          end
        end

        # Emit prose nodes for +body+ starting at +from+.
        def emit_inline(body, line_offset, from, limit: nil, format: :prose, metadata: {},
                        metadata_only_first: false)
          limit ||= body.length
          segment = body[from...limit]
          return if segment.nil? || segment.empty?

          base = line_offset + from
          first = true
          emit_part = lambda do |s, e|
            if e <= s
              next
            end

            if metadata_only_first && !first
              emit_plain(s, e, :prose, {})
            else
              emit_plain(s, e, format, metadata)
            end
            first = false
          end

          pos = 0
          while pos < segment.length
            match = INLINE.match(segment, pos)
            if match.nil?
              emit_part.call(base + pos, base + segment.length) unless segment[pos..].strip.empty?
              break
            end

            if match.begin(0) > pos && !segment[pos...match.begin(0)].strip.empty?
              emit_part.call(base + pos, base + match.begin(0))
            end
            if match[:ltext] || match[:rtext] || match[:ftext]
              name = if match[:ltext] then :ltext
                     elsif match[:rtext] then :rtext
                     elsif match[:ftext] then :ftext
                     end
              emit_part.call(base + match.begin(name), base + match.end(name)) if name
            elsif match[:btext] || match[:itext] || match[:stext] || match[:esctext] ||
                match[:b1] || match[:i1]
              name = if match[:btext] then :btext
                     elsif match[:itext] then :itext
                     elsif match[:stext] then :stext
                     elsif match[:esctext] then :esctext
                     elsif match[:b1] then :b1
                     else :i1
                     end
              emit_part.call(base + match.begin(name), base + match.end(name))
            end
            pos = match.end(0)
          end
        end

        def emit_plain(start_offset, end_offset, format, metadata)
          return if end_offset <= start_offset

          emit(start_offset, end_offset, format: format, metadata: metadata)
        end

        def emit(start_offset, end_offset, format: :prose, metadata: {})
          return if end_offset <= start_offset

          text = @source[start_offset...end_offset]
          node = TextNode.new(
            text: text,
            source_range: source_range(start_offset, end_offset),
            flattened_offset: @flattened,
            format: format,
            metadata: metadata
          )
          @flattened += text.length
          @nodes << node
        end

        def emit_separator(newline_offset)
          emit(newline_offset, newline_offset + 1, format: :separator)
        end

        def source_range(start_offset, end_offset)
          SourceRange.new(start_pos: position(start_offset), end_pos: position(end_offset))
        end

        def position(offset)
          line = @line_starts.bsearch_index { |start| start > offset } || @line_starts.length
          line_offset = @line_starts[line - 1]
          SourcePosition.new(offset: offset, line: line, column: offset - line_offset + 1)
        end
      end
    end
  end
end
