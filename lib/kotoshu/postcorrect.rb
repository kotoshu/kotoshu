# frozen_string_literal: true

module Kotoshu
  # Post-correction for ASR transcripts and OCR text.
  #
  # Combines script-aware tokenisation, an original OCR confusion table
  # and cross-script look-alike table, dictionary-gated diacritic
  # restoration, and the dictionary edit sweep. Only tokens that are not
  # dictionary words are changed: real-word corrections are disabled
  # because no calibrated contextual layer is shipped (see
  # {Corrector::LIMITS}).
  #
  # @example Correct an OCR line
  #   dict = Kotoshu::Dictionary::PlainText.from_words(%w[modern over], language_code: "en")
  #   result = Kotoshu::Postcorrect.correct("rnodern 0ver", source: :ocr, language: "en", dictionary: dict)
  #   result.corrected # => "modern over"
  #   result.edits.map(&:kind) # => [:ocr_confusion, :ocr_confusion]
  module Postcorrect
    autoload :Confusions, "kotoshu/postcorrect/confusions"
    autoload :Corrector, "kotoshu/postcorrect/corrector"
    autoload :Diacritics, "kotoshu/postcorrect/diacritics"
    autoload :Edit, "kotoshu/postcorrect/result"
    autoload :Result, "kotoshu/postcorrect/result"
    autoload :Tokenizer, "kotoshu/postcorrect/tokenizer"

    # Supported input sources.
    SOURCES = %i[asr ocr].freeze

    # Languages with a diacritic-restoration fold.
    DIACRITIC_LANGUAGES = Diacritics::LANGUAGES

    # Correct +text+ from an ASR transcript or OCR output.
    #
    # @param text [String]
    # @param source [Symbol, String] :asr or :ocr
    # @param language [String] language code
    # @param dictionary [Object] a dictionary responding to #lookup? and
    #   #words (for example Kotoshu::Dictionary::PlainText or Hunspell)
    # @param vocabulary [Array<String>, Set<String>, String, nil] terms
    #   that are protected from correction
    # @param max_edits [Integer] maximum edit distance for the sweep
    # @param edit_sweep [Boolean] run the dictionary edit sweep
    # @param frequency_ranked [Boolean] the dictionary word order is a
    #   frequency ranking (used to break ties between OCR candidates)
    # @return [Result]
    def self.correct(text, source:, dictionary:, language: "en", vocabulary: nil,
                     max_edits: 2, edit_sweep: true, frequency_ranked: false)
      Corrector.new(
        source: source, language: language, dictionary: dictionary,
        vocabulary: vocabulary, max_edits: max_edits, edit_sweep: edit_sweep,
        frequency_ranked: frequency_ranked
      ).correct(text)
    end
  end
end
