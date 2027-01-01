# frozen_string_literal: true

module Kotoshu
  module L10n
    # ICU MessageFormat syntax validation, argument extraction and prose
    # masking. Implements the subset translators use: simple arguments
    # ({name}), typed arguments ({n, number}, {d, date}, ...), plural /
    # select / selectordinal with nested branches and offset, and ICU
    # apostrophe quoting.
    #
    # @example
    #   result = Kotoshu::L10n::Icu.parse("Hi {name}")
    #   result.errors     # => []
    #   result.arguments  # => ["name"]
    #   result.masked     # => "Hi       "
    module Icu
      Error = Struct.new(:message, :offset, keyword_init: true)
      Result = Struct.new(:errors, :arguments, :masked, keyword_init: true)

      SIMPLE_TYPES = %w[number date time spellout ordinal duration].freeze
      PLURAL_TYPES = %w[plural selectordinal select].freeze
      KNOWN_TYPES = (SIMPLE_TYPES + PLURAL_TYPES).freeze
      WHITESPACE = [" ", "\t", "\n", "\r"].freeze
      DELIMITERS = (WHITESPACE + [",", "{", "}"]).freeze

      class << self
        # Parse +text+ and return errors, argument names and a masked copy.
        #
        # @param text [String]
        # @return [Result]
        def parse(text)
          Parser.new(text).parse
        end

        # @param text [String]
        # @return [String] same-length text with ICU syntax blanked
        def mask(text)
          parse(text).masked
        end
      end

      # Recursive-descent parser behind {Icu.parse}.
      class Parser
        def initialize(text)
          @text = text.to_s
          @chars = @text.chars
          @len = @chars.length
          @i = 0
          @masked = Array.new(@len, false)
          @errors = []
          @arguments = []
        end

        def parse
          parse_message(stop_at_brace: false, in_plural: false, opener: nil)
          Result.new(errors: @errors, arguments: @arguments, masked: build_masked)
        end

        private

        def error(message, offset)
          @errors << Error.new(message: message, offset: offset)
        end

        def mask_at(index)
          @masked[index] = true if index >= 0 && index < @len
        end

        def current
          @chars[@i]
        end

        def at_end?
          @i >= @len
        end

        def skip_ws
          while !at_end? && WHITESPACE.include?(current)
            mask_at(@i)
            @i += 1
          end
        end

        def parse_message(stop_at_brace:, in_plural:, opener:)
          while !at_end?
            ch = current
            case ch
            when "'"
              parse_apostrophe
            when "{"
              parse_argument(in_plural: in_plural)
            when "}"
              if stop_at_brace
                mask_at(@i)
                @i += 1
                return
              end
              error("Unmatched '}'", @i)
              mask_at(@i)
              @i += 1
            when "#"
              mask_at(@i) if in_plural
              @i += 1
            else
              @i += 1
            end
          end
          error("Unclosed argument or branch (missing '}')", opener) if stop_at_brace && opener
        end

        # ICU apostrophe rules: '' is a literal apostrophe; an apostrophe
        # before {, } or # starts a quoted literal up to the next single
        # apostrophe; any other apostrophe is literal.
        def parse_apostrophe
          nxt = @chars[@i + 1]
          if nxt == "'"
            @i += 2
          elsif ["{", "}", "#"].include?(nxt)
            @i += 1
            while !at_end?
              if current == "'"
                if @chars[@i + 1] == "'"
                  @i += 2
                  next
                end
                @i += 1
                break
              end
              @i += 1
            end
          else
            @i += 1
          end
        end

        def parse_argument(in_plural:)
          open = @i
          mask_at(@i)
          @i += 1
          skip_ws
          if at_end?
            error("Unclosed argument (missing '}')", open)
            return
          end
          if current == "}"
            error("Empty argument '{}'", open)
            mask_at(@i)
            @i += 1
            return
          end

          name = read_token
          if name.empty?
            error("Expected argument name", @i)
            recover_argument(open)
            return
          end
          @arguments << name
          skip_ws
          if at_end?
            error("Unclosed argument '#{name}' (missing '}')", open)
            return
          end
          if current == "}"
            mask_at(@i)
            @i += 1
            return
          end
          unless current == ","
            error("Expected ',' or '}' after argument '#{name}'", @i)
            recover_argument(open)
            return
          end
          mask_at(@i)
          @i += 1
          skip_ws
          type_offset = @i
          type = read_token
          if type.empty?
            error("Expected argument type after '#{name},'", type_offset)
            recover_argument(open)
            return
          end
          unless KNOWN_TYPES.include?(type)
            error("Unknown ICU argument type '#{type}'", type_offset)
            recover_argument(open)
            return
          end
          skip_ws
          if at_end?
            error("Unclosed argument '#{name}' (missing '}')", open)
            return
          end
          if current == "}"
            mask_at(@i)
            @i += 1
            return
          end
          unless current == ","
            error("Expected ',' or '}' after type '#{type}'", @i)
            recover_argument(open)
            return
          end
          mask_at(@i)
          @i += 1
          if PLURAL_TYPES.include?(type)
            parse_plural_style(name, type, open)
          else
            parse_simple_style(name, open)
          end
        end

        # Reads a name/type token, blanking it in the mask.
        def read_token
          start = @i
          until at_end? || DELIMITERS.include?(current)
            mask_at(@i)
            @i += 1
          end
          @chars[start...@i].join
        end

        def parse_simple_style(name, open)
          depth = 1
          while !at_end?
            ch = current
            case ch
            when "{"
              depth += 1
              mask_at(@i)
              @i += 1
            when "}"
              depth -= 1
              mask_at(@i)
              @i += 1
              return if depth.zero?
            when "'"
              parse_apostrophe
            else
              mask_at(@i) unless ["\n", "\r"].include?(ch)
              @i += 1
            end
          end
          error("Unclosed argument '#{name}' (missing '}')", open)
        end

        def parse_plural_style(name, type, open)
          had_error = false
          skip_ws
          if type != "select" && consume_offset(type, name)
            had_error = true if @offset_error
            @offset_error = false
            skip_ws
          end
          selectors = []
          loop do
            skip_ws
            if at_end?
              error("Unclosed #{type} argument '#{name}' (missing '}')", open)
              had_error = true
              break
            end
            if current == "}"
              mask_at(@i)
              @i += 1
              break
            end
            selector = read_selector
            if selector.empty?
              error("Expected selector in #{type} argument '#{name}'", @i)
              had_error = true
              recover_argument(open)
              break
            end
            unless valid_selector?(selector)
              error("Invalid selector '#{selector}' in #{type} argument '#{name}'", @i - selector.length)
              had_error = true
              recover_argument(open)
              break
            end
            selectors << selector
            skip_ws
            if at_end?
              error("Unclosed #{type} argument '#{name}' (missing '}')", open)
              had_error = true
              break
            end
            unless current == "{"
              error("Expected '{' after selector '#{selector}' in #{type} argument '#{name}'", @i)
              had_error = true
              recover_argument(open)
              break
            end
            branch_open = @i
            mask_at(@i)
            @i += 1
            parse_message(stop_at_brace: true, in_plural: type != "select", opener: branch_open)
          end
          return if had_error || selectors.empty?

          error("#{type} argument '#{name}' is missing the 'other' branch", open) unless selectors.include?("other")
        end

        def consume_offset(_type, name)
          return false unless @chars[@i, 7].join == "offset:"

          7.times do |k|
            mask_at(@i + k)
          end
          @i += 7
          start = @i
          while !at_end? && current =~ /\d/
            mask_at(@i)
            @i += 1
          end
          if @i == start
            error("Expected a number after 'offset:' in plural argument '#{name}'", start)
            @offset_error = true
          end
          true
        end

        def read_selector
          start = @i
          until at_end? || DELIMITERS.include?(current)
            mask_at(@i)
            @i += 1
          end
          @chars[start...@i].join
        end

        def valid_selector?(selector)
          selector.start_with?("=") ? selector.match?(/\A=\d+\z/) : true
        end

        # Consume the rest of a malformed argument to its closing brace,
        # tracking nested braces, so later arguments still parse.
        def recover_argument(open)
          depth = 1
          while !at_end?
            ch = current
            mask_at(@i) unless ["\n", "\r"].include?(ch)
            if ch == "{"
              depth += 1
            elsif ch == "}"
              depth -= 1
              @i += 1
              return if depth.zero?

              next
            end
            @i += 1
          end
          error("Unclosed argument (missing '}')", open)
        end

        def build_masked
          @chars.each_with_index.map do |ch, i|
            if @masked[i] && ch != "\n" && ch != "\r"
              " "
            else
              ch
            end
          end.join
        end
      end
    end
  end
end
