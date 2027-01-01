# frozen_string_literal: true

module Kotoshu
  module Postcorrect
    # One token-level correction with exact offsets into the input text.
    #
    # +char_start+..+char_end+ and +byte_start+..+byte_end+ are
    # end-exclusive offsets into the original text. +line+ and +column+
    # are 1-based positions of the first character. +before+ is the
    # input span and +after+ its replacement (which may contain a space
    # for a :split edit, or none for a :merge edit). +confidence+ is a
    # heuristic ranking score in [0, 1], not a calibrated probability.
    Edit = Struct.new(
      :char_start, :char_end, :byte_start, :byte_end,
      :line, :column, :before, :after,
      :kind, :rule, :confidence, :distance, :alternatives,
      keyword_init: true
    )

    # The result of one post-correction run.
    #
    # +real_word_corrections+ is always false: the module only rewrites
    # tokens that are not dictionary words, because no calibrated
    # contextual layer is shipped to decide real-word edits.
    # +limits+ states the boundaries of the run in plain language.
    Result = Struct.new(
      :text, :corrected, :edits, :source, :language, :token_count,
      :real_word_corrections, :limits,
      keyword_init: true
    ) do
      def changed?
        !edits.empty?
      end
    end
  end
end
