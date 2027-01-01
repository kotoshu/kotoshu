# frozen_string_literal: true

module Kotoshu
  # Configuration for Kotoshu spell checker.
  #
  # This class manages configuration options for spell checking,
  # including dictionary settings, suggestion limits, and language options.
  #
  # Configuration priority: CLI > ENV > Programmatic > Defaults
  #
  # @example Creating a configuration
  #   config = Configuration.new
  #   config.dictionary_path = "/usr/share/dict/words"
  #   config.dictionary_type = :unix_words
  #   config.max_suggestions = 15
  #
  # @example Using a block
  #   Configuration.new do |c|
  #     c.dictionary_path = "words.txt"
  #     c.language = "en-US"
  #   end
  #
  # @example Using environment variables
  #   ENV['KOTOSHU_LANGUAGE'] = 'de'
  #   config = Configuration.new
  #   config.language  # => 'de'
  class Configuration
    autoload :Builder, "kotoshu/configuration/builder"
    autoload :Resolver, "kotoshu/configuration/resolver"

    # Configuration schema with ENV variable mappings.
    #
    # Each key maps to a hash with:
    # - :env - Environment variable name
    # - :default - Default value (can be a proc for dynamic defaults)
    # - :description - Human-readable description
    # - :type - Expected type (for validation/conversion)
    SCHEMA = {
      dictionary_path: {
        env: "KOTOSHU_DICTIONARIES_PATH",
        default: nil,
        description: "Path to dictionary file",
        type: String
      },
      cache_path: {
        env: "KOTOSHU_CACHE_PATH",
        default: nil, # dynamic default: Configuration.default_cache_path
        description: "Path to cache directory (~/.cache/kotoshu)",
        type: String
      },
      config_path: {
        env: "KOTOSHU_CONFIG_PATH",
        default: nil, # dynamic default: Configuration.default_config_path
        description: "Path to user config directory (~/.config/kotoshu)",
        type: String
      },
      data_path: {
        env: "KOTOSHU_DATA_PATH",
        default: nil, # dynamic default: Configuration.default_data_path
        description: "Path to data directory (~/.local/share/kotoshu)",
        type: String
      },
      dictionaries_url: {
        env: "KOTOSHU_DICTIONARIES_URL",
        default: "https://raw.githubusercontent.com/kotoshu/dictionaries/v1",
        description: "Deprecated: use repos_base_url + dictionaries_pin via SourceRegistry",
        type: String
      },
      models_url: {
        env: "KOTOSHU_MODELS_URL",
        default: "https://github.com/kotoshu/models-fasttext-onnx/raw/main",
        description: "Deprecated: use repos_base_url + models_pin via SourceRegistry",
        type: String
      },
      repos_base_url: {
        env: "KOTOSHU_REPOS_BASE_URL",
        default: "https://raw.githubusercontent.com/kotoshu",
        description: "GitHub raw root for all kotoshu content repos",
        type: String
      },
      dictionaries_pin: {
        env: "KOTOSHU_DICTIONARIES_PIN",
        default: "v1",
        description: "Branch/tag/commit pinned for kotoshu/dictionaries",
        type: String
      },
      frequency_pin: {
        env: "KOTOSHU_FREQUENCY_PIN",
        default: "main",
        description: "Branch/tag/commit pinned for kotoshu/frequency-list-kelly",
        type: String
      },
      models_pin: {
        env: "KOTOSHU_MODELS_PIN",
        default: "main",
        description: "Branch/tag/commit pinned for kotoshu/models-fasttext-onnx",
        type: String
      },
      model_tier: {
        env: "KOTOSHU_MODEL_TIER",
        default: "fluency",
        description: "Model tier used when none is given (fluency, full, or mini)",
        type: String
      },
      auto_download: {
        env: "KOTOSHU_AUTO_DOWNLOAD",
        default: true,
        description: "Automatically download missing dictionaries",
        type: :boolean
      },
      cache_ttl: {
        env: "KOTOSHU_CACHE_TTL",
        default: 86_400, # 24 hours in seconds
        description: "Cache TTL in seconds",
        type: Integer
      },
      max_cache_size: {
        env: "KOTOSHU_MAX_CACHE_SIZE",
        default: 1_073_741_824, # 1GB
        description: "Maximum cache size in bytes",
        type: Integer
      },
      audit_max_bytes: {
        env: "KOTOSHU_AUDIT_MAX_BYTES",
        default: 10_485_760, # 10 MB
        description: "Audit log size threshold (bytes) that triggers rotation",
        type: Integer
      },
      audit_rotations: {
        env: "KOTOSHU_AUDIT_ROTATIONS",
        default: 5,
        description: "Number of historical audit log rotations to keep",
        type: Integer
      },
      dictionary_type: {
        env: "KOTOSHU_DICTIONARY_TYPE",
        default: :unix_words,
        description: "Dictionary type (:unix_words, :plain_text, :hunspell, :cspell, :custom)",
        type: Symbol
      },
      language: {
        env: "KOTOSHU_LANGUAGE",
        default: "en-US",
        description: "Language code (e.g., en-US, de-DE, ja-JP)",
        type: String
      },
      locale: {
        env: "KOTOSHU_LOCALE",
        default: nil,
        description: "Locale (e.g., en, en_US, de_DE)",
        type: String
      },
      max_suggestions: {
        env: "KOTOSHU_MAX_SUGGESTIONS",
        default: 10,
        description: "Maximum number of suggestions",
        type: Integer
      },
      case_sensitive: {
        env: "KOTOSHU_CASE_SENSITIVE",
        default: false,
        description: "Enable case-sensitive lookups",
        type: :boolean
      },
      verbose: {
        env: "KOTOSHU_VERBOSE",
        default: false,
        description: "Enable verbose output",
        type: :boolean
      },
      encoding: {
        env: "KOTOSHU_ENCODING",
        default: "UTF-8",
        description: "Character encoding",
        type: String
      },
      dictionaries_path: {
        env: "KOTOSHU_DICTIONARIES_PATH",
        default: nil,
        description: "Path to dictionaries directory (for grammar rules)",
        type: String
      },
      offline: {
        env: "KOTOSHU_OFFLINE",
        default: false,
        description: "Use only cached resources; never download",
        type: :boolean
      },
      resource_pin: {
        env: "KOTOSHU_RESOURCE_PIN",
        default: "main",
        description: "Branch/tag/commit pinned for resource downloads",
        type: String
      },
      default_language: {
        env: "KOTOSHU_DEFAULT_LANGUAGE",
        default: "en",
        description: "Fallback language when detection is inconclusive",
        type: String
      },
      semantic_cascade_threshold: {
        env: "KOTOSHU_SEMANTIC_CASCADE_THRESHOLD",
        default: 1.0,
        description: "Skip semantic reranking when composite confidence is already at or above this (1.0 = always rerank)",
        type: Float
      },
      backend: {
        env: "KOTOSHU_BACKEND",
        default: "auto",
        description: "Engine backend for correct?/suggest (auto: native when the extension is available, ruby otherwise; or force either)",
        type: String
      },
      typo_retrieval: {
        env: "KOTOSHU_TYPO_RETRIEVAL",
        default: false,
        description: "Force hybrid typo retrieval (plan 131) on for every language; the native bi-encoder slate merges ahead of frequency ranking",
        type: :boolean
      },
      typo_retrieval_languages: {
        env: "KOTOSHU_TYPO_RETRIEVAL_LANGUAGES",
        default: %w[en].freeze,
        description: "Languages where the typo-retrieval layer is on by default when its artifacts are cached (measured gain, issue #532); empty disables the default",
        type: Array
      },
      personal_dictionary: {
        env: "KOTOSHU_PERSONAL_DICTIONARY",
        default: true,
        description: "Words in the personal dictionary (personal.dic) pass the check path",
        type: :boolean
      },
      phonetic_algorithm: {
        env: "KOTOSHU_PHONETIC_ALGORITHM",
        default: "soundex",
        description: "Phonetic key for the phonetic suggestion strategy: soundex (default) or metaphone (English/German)",
        type: String
      },
      personalization: {
        env: "KOTOSHU_PERSONALIZATION",
        default: false,
        description: "Opt-in local learner over the user's own decisions (accepted suggestions, personal dictionary words); stored under ~/.config/kotoshu, never sent anywhere",
        type: :boolean
      }
    }.freeze

    # Configuration.new reads SCHEMA from non-main Ractors, so the
    # entries must be shareable: freeze each schema hash too (their
    # values are frozen strings, symbols, numbers and classes).
    SCHEMA.each_value(&:freeze)

    # Default configuration values (legacy, for backward compatibility).
    DEFAULTS = {
      dictionary_path: nil,
      dictionary_type: :unix_words,
      language: "en-US",
      locale: nil,
      max_suggestions: 10,
      case_sensitive: false,
      verbose: false,
      suggestion_algorithms: nil, # Use defaults
      custom_words: [].freeze,
      encoding: "UTF-8",
      dictionaries_path: nil, # Path to dictionaries directory (for grammar rules)
      offline: false,
      default_language: "en",
      resource_pin: "main",
      semantic_cascade_threshold: 1.0,
      # "auto" (plan 133): the Rust engine whenever the native
      # extension loaded and the dictionary is a file-backed Hunspell,
      # pure Ruby otherwise — identical outputs either way (the
      # conformance contract), so the default is the faster engine
      # with the pure fallback, never a failure.
      backend: "auto",
      typo_retrieval: false,
      typo_retrieval_languages: %w[en].freeze,
      personal_dictionary: true,
      phonetic_algorithm: "soundex",
      personalization: false
    }.freeze

    # @return [String, nil] Path to the dictionary file
    attr_accessor :dictionary_path

    # @return [Symbol] Dictionary type (:unix_words, :plain_text, :hunspell, :cspell, :custom)
    attr_accessor :dictionary_type

    # @return [String] Language code (e.g., "en-US", "en-GB")
    attr_accessor :language

    # @return [String, nil] Locale (e.g., "en", "en_US")
    attr_accessor :locale

    # @return [Integer] Maximum number of suggestions to return
    attr_accessor :max_suggestions

    # @return [Boolean] Whether lookups are case-sensitive
    attr_accessor :case_sensitive

    # @return [Boolean] Whether to enable verbose output
    attr_accessor :verbose

    # @return [Array<Class>, nil] Suggestion algorithms to use
    attr_accessor :suggestion_algorithms

    # @return [Array<String>] Custom words to add to dictionary
    attr_accessor :custom_words

    # @return [String] Character encoding
    attr_accessor :encoding

    # @return [Dictionary::Base, nil] The loaded dictionary (lazy loaded)
    attr_accessor :dictionary

    # @return [String, nil] Path to dictionaries directory (for grammar rules)
    attr_accessor :dictionaries_path

    # @return [Boolean] Whether to use only cached resources (no downloads)
    attr_accessor :offline

    # @return [String] Fallback language when detection is inconclusive
    attr_accessor :default_language

    # @return [String] Branch/tag/commit pinned for resource downloads
    attr_accessor :resource_pin

    # @return [Float] Confidence at or above which the semantic rerank
    #   is skipped (1.0 = always rerank; see Suggestions::SemanticCascade)
    attr_accessor :semantic_cascade_threshold

    # @return [String] Engine backend for correct?/suggest — "ruby"
    #   (pure Ruby, default), "native" (Rust extension; raises
    #   Native::Unavailable when it cannot serve), or "auto" (native when
    #   the extension is loaded and the dictionary is a file-backed
    #   Hunspell, else pure Ruby). Env: KOTOSHU_BACKEND. See
    #   NativeBackend for the boundary — the semantic path stays Ruby.
    attr_accessor :backend

    # @return [Boolean] Force hybrid typo retrieval (plan 131) on for
    #   every language: the native bi-encoder's rescored slate merges
    #   ahead of frequency ranking when the native backend serves the
    #   language. Env: KOTOSHU_TYPO_RETRIEVAL. An explicit false in the
    #   environment is the master off switch; when unset the per-language
    #   default in {#typo_retrieval_languages} applies.
    attr_accessor :typo_retrieval

    # @return [Array<String>] Languages where typo retrieval is on by
    #   default when its artifacts are cached (measured gain, issue
    #   #532: English). Other languages stay opt-in through
    #   {#typo_retrieval}. Set to [] (or
    #   KOTOSHU_TYPO_RETRIEVAL_LANGUAGES=) to disable the default. Env:
    #   KOTOSHU_TYPO_RETRIEVAL_LANGUAGES (comma-separated).
    attr_accessor :typo_retrieval_languages

    # @return [Boolean] Whether Spellchecker#check accepts words from
    #   the user personal dictionary (~/.config/kotoshu/personal.dic,
    #   KOTOSHU_PERSONAL_DIC override) instead of flagging them as
    #   errors — the README story and the LSP diagnostics behavior
    #   (plan 105). Opt out with KOTOSHU_PERSONAL_DICTIONARY=false or
    #   `kotoshu check --no-personal`; the suggest path is unaffected,
    #   so personal words stay spellcheckable.
    attr_accessor :personal_dictionary

    # @return [String] Phonetic key used by the phonetic suggestion
    #   strategy: "soundex" (default) or "metaphone". Env:
    #   KOTOSHU_PHONETIC_ALGORITHM. The Metaphone encoder
    #   ({Algorithms::Metaphone}) selects English or German rules from
    #   the language code.
    attr_accessor :phonetic_algorithm

    # @return [Boolean] Opt-in local learner over the user's own
    #   decisions (accepted suggestions and personal dictionary words).
    #   Stored locally under ~/.config/kotoshu (see
    #   {Personalization}); nothing is sent anywhere. Off by default;
    #   when false the suggest path is a byte-identical passthrough and
    #   no decisions are recorded. Env: KOTOSHU_PERSONALIZATION.
    attr_accessor :personalization

    # @return [String, nil] Path to cache directory
    attr_accessor :cache_path

    # @return [String, nil] Path to user config directory
    attr_accessor :config_path

    # @return [String, nil] Path to data directory (audit log, etc.)
    attr_accessor :data_path

    # @return [String] Base URL for downloading dictionaries (deprecated)
    attr_accessor :dictionaries_url

    # @return [String] Base URL for FastText ONNX models (deprecated)
    attr_accessor :models_url

    # @return [String] GitHub raw root for all kotoshu content repos
    attr_accessor :repos_base_url

    # @return [String] Pin for kotoshu/dictionaries
    attr_accessor :dictionaries_pin

    # @return [String] Pin for kotoshu/frequency-list-kelly
    attr_accessor :frequency_pin

    # @return [String] Branch/tag/commit pinned for model downloads
    attr_accessor :models_pin

    # @return [String] Model tier used when a setup/resolve call omits
    #   `tier:` — "fluency" (the medium tier, ~15 MB; owner decision
    #   2026-09-04), "full" (maximum accuracy, ~120 MB), or "mini"
    #   (light/edge, ~3 MB). Validated against
    #   Cache::ModelCache::TIERS at use time; ResourceManager#resolve
    #   bridges legacy single-tier caches to this default (see its
    #   tier-less fallback contract).
    attr_accessor :model_tier

    # @return [#start,#update,#maybe_report_periodic,#finish,nil]
    #   Optional progress reporter for downloads. Typically set by the
    #   CLI (Cli::ProgressReporter) for human-facing setup runs; nil
    #   (silent) for programmatic API usage.
    attr_accessor :download_reporter

    # @return [Boolean] Whether to automatically download missing dictionaries
    attr_accessor :auto_download

    # @return [Integer] Cache TTL in seconds
    attr_accessor :cache_ttl

    # @return [Integer] Maximum cache size in bytes
    attr_accessor :max_cache_size

    # @return [Integer] Audit log size threshold (bytes) for rotation
    attr_accessor :audit_max_bytes

    # @return [Integer] Number of historical audit log rotations to keep
    attr_accessor :audit_rotations

    # @return [Resolver] The configuration resolver
    attr_reader :resolver

    # Create a new configuration.
    #
    # @param args [Array] Variable arguments (positional hash or nothing)
    # @param kwargs [Hash] Keyword arguments for configuration
    # @param block [Proc] Optional block for configuration
    #
    # @example With hash
    #   config = Configuration.new(
    #     dictionary_path: "/usr/share/dict/words",
    #     language: "en-US"
    #   )
    #
    # @example With block
    #   Configuration.new do |c|
    #     c.dictionary_path = "words.txt"
    #     c.max_suggestions = 15
    #   end
    #
    # @example With CLI options (higher priority)
    #   config = Configuration.new(
    #     language: "en-US",
    #     cli_options: { language: "ja" }  # ja will be used
    #   )
    def initialize(*args, **kwargs, &block)
      # Handle both positional hash and keyword arguments
      settings = args.first.is_a?(Hash) ? args.first : {}
      settings = settings.merge(kwargs)

      # Extract cli_options if provided
      cli_options = settings.delete(:cli_options) || {}

      # Build the resolver with settings as programmatic defaults
      @resolver = Resolver.new(
        env: settings[:env] || {},
        programmatic: settings,
        cli: cli_options,
        defaults: DEFAULTS
      )

      apply_defaults
      apply_resolver_values
      apply_explicit_settings(settings)

      yield self if block
    end

    # Get a configuration value using the resolver.
    #
    # This respects the priority: CLI > ENV > Programmatic > Defaults
    #
    # @param key [Symbol] The configuration key
    # @return [Object] The resolved value
    #
    # @example
    #   config.get(:language)  # => resolved language value
    def get(key)
      @resolver.get(key)
    end

    # Check if a configuration key has a value set.
    #
    # @param key [Symbol] The configuration key
    # @return [Boolean] True if the key is set somewhere
    def key?(key)
      @resolver.key?(key)
    end

    # Load or get the dictionary.
    #
    # @return [Dictionary::Base] The loaded dictionary
    def dictionary
      @dictionary ||= load_dictionary
    end

    # Load the dictionary based on configuration.
    #
    # @return [Dictionary::Base] The loaded dictionary
    # @raise [DictionaryNotFoundError] If dictionary file not found
    # @raise [ConfigurationError] If dictionary type is invalid
    def load_dictionary
      dict = case @dictionary_type
             when :unix_words
               load_unix_words_dictionary
             when :plain_text
               load_plain_text_dictionary
             when :custom
               load_custom_dictionary
             when :hunspell
               load_hunspell_dictionary
             when :cspell
               load_cspell_dictionary
             else
               raise ConfigurationError, "Unknown dictionary type: #{@dictionary_type}"
             end

      # Add custom words
      @custom_words.each do |word|
        dict.add_word(word)
      end

      dict
    end

    # Reset the dictionary (force reload on next access).
    #
    # @return [self] Self for chaining
    def reset_dictionary
      @dictionary = nil
      self
    end

    # Convert to hash.
    #
    # @return [Hash] Hash representation
    def to_h
      {
        dictionary_path: @dictionary_path,
        dictionary_type: @dictionary_type,
        language: @language,
        locale: @locale,
        max_suggestions: @max_suggestions,
        case_sensitive: @case_sensitive,
        verbose: @verbose,
        suggestion_algorithms: @suggestion_algorithms&.map(&:name),
        custom_words: @custom_words,
        encoding: @encoding,
        dictionaries_path: @dictionaries_path,
        cache_path: @cache_path,
        config_path: @config_path,
        data_path: @data_path,
        dictionaries_url: @dictionaries_url,
        repos_base_url: @repos_base_url,
        dictionaries_pin: @dictionaries_pin,
        frequency_pin: @frequency_pin,
        models_pin: @models_pin,
        model_tier: @model_tier,
        auto_download: @auto_download,
        cache_ttl: @cache_ttl,
        max_cache_size: @max_cache_size,
        semantic_cascade_threshold: @semantic_cascade_threshold,
        backend: @backend,
        typo_retrieval: @typo_retrieval,
        typo_retrieval_languages: @typo_retrieval_languages,
        personal_dictionary: @personal_dictionary,
        phonetic_algorithm: @phonetic_algorithm,
        personalization: @personalization
      }
    end

    # Build a SourceRegistry honoring this configuration's base URL and
    # per-repo pins. Single source of truth for all resource URLs.
    #
    # @return [Kotoshu::SourceRegistry]
    def source_registry
      Kotoshu::SourceRegistry.new(
        base_url: @repos_base_url,
        pins: {
          "dictionaries" => @dictionaries_pin,
          "frequency-list-kelly" => @frequency_pin,
          "models-fasttext-onnx" => @models_pin
        }
      )
    end

    # Clone the configuration.
    #
    # @return [Configuration] A new configuration with the same settings
    def clone
      self.class.new(to_h)
    end

    # Get the default configuration.
    #
    # @return [Configuration] Default configuration instance
    #
    # @example
    #   config = Configuration.default
    def self.default
      # No explicit settings: passing DEFAULTS here would re-apply them
      # via apply_explicit_settings AFTER the resolver ran, clobbering
      # every ENV-derived value (KOTOSHU_OFFLINE etc.). apply_defaults
      # and the resolver's defaults layer already cover the defaults.
      new
    end

    # Global configuration instance.
    #
    # The process-default configuration instance.
    #
    # New code should prefer passing a +Configuration+ instance
    # explicitly to `Spellchecker.new` (and friends) rather than
    # reading this singleton — that path is testable without
    # process-wide state and scopes the configuration per-call. This
    # accessor is kept for backward compat with the facade methods
    # in {Kotoshu} (Kotoshu.correct?, Kotoshu.spellchecker, etc.)
    # that don't take a Configuration argument.
    #
    # @return [Configuration] The global configuration
    #
    # @example
    #   Configuration.instance.dictionary_path = "/usr/share/dict/words"
    def self.instance
      storage = Kotoshu::RactorLocal.storage
      storage[Kotoshu::RactorLocal::CONFIGURATION] ||= default
    end

    # Replace the process-default configuration instance. Type-checked
    # so a typo doesn't silently nil-out the singleton. Clears the
    # cached Spellchecker built off the previous instance so the next
    # Kotoshu.spellchecker rebuilds with the new config.
    #
    # @param config [Configuration]
    # @return [Configuration]
    def self.instance=(config)
      raise ArgumentError, "instance must be a Configuration" unless config.is_a?(Configuration)

      Kotoshu::RactorLocal.storage[Kotoshu::RactorLocal::CONFIGURATION] = config
    end

    # Reset the global configuration.
    #
    # @return [Configuration] The reset configuration
    def self.reset
      Kotoshu::RactorLocal.storage[Kotoshu::RactorLocal::CONFIGURATION] = default
    end

    private

    # Apply default values.
    def apply_defaults
      @dictionary_path = DEFAULTS[:dictionary_path]
      @dictionary_type = DEFAULTS[:dictionary_type]
      @language = DEFAULTS[:language]
      @locale = DEFAULTS[:locale]
      @max_suggestions = DEFAULTS[:max_suggestions]
      @case_sensitive = DEFAULTS[:case_sensitive]
      @verbose = DEFAULTS[:verbose]
      @suggestion_algorithms = DEFAULTS[:suggestion_algorithms]
      @custom_words = DEFAULTS[:custom_words].dup
      @encoding = DEFAULTS[:encoding]
      @dictionaries_path = DEFAULTS[:dictionaries_path]
      @dictionary = nil

      # New cache-related defaults
      @cache_path = self.class.default_cache_path
      @config_path = self.class.default_config_path
      @data_path = self.class.default_data_path
      @dictionaries_url = SCHEMA[:dictionaries_url][:default]
      @models_url = SCHEMA[:models_url][:default]
      default = SCHEMA[:repos_base_url][:default]
      @repos_base_url = default.is_a?(Proc) ? default.call : default
      @dictionaries_pin = SCHEMA[:dictionaries_pin][:default]
      @frequency_pin = SCHEMA[:frequency_pin][:default]
      @models_pin = SCHEMA[:models_pin][:default]
      @model_tier = SCHEMA[:model_tier][:default]
      @download_reporter = nil
      @auto_download = SCHEMA[:auto_download][:default]
      @cache_ttl = SCHEMA[:cache_ttl][:default]
      @max_cache_size = SCHEMA[:max_cache_size][:default]
      @audit_max_bytes = SCHEMA[:audit_max_bytes][:default]
      @audit_rotations = SCHEMA[:audit_rotations][:default]
      @resource_pin = DEFAULTS[:resource_pin]
      @semantic_cascade_threshold = DEFAULTS[:semantic_cascade_threshold]
      @backend = DEFAULTS[:backend]
      @typo_retrieval = DEFAULTS[:typo_retrieval]
      @typo_retrieval_languages = DEFAULTS[:typo_retrieval_languages].dup
      @personal_dictionary = DEFAULTS[:personal_dictionary]
      @phonetic_algorithm = DEFAULTS[:phonetic_algorithm]
      @personalization = DEFAULTS[:personalization]
    end

    # Apply resolved values from the resolver (ENV, defaults).
    def apply_resolver_values
      # Apply values from ENV and defaults via resolver
      SCHEMA.each_key do |key|
        env_value = @resolver.get(key)
        next if env_value.nil?

        # Convert boolean strings if needed
        value = convert_schema_value(key, env_value)
        setter = "#{key}="
        public_send(setter, value) if self.class.method_defined?(setter)
      end
    end

    # Apply explicit settings from the settings hash.
    #
    # Explicit settings have priority over ENV and defaults.
    def apply_explicit_settings(settings)
      settings.each do |key, value|
        next if %i[env cli_options].include?(key)

        setter = "#{key}="
        public_send(setter, value) if self.class.method_defined?(setter)
      end
    end

    # Convert a value based on schema type.
    #
    # ENV values arrive as Strings; the schema type declares the target.
    # Class comparisons use ==, not `case`/`===`: `case Integer; when
    # Integer` never matches because Class#=== tests instance-of while
    # the schema stores the class itself.
    #
    # @param key [Symbol] The configuration key
    # @param value [Object] The value to convert
    # @return [Object] The converted value
    def convert_schema_value(key, value)
      schema = SCHEMA[key]
      return value if schema.nil? || value.nil?

      type = schema[:type]
      if type == :boolean
        parse_boolean(value)
      elsif type == Integer
        value.is_a?(Integer) ? value : value.to_i
      elsif type == Float
        value.is_a?(Float) ? value : value.to_f
      elsif type == Symbol
        value.is_a?(Symbol) ? value : value.to_sym
      elsif type == Array
        items = value.is_a?(String) ? value.split(",") : Array(value)
        items.map { |item| item.to_s.strip.downcase }.reject(&:empty?)
      else
        value
      end
    end

    # Parse a boolean value from string.
    #
    # @param value [Object] The value to parse
    # @return [Boolean] The parsed boolean
    def parse_boolean(value)
      return true if value == true || value.to_s =~ /^(true|t|yes|y|1)$/i
      return false if value == false || value.to_s =~ /^(false|f|no|n|0)$/i

      # Default to false for unrecognized values
      false
    end

    # Get default cache path.
    #
    # @return [String] The default cache path (see Paths.cache_path)
    def self.default_cache_path
      Paths.cache_path
    end

    # Get default user config directory.
    #
    # @return [String] The default config path (see Paths.config_path)
    def self.default_config_path
      Paths.config_path
    end

    # Get default data directory.
    #
    # @return [String] The default data path (see Paths.data_path)
    def self.default_data_path
      Paths.data_path
    end

    # Load UnixWords dictionary.
    def load_unix_words_dictionary
      # First try configured path or system dictionary
      path = @dictionary_path || Dictionary::UnixWords.detect_system_dictionary

      if path
        raise DictionaryNotFoundError, path unless File.exist?(path)

        return Dictionary::UnixWords.new(
          path,
          language_code: @language,
          locale: @locale,
          case_sensitive: @case_sensitive
        )
      end

      # Try to detect system dictionary
      dict = Dictionary::UnixWords.detect(
        language_code: @language,
        locale: @locale,
        case_sensitive: @case_sensitive
      )

      return dict if dict

      # Fall back to local dictionaries directory
      local_paths = [
        File.expand_path("dictionaries/unix_words/words", __dir__),
        File.expand_path("../../dictionaries/unix_words/web2", __dir__),
        File.expand_path("../../dictionaries/unix_words/web2a", __dir__)
      ]

      local_paths.each do |local_path|
        if File.exist?(local_path)
          return Dictionary::UnixWords.new(
            local_path,
            language_code: @language,
            locale: @locale,
            case_sensitive: @case_sensitive
          )
        end
      end

      raise DictionaryNotFoundError,
            "no unix_words dictionary found; run `kotoshu setup #{@language}`"
    end

    # Load PlainText dictionary.
    def load_plain_text_dictionary
      path = @dictionary_path

      raise ConfigurationError, "dictionary_path is required for plain_text type" unless path
      raise DictionaryNotFoundError, path unless File.exist?(path)

      Dictionary::PlainText.new(
        path,
        language_code: @language,
        locale: @locale,
        case_sensitive: @case_sensitive
      )
    end

    # Load Custom dictionary.
    def load_custom_dictionary
      Dictionary::Custom.new(
        words: @custom_words,
        language_code: @language,
        locale: @locale,
        case_sensitive: @case_sensitive
      )
    end

    # Load Hunspell dictionary.
    def load_hunspell_dictionary
      dic_path = @dictionary_path

      raise ConfigurationError, "dictionary_path is required for hunspell type" unless dic_path

      # Replace .dic extension with .aff for affix file
      aff_path = dic_path.sub(/\.dic$/i, ".aff")

      raise DictionaryNotFoundError, dic_path unless File.exist?(dic_path)
      raise DictionaryNotFoundError, aff_path unless File.exist?(aff_path)

      Dictionary::Hunspell.new(
        dic_path: dic_path,
        aff_path: aff_path,
        language_code: @language,
        locale: @locale
      )
    end

    # Load CSpell dictionary.
    def load_cspell_dictionary
      path = @dictionary_path

      raise ConfigurationError, "dictionary_path is required for cspell type" unless path
      raise DictionaryNotFoundError, path unless File.exist?(path)

      Dictionary::CSpell.new(
        path,
        language_code: @language,
        locale: @locale,
        case_sensitive: @case_sensitive
      )
    end
  end
end
