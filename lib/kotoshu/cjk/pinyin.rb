# frozen_string_literal: true

module Kotoshu
  module Cjk
    # Pinyin syllable helpers for the homophone candidate layer.
    #
    # Three comparison levels are supported:
    #
    # - :strict    same syllable including the tone digit (的 de vs 得 de);
    # - :toneless  same syllable ignoring the tone (xian4 vs xian2);
    # - :fuzzy     toneless plus the common Mandarin confusable pairs
    #              (z/zh, c/ch, s/sh, n/l initials; en/eng, in/ing,
    #              an/ang, ian/iang, uan/uang finals).
    #
    # The fuzzy pairs are standard Mandarin phonology, written here as
    # original project data.
    module Pinyin
      TONE = /[1-5]\z/
      INITIALS = %w[zh ch sh b p m f d t n l g k h j q x r z c s y w].freeze
      FUZZY_INITIALS = { "zh" => "z", "ch" => "c", "sh" => "s", "n" => "l" }.freeze
      FUZZY_FINALS = {
        "iang" => "ian", "uang" => "uan", "eng" => "en", "ing" => "in", "ang" => "an"
      }.freeze
      LEVELS = %i[strict toneless fuzzy].freeze

      module_function

      # Strip the trailing tone digit, if any.
      def toneless(syllable)
        syllable.to_s.sub(TONE, "")
      end

      # Split a syllable into [initial, final] (initial may be "").
      def initial_final(syllable)
        text = toneless(syllable)
        INITIALS.each do |initial|
          next unless text.start_with?(initial) && text.length > initial.length

          return [initial, text[initial.length..].to_s]
        end
        ["", text]
      end

      # Canonical fuzzy key: confusable initials and finals merged.
      def fuzzy(syllable)
        initial, final = initial_final(syllable)
        FUZZY_INITIALS.fetch(initial, initial) + FUZZY_FINALS.fetch(final, final)
      end

      # Comparison key for +syllable+ at +level+.
      #
      # @param syllable [String] pinyin syllable (e.g. "xian4", "de")
      # @param level [Symbol] :strict, :toneless or :fuzzy
      # @return [String]
      def key(syllable, level)
        case level
        when :strict then syllable.to_s
        when :toneless then toneless(syllable)
        when :fuzzy then fuzzy(syllable)
        else
          raise ArgumentError, "unknown pinyin level #{level.inspect}"
        end
      end

      # Validate a level name.
      def normalize_level(level)
        value = level.to_sym
        raise ArgumentError, "unknown pinyin level #{level.inspect}" unless LEVELS.include?(value)

        value
      end
    end
  end
end
