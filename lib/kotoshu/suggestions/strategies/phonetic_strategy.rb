# frozen_string_literal: true

module Kotoshu
  module Suggestions
    module Strategies
      # Phonetic suggestion strategy.
      #
      # Generates suggestions by finding words with similar phonetic codes
      # using algorithms like Soundex and Metaphone.
      #
      # @example Creating a phonetic strategy
      #   strategy = PhoneticStrategy.new(algorithm: :soundex)
      #   result = strategy.generate(context)
      class PhoneticStrategy < BaseStrategy
        # Supported algorithms.
        ALGORITHMS = %i[soundex metaphone].freeze

        # Create a new phonetic strategy.
        #
        # @param name [String, Symbol] Name of the strategy
        # @param config [Hash] Configuration options
        # @option config [Symbol] algorithm The algorithm to use (:soundex or :metaphone)
        # @option config [Symbol] phonetic_algorithm Fallback algorithm name
        #   from Configuration (`KOTOSHU_PHONETIC_ALGORITHM`); an explicit
        #   +algorithm:+ wins
        # @option config [Integer] max_results Maximum results to return
        def initialize(name: :phonetic, **config)
          super
        end

        # Generate suggestions based on phonetic similarity.
        #
        # @param context [Context] The suggestion context
        # @return [SuggestionSet] Suggestions with same phonetic code
        def generate(context)
          word = context.word
          algorithm = resolve_algorithm
          max_dist = 2

          # Get phonetic code for input word. A Metaphone code is ""
          # for letter-less (non-A-Z) input; matching every other ""
          # key would hand back arbitrary non-Latin words for free, so
          # an empty Metaphone key yields no candidates. (Soundex keeps
          # its historical empty-code semantics.)
          word_code = phonetic_code(word, algorithm, metaphone_language(context))
          return SuggestionSet.empty if algorithm == :metaphone && word_code.empty?

          # Find words with same phonetic code
          results = []
          each_phonetic_pair(context, algorithm) do |dict_word, dict_code|
            next if dict_word == word
            next unless dict_code == word_code

            dist = edit_distance(word, dict_word)
            next if dist > max_dist || dist.zero?

            results << [dict_word, dist]
          end

          # Sort by distance and convert to suggestions
          sorted_words = results.sort_by { |_, dist| dist }.map(&:first)
          create_suggestion_set(sorted_words)
        end

        # Check if this strategy should handle the context.
        #
        # @param context [Context] The suggestion context
        # @return [Boolean] True if the word needs correction
        def handles?(context)
          return false unless enabled?

          !dictionary_lookup(context, context.word)
        end

        private

        # Resolve the configured phonetic algorithm: an explicit
        # +algorithm:+ option wins; otherwise the Configuration-supplied
        # +phonetic_algorithm+; otherwise Soundex (the historical
        # default). Unknown names fall back to Soundex.
        #
        # @return [Symbol]
        def resolve_algorithm
          raw = get_config(:algorithm) || get_config(:phonetic_algorithm) || :soundex
          algorithm = raw.to_sym
          ALGORITHMS.include?(algorithm) ? algorithm : :soundex
        end

        # Language used to pick the Metaphone rule set; the dictionary's
        # own language code wins, then the strategy's configured
        # +language_code+, then English.
        #
        # @param context [Context] The suggestion context
        # @return [String] Base language code ("en", "de", ...)
        def metaphone_language(context)
          dictionary = context.dictionary
          code = dictionary.language_code if dictionary.respond_to?(:language_code)
          code = get_config(:language_code) if code.nil? || code.to_s.empty?
          base = code.to_s.split(/[-_]/).first
          base.nil? || base.empty? ? "en" : base
        end

        # Yield each dictionary word paired with its phonetic code, in
        # word-list order. For Soundex and Metaphone over a
        # Dictionary::Base backend the codes come from the dictionary's
        # memoized sweep index ({Dictionary::Base#sweep_index}) — one
        # code per word for the dictionary's lifetime instead of one
        # per sweep (the Metaphone table is built lazily on first use).
        # Ad-hoc Hash/Array dictionaries compute each code live.
        #
        # @param context [Context] The suggestion context
        # @param algorithm [Symbol] The phonetic algorithm
        # @yield [String, String] Each word and its phonetic code
        # @return [void]
        def each_phonetic_pair(context, algorithm)
          dictionary = context.dictionary
          if algorithm == :metaphone
            language = metaphone_language(context)
            if dictionary.is_a?(Kotoshu::Dictionary::Base)
              dictionary.sweep_index.each_with_metaphone(language) { |*pair| yield(*pair) }
            else
              dictionary_words(context).each do |dict_word|
                yield dict_word, phonetic_code(dict_word, algorithm, language)
              end
            end
          elsif dictionary.is_a?(Kotoshu::Dictionary::Base)
            dictionary.sweep_index.each_with_soundex { |*pair| yield(*pair) }
          else
            dictionary_words(context).each do |dict_word|
              yield dict_word, phonetic_code(dict_word, algorithm)
            end
          end
        end

        # Get phonetic code for a word.
        #
        # @param word [String] The word
        # @param algorithm [Symbol] The algorithm to use
        # @param language [String] Language code for Metaphone rule selection
        # @return [String] The phonetic code
        def phonetic_code(word, algorithm = :soundex, language = "en")
          case algorithm
          when :metaphone
            metaphone_code(word, language)
          else
            soundex_code(word)
          end
        end

        # Calculate Soundex code for a word.
        #
        # Soundex is a phonetic algorithm developed by Robert C. Russell
        # and Margaret King Odell in the early 1900s. The implementation
        # lives in {Algorithms::Soundex} and is shared with
        # {Suggestions::SweepIndex}, which memoizes the code per
        # dictionary word.
        #
        # @param word [String] The word
        # @return [String] The Soundex code (letter + 3 digits)
        #
        # @example
        #   soundex_code("Robert")  # => "R163"
        #   soundex_code("Rupert")  # => "R163"
        #   soundex_code("Ashcraft") # => "A261"
        def soundex_code(word)
          Algorithms::Soundex.code(word)
        end

        # Calculate Metaphone code for a word.
        #
        # Delegates to {Algorithms::Metaphone}, the original
        # Metaphone-class encoder for English and German. Unlike the
        # Soundex key the code is unbounded and keeps the pronounced
        # consonant classes ("SM0" for Smith/Smyth, "NT" for
        # night/knight, "XMT" for Schmidt/Schmitt under the German
        # rules).
        #
        # @param word [String] The word
        # @param language [String, Symbol] Language code (de selects the
        #   German rules)
        # @return [String] The Metaphone code
        #
        # @example
        #   metaphone_code("Smith")  # => "SM0"
        #   metaphone_code("Schmidt", "de") # => "XMT"
        def metaphone_code(word, language = "en")
          Algorithms::Metaphone.code(word, language: language)
        end

        # Calculate Damerau-Levenshtein edit distance.
        #
        # Delegates to Algorithms::EditDistance so phonetically equal
        # candidates are measured with the same metric as the edit
        # distance strategy — an adjacent transposition ("recieve" ->
        # "receive") costs 1, not 2.
        #
        # @param str1 [String] First string
        # @param str2 [String] Second string
        # @return [Integer] Edit distance
        def edit_distance(str1, str2)
          Algorithms::EditDistance.distance(str1, str2)
        end
      end
    end
  end
end
