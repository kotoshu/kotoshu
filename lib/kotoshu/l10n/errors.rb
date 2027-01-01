# frozen_string_literal: true

module Kotoshu
  module L10n
    # Raised when a catalog cannot be parsed. +line+ is the 1-based line
    # when the reader knows it.
    class ParseError < StandardError
      attr_reader :line

      def initialize(message, line: nil)
        @line = line
        super(line ? "line #{line}: #{message}" : message)
      end
    end

    # Raised when a file's format cannot be determined or read.
    class UnsupportedFormatError < StandardError
    end
  end
end
