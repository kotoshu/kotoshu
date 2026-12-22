# frozen_string_literal: true

module Kotoshu
  # Per-Ractor storage for the lazily-built caches kotoshu keeps on its
  # modules.
  #
  # Ruby's Ractor isolation forbids a non-main Ractor from reading a
  # mutable class or module instance variable (Ractor::IsolationError).
  # Those caches — the default Spellchecker, the per-language
  # spellcheckers, the Configuration singleton — are per-Ractor state:
  # every Ractor builds and owns its own. On CRuby every Ractor
  # (including the main one) has its own local storage through
  # Ractor.current[]; on engines without Ractor the storage is the
  # process-level hash it always was.
  module RactorLocal
    # Keys into the per-Ractor storage. Symbols, so they are shareable
    # across Ractors.
    SPELLCHECKER = :kotoshu_spellchecker
    SPELLCHECKERS = :kotoshu_spellcheckers
    CONFIGURATION = :kotoshu_configuration
    DICTIONARY_REGISTRY = :kotoshu_dictionary_registry
    DICTIONARY_BASE_REGISTRY = :kotoshu_dictionary_base_registry
    CONFUSION_SETS = :kotoshu_confusion_sets
    LANGUAGE_REGISTRY = :kotoshu_language_registry
    LANGUAGE_DETECTORS = :kotoshu_language_detectors
    LANGUAGES_LOADED = :kotoshu_languages_loaded
    LANGUAGES_REPLAYING = :kotoshu_languages_replaying
    UNICODE_MEMO = :kotoshu_unicode_memo
    LID_NATIVE_MODEL = :kotoshu_lid_native_model
    FROZEN_TIERS = :kotoshu_frozen_tiers

    class << self
      # The current Ractor's local storage.
      #
      # @return [#[], #[]=] the storage (Ractor.current on CRuby)
      def storage
        if defined?(Ractor)
          Ractor.current
        else
          @storage ||= {}
        end
      end

      # Deep-freeze a literal structure so a non-main Ractor may read it.
      # On CRuby Ractor.make_shareable performs the recursive freeze;
      # engines without Ractor have no isolation to satisfy.
      #
      # @param obj [Object] a literal constant (Hash/Array/String graph)
      # @return [Object] the same object, deep-frozen
      def shareable(obj)
        defined?(Ractor) ? Ractor.make_shareable(obj) : obj
      end
    end
  end
end
