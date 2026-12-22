# frozen_string_literal: true

module Kotoshu
  module Language
    # Central registry for language registration and retrieval.
    #
    # Uses Registry pattern for dynamic language discovery and management.
    # Languages register themselves on load, making the system extensible.
    #
    # The registry state is per-Ractor: Ruby's Ractor isolation forbids
    # a non-main Ractor from touching a class's mutable instance
    # variables. Each Ractor gets its own storage through
    # {Kotoshu::RactorLocal}; a Ractor that finds the per-language files
    # already loaded elsewhere rebuilds its own map from the classes'
    # shareable +registered_codes+.
    #
    # @example Register a language
    #   Kotoshu::Language::Registry.register("en-US", English::American)
    #
    # @example Retrieve a language
    #   lang = Kotoshu::Language::Registry.get("en-US")
    #
    # @example List supported languages
    #   codes = Kotoshu::Language::Registry.supported_codes
    class Registry
      class << self
        # Register a language class with its code.
        #
        # @param code [String] Language code (e.g., "en-US", "de-DE")
        # @param language_class [Class] Class implementing Kotoshu::Language::Base
        # @return [void]
        #
        # @example
        #   Registry.register("en-US", English::American)
        def register(code, language_class)
          languages[code] = language_class
        end

        # Register a detector for auto-detection.
        #
        # Detectors are tried in order of registration.
        #
        # @param detector [#detect] Object with detect method
        # @return [void]
        def register_detector(detector)
          detectors << detector
        end

        # Get language class by code.
        #
        # Supports fallback to base language if variant not found.
        # Also supports finding variants when asking for base language.
        # For example:
        # - "en-GB" falls back to "en" if "en-GB" not registered
        # - "en" returns "en-US" if only "en-US" is registered
        #
        # @param code [String] Language code
        # @return [Class, nil] Language class or nil if not found
        def get(code)
          return nil unless code

          ensure_languages_loaded
          langs = languages

          # Try exact match first
          return langs[code] if langs.key?(code)

          base = code.split('-').first

          # If code has a hyphen (e.g., "en-GB"), try base language
          if code.include?('-')
            return langs[base]
          end

          # If code is base language (e.g., "en"), find any variant
          langs.each do |registered_code, klass|
            return klass if registered_code.split('-').first == base
          end

          nil
        end

        # Check if a language is registered.
        #
        # @param code [String] Language code
        # @return [Boolean] True if registered
        def registered?(code)
          !get(code).nil?
        end

        # Get all supported language codes.
        #
        # @return [Array<String>] Sorted list of language codes
        def supported_codes
          ensure_languages_loaded
          languages.keys.sort
        end

        # Get all registered language classes.
        #
        # @return [Hash] Hash mapping codes to classes
        def all
          ensure_languages_loaded
          languages.dup
        end

        # Trigger load of every per-language implementation in
        # Kotoshu::Languages. Each language file calls Registry.register
        # at file-load time, so loading all constants fully populates the
        # registry. File-level +register+ calls only fire in the Ractor
        # that loaded the file, so the registry is then replayed from
        # each class's +registered_codes+ list — the same walk
        # {restore_autoload!} uses. Safe to call multiple times.
        #
        # @return [void]
        def ensure_languages_loaded
          return if loaded?

          # Reference Kotoshu::Languages to trigger autoload of the
          # namespace file, which sets up per-language autoloads.
          Kotoshu::Languages.constants.each { |c| Kotoshu::Languages.const_get(c) }
          replay_registrations
          mark_loaded
        end

        # Detect language from text.
        #
        # Tries registered detectors in order.
        #
        # @param text [String] Text to analyze
        # @return [String, nil] Detected language code or nil
        def detect(text)
          return nil if text.nil? || text.empty?

          detectors.each do |detector|
            result = detector.detect(text)
            return result if result
          end

          nil
        end

        # Clear all registrations (mainly for testing).
        #
        # Marks the registry as loaded so ensure_languages_loaded does
        # not re-populate from autoloaded language files. Tests rely on
        # clear producing an actually-empty registry. Pair with
        # {restore_autoload!} in an +after(:all)+ hook so the registry
        # is repopulated for specs that depend on it.
        #
        # @return [void]
        def clear
          languages.clear
          detectors.clear
          mark_loaded
        end

        # Re-enable lazy autoload of per-language implementations after
        # a {clear}, then replay the registration of every loaded
        # per-language class. File-level +register+ calls only fire
        # once (Ruby autoload runs each file exactly once), so the
        # replay walks the already-loaded constants and re-issues
        # {register} from each class's +registered_codes+ list.
        #
        # Intended for test-suite cleanup so one spec's {clear} does
        # not leak an empty registry into unrelated specs.
        #
        # @return [void]
        def restore_autoload!
          mark_unloaded
          return if replaying?

          mark_replaying(true)
          begin
            replay_registrations
          ensure
            mark_replaying(false)
          end
        end

        # Get language info by code.
        #
        # @param code [String] Language code
        # @return [Hash, nil] Language info or nil
        def info(code)
          klass = get(code)
          return nil unless klass

          # Every registered language class inherits from Language::Base,
          # which provides the .instance singleton accessor. The type
          # bound is the contract; the respond_to? check it replaced
          # would have silently returned a fresh instance for any
          # stray non-Base class that happened to be registered.
          instance = if klass.is_a?(Class) && klass <= Kotoshu::Language::Base
                       klass.instance
                     else
                       klass.new
                     end

          {
            code: code,
            name: instance.name,
            variant: instance.variant,
            region: instance.region,
            encoding: instance.encoding,
            rtl?: instance.rtl?,
            script_type: instance.script_type
          }
        end

        private

        # The current Ractor's storage hash.
        #
        # @return [#[], #[]=] per-Ractor storage
        def storage
          Kotoshu::RactorLocal.storage
        end

        # @return [Hash{String => Class}] code → language class
        def languages
          storage[Kotoshu::RactorLocal::LANGUAGE_REGISTRY] ||= {}
        end

        # @return [Array] registered detectors
        def detectors
          storage[Kotoshu::RactorLocal::LANGUAGE_DETECTORS] ||= []
        end

        # @return [Boolean] whether the per-language files have been loaded
        def loaded?
          storage[Kotoshu::RactorLocal::LANGUAGES_LOADED] ? true : false
        end

        # @return [void]
        def mark_loaded
          storage[Kotoshu::RactorLocal::LANGUAGES_LOADED] = true
        end

        # @return [void]
        def mark_unloaded
          storage[Kotoshu::RactorLocal::LANGUAGES_LOADED] = false
        end

        # @return [Boolean]
        def replaying?
          storage[Kotoshu::RactorLocal::LANGUAGES_REPLAYING] ? true : false
        end

        # @param value [Boolean]
        # @return [void]
        def mark_replaying(value)
          storage[Kotoshu::RactorLocal::LANGUAGES_REPLAYING] = value
        end

        # Re-issue every loaded language class's registration from its
        # shareable +registered_codes+ list.
        #
        # @return [void]
        def replay_registrations
          Kotoshu::Languages.constants.each do |c|
            klass = Kotoshu::Languages.const_get(c)
            next unless klass.is_a?(Class) && (klass < Kotoshu::Language::Base)

            klass.registered_codes.each { |code| register(code, klass) }
          end
        end
      end
    end
  end
end
