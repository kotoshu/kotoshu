# frozen_string_literal: true

require_relative "document"

module Kotoshu
  module Documents
    # Built-in {Document} tokenizer for AsciiDoc and Metanorma sources.
    #
    # Extracts the prose the checkers should read — paragraphs, section
    # titles, list items, admonition bodies and table cell text — into
    # {TextNode}s whose +text+ is an exact slice of the source, so every
    # finding maps back to a precise source offset and line/column. The
    # markup that is not prose is skipped:
    #
    # - source, listing, literal and passthrough blocks (----, ....,
    #   ++++ and fenced blocks) and their delimiters
    # - comment blocks (////) and // line comments
    # - attribute entries (:name: value) and attribute references ({name})
    # - block attribute and anchor lines ([source,...], [NOTE], [[id]])
    # - include/image/toc and conditional directives
    # - inline monospace, passthrough, math, HTML tags and link targets
    #
    # Inline formatting markers (bold, italic, heading markers, list
    # markers) are dropped while their inner text is kept. Section
    # titles are emitted as nodes with format :heading and metadata
    # { level: }, list items as :list_item with { list:, number: } for
    # ordered items.
    class AsciidocDocument < Document
      BLOCK_DELIMITERS = [
        /\A-{4,}[ \t]*\z/,  # listing / source
        /\A\.{4,}[ \t]*\z/, # literal
        /\A\+{4,}[ \t]*\z/, # passthrough
        /\A\/{4,}[ \t]*\z/, # comment block
        /\A`{3,}[ \t]*\z/   # fenced fallback
      ].freeze
      TABLE_DELIMITER = /\A\|={3,}[ \t]*\z/
      STRUCTURAL_DELIMITER = /\A(?:={4,}|\*{4,}|_{4,}|--)[ \t]*\z/
      ATTRIBUTE_ENTRY = /\A:[A-Za-z0-9_][A-Za-z0-9_-]*!?:/
      BLOCK_ATTRIBUTE = /\A\[.*\]\z/
      ANCHOR = /\A\[\[.*\]\]\z/
      DIRECTIVE = /\A(?:include|image|toc|video|audio|ifeval|ifdef|ifndef|endif)::/
      COMMENT_LINE = %r{\A//(?!/)}
      HEADING = /\A(=+)[ \t]+(.+?)[ \t]*\z/
      ADMONITION = /\A(NOTE|TIP|IMPORTANT|WARNING|CAUTION):[ \t]+/
      UNORDERED_ITEM = /\A([ \t]*)(\*{1,5}|-|\u2022)[ \t]+/
      ORDERED_ITEM = /\A([ \t]*)(?:(\d+)\.|(\.{1,5}))[ \t]+/
      BLOCK_TITLE = /\A\.([^\s.].*)\z/
      CELL_PREFIX = /\A\d+\+\|?/

      INLINE = /
        (?<link>
          (?:link|xref|mailto):[^\s\[\]]*\[(?<ltext>[^\]]*)\]
          | https?:\/\/[^\s\[\]]+\[(?<utext>[^\]]*)\]
          | <<[^,>]+,\s*(?<xtext>[^>]+)>>
        )
        |
        (?<skip>
          `[^`]+`
          | \+\+\+.*?\+\+\+
          | pass:[a-z]*\[[^\]]*\]
          | (?:latexmath|stem):\[[^\]]*\]
          | \+[^+\s][^+]*?\+
          | https?:\/\/[^\s\[]+(?!\[)
          | \{[A-Za-z0-9_-]+\}
          | <[^>]+>
          | <<[^,>]+>>
        )
        |
        (?<fmt>
          \*\*(?<btext>[^*]+)\*\*
          | __(?<itext>[^_]+)__
          | \*(?<b1>[^*\s][^*]*?)\*
          | _(?<i1>[^_\s][^_]*?)_
          | \#(?<h1>[^#\s][^#]*?)\#
          | \^(?<s1>[^\^\s][^\^]*?)\^
          | ~(?<sub1>[^~\s][^~]*?)~
        )
      /x

      # Build a document from an AsciiDoc source string.
      #
      # @param source [String]
      # @param language_code [String, nil]
      # @param suppressions [Array, nil] defaults to scanning the source
      # @return [AsciidocDocument]
      def self.from_string(source, language_code: nil, suppressions: nil)
        source = source.to_s
        nodes = new_scanner(source).call
        nodes = [empty_node] if nodes.empty?
        new(
          text_nodes: nodes,
          source: source,
          format: :asciidoc,
          language_code: language_code,
          suppressions: suppressions
        )
      end

      # Build a document from an AsciiDoc file.
      #
      # @param path [String]
      # @param language_code [String, nil]
      # @return [AsciidocDocument]
      def self.from_file(path, language_code: nil)
        from_string(File.read(path), language_code: language_code)
      end

      def self.empty_node
        position = SourcePosition.new(offset: 0, line: 1, column: 1)
        TextNode.new(
          text: "", source_range: SourceRange.new(start_pos: position, end_pos: position),
          flattened_offset: 0, format: :prose, metadata: {}
        )
      end

      def self.new_scanner(source)
        Scanner.new(source)
      end

      # Line-oriented AsciiDoc prose scanner. One instance per document.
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
          @block_end = nil
          @prev_nonblank = false
          ordered_counter = 0
          offset = 0
          @source.each_line do |line|
            body = line.chomp
            newline_offset = offset + body.length
            emit_synthetic_break(offset - 1) if offset.positive? && @prev_nonblank &&
              !@block_end && block_start?(body)
            @prose_line = false
            before_nodes = @nodes.length
            if @block_end
              @block_end = nil if body.match?(@block_end)
            else
              ordered_counter = scan_line(body, offset, ordered_counter)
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
        # admonition, list item, block title or table row), which gets a
        # paragraph break before it.
        def block_start?(body)
          return false if body.strip.empty?
          return false if BLOCK_DELIMITERS.any? { |pattern| body.match?(pattern) }
          return false if body.match?(TABLE_DELIMITER) || body.match?(STRUCTURAL_DELIMITER)
          return false if body.match?(ATTRIBUTE_ENTRY) || body.match?(BLOCK_ATTRIBUTE)
          return false if body.match?(ANCHOR) || body.match?(DIRECTIVE) || body.match?(COMMENT_LINE)

          body.match?(HEADING) || body.match?(ADMONITION) ||
            body.match?(ORDERED_ITEM) || body.match?(UNORDERED_ITEM) ||
            body.match?(BLOCK_TITLE) || body.lstrip.start_with?("|")
        end

        def emit_synthetic_break(newline_offset)
          emit(newline_offset, newline_offset + 1, format: :separator)
        end

        # @return [Integer] the ordered-list counter for the next line
        def scan_line(body, offset, ordered_counter)
          # Enter a skip block on a delimiter line (listing, literal,
          # passthrough, comment block, fenced).
          delimiter = BLOCK_DELIMITERS.find { |pattern| body.match?(pattern) }
          if delimiter
            @block_end = block_end_for(delimiter, body)
            return 0
          end

          return 0 if body.strip.empty?
          return 0 if body.match?(STRUCTURAL_DELIMITER)
          return 0 if body.match?(TABLE_DELIMITER)
          return 0 if body.match?(ATTRIBUTE_ENTRY)
          return 0 if body.match?(BLOCK_ATTRIBUTE)
          return 0 if body.match?(ANCHOR)
          return 0 if body.match?(DIRECTIVE)
          return 0 if body.match?(COMMENT_LINE)

          if (match = body.match(HEADING))
            start = offset + match.begin(2)
            finish = offset + match.end(2)
            emit(start, finish, format: :heading, metadata: { level: match[1].length })
            return 0
          end

          @prose_line = true
          if (match = body.match(ADMONITION))
            emit_inline(body, offset, match.end(0))
            return 0
          end

          @prose_line = true
          if (match = body.match(ORDERED_ITEM))
            text_start = match.end(0)
            number = match[2] ? match[2].to_i : ordered_counter + 1
            emit_inline(body, offset, text_start, format: :list_item,
                                                  metadata: { list: :ordered, number: number },
                                                  metadata_only_first: true)
            return number
          end

          @prose_line = true
          if (match = body.match(UNORDERED_ITEM))
            emit_inline(body, offset, match.end(0), format: :list_item,
                                                    metadata: { list: :unordered },
                                                    metadata_only_first: true)
            return 0
          end

          @prose_line = true
          if (match = body.match(BLOCK_TITLE))
            emit_inline(body, offset, match.begin(1))
            return 0
          end

          @prose_line = true
          if body.lstrip.start_with?("|")
            scan_table_row(body, offset)
            return 0
          end

          @prose_line = true
          emit_inline(body, offset, 0)
          0
        end

        def block_end_for(_delimiter, body)
          # Closing delimiter is the same kind of marker run.
          if body.match?(/\A-{4,}/)
            /\A-{4,}[ \t]*\z/
          elsif body.match?(/\A\.{4,}/)
            /\A\.{4,}[ \t]*\z/
          elsif body.match?(/\A\+{4,}/)
            /\A\+{4,}[ \t]*\z/
          elsif body.match?(%r{\A/{4,}})
            %r{\A/{4,}[ \t]*\z}
          else
            /\A`{3,}[ \t]*\z/
          end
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

            prefix = cell.match(CELL_PREFIX)
            lead = prefix ? prefix.end(0) : 0
            s = lead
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

        # Emit the whitespace between table cells (the pipes are markup
        # and are dropped) so cells do not run together in the prose.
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

        # Emit prose nodes for +body+ starting at +from+ (character
        # index in the line), skipping inline markup.
        def emit_inline(body, line_offset, from, limit: nil, format: :prose, metadata: {},
                        metadata_only_first: false)
          limit ||= body.length
          segment = body[from...limit]
          return if segment.nil? || segment.empty?

          base = line_offset + from
          first = true
          emit_part = lambda do |s, e|
            next if e <= s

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
            link_name = if match[:ltext] then :ltext
                        elsif match[:utext] then :utext
                        elsif match[:xtext] then :xtext
                        end
            if link_name
              emit_part.call(base + match.begin(link_name), base + match.end(link_name))
            else
              fmt_name = if match[:btext] then :btext
                         elsif match[:itext] then :itext
                         elsif match[:b1] then :b1
                         elsif match[:i1] then :i1
                         elsif match[:h1] then :h1
                         elsif match[:s1] then :s1
                         elsif match[:sub1] then :sub1
                         end
              if fmt_name
                emit_part.call(base + match.begin(fmt_name), base + match.end(fmt_name))
              end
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
          SourceRange.new(
            start_pos: position(start_offset),
            end_pos: position(end_offset)
          )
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
