# frozen_string_literal: true

module Kotoshu
  module Mcp
    # The implementation behind each MCP tool: a thin adapter over the
    # public Kotoshu API ({Kotoshu.check}, {Kotoshu.suggest},
    # {Kotoshu.grammar_correct}, {Kotoshu.detect_language}). Every
    # method returns a JSON-ready Hash and never writes to stdout (the
    # MCP channel); the gem cache is the only resource it reads.
    class Engine
      # Raised when a tool cannot answer: the dictionary or grammar
      # model is not cached, or the gem rejected the call.
      class ToolError < StandardError; end

      # Check spelling. The field names mirror `kotoshu check --format json`
      # (success, wordCount, errorCount, uniqueErrorCount, errors).
      #
      # @param text [String]
      # @param language [String] language code (default "en")
      # @param code [Boolean] code-aware mode: split identifiers
      # @return [Hash]
      def check(text:, language: "en", code: false)
        result = Kotoshu.check(text, language: language, code: code)
        {
          "language" => language.to_s,
          "success" => result.success?,
          "wordCount" => result.word_count,
          "errorCount" => result.error_count,
          "uniqueErrorCount" => result.unique_error_count,
          "errors" => result.errors.map { |err| Models::Result::WordResult.as_json(err) }
        }
      rescue Kotoshu::Error => e
        raise ToolError, e.message
      end

      # Ranked suggestions for one word from the configured strategies.
      #
      # @param word [String]
      # @param language [String]
      # @param max [Integer] maximum suggestions to return
      # @return [Hash]
      def suggest(word:, language: "en", max: 5)
        set = Kotoshu.suggest(word, language: language)
        {
          "word" => word,
          "language" => language.to_s,
          "suggestions" => set.top(max).map { |s| Suggestions::Suggestion.as_json(s) }
        }
      rescue Kotoshu::Error => e
        raise ToolError, e.message
      end

      # Neural grammar correction through the cached grammar model for
      # the language. The result is `{ "text", "corrected", "edits" }`
      # with character offsets (end_offset inclusive), matching
      # {Kotoshu.grammar_correct}.
      #
      # @param text [String]
      # @param language [String]
      # @param rounds [Integer] decode rounds
      # @param min_confidence [Float, nil] nil defers to the artifact's
      #   serving.json calibration
      # @return [Hash]
      def grammar_correct(text:, language: "en", rounds: 4, min_confidence: nil)
        result = Kotoshu.grammar_correct(text, language: language, rounds: rounds,
                                               min_confidence: min_confidence)
        stringify(result)
      rescue Grammar::Corrector::ModelUnavailable => e
        raise ToolError, "#{e.message}. Fetch a grammar model first: " \
                         "kotoshu grammar fetch #{language}"
      rescue Grammar::ModelStore::FetchError, Kotoshu::Error => e
        raise ToolError, e.message
      end

      # Language identification: lid-176 when the model is cached, the
      # heuristic otherwise.
      #
      # @param text [String]
      # @return [Hash] { "language" => code or nil, "score" => Float }
      def detect_language(text:)
        detection = Kotoshu.detect_language(text)
        { "language" => detection.code, "score" => detection.score }
      rescue Kotoshu::Error => e
        raise ToolError, e.message
      end

      # Resource `kotoshu://languages`: the registered language codes
      # and the languages with a published neural grammar model.
      #
      # @return [Hash]
      def languages
        {
          "supported" => Kotoshu.supported_languages,
          "grammarModels" => Grammar::ModelStore::REPOS.keys
        }
      end

      # Resource `kotoshu://grammar/cache`: the neural grammar model
      # directories present in the local gem cache.
      #
      # @return [Hash]
      def cached_grammar_models
        dir = File.join(Kotoshu::Paths.cache_path, "grammar")
        models =
          if Dir.exist?(dir)
            Dir.children(dir).sort.filter_map do |name|
              path = File.join(dir, name)
              next unless File.directory?(path)

              { "language" => name, "path" => path,
                "ready" => File.file?(File.join(path, "labels.json")) }
            end
          else
            []
          end
        { "cacheDir" => dir, "models" => models }
      end

      private

      # Normalize symbol keys to strings so structuredContent contains
      # only plain JSON types.
      def stringify(value)
        case value
        when Hash then value.each_with_object({}) { |(k, v), h| h[k.to_s] = stringify(v) }
        when Array then value.map { |v| stringify(v) }
        when Symbol then value.to_s
        else value
        end
      end
    end
  end
end
