# frozen_string_literal: true

require "json"

module Kotoshu
  module Mcp
    # Tool and resource definitions for the MCP server: JSON schemas,
    # argument validation and the dispatch to {Engine}. Kept separate
    # from {Server} so the protocol layer stays small and the tool
    # contract can be read in one file.
    module Tools
      # Raised for an unknown tool name (JSON-RPC Invalid params).
      class UnknownTool < StandardError; end

      # Raised for an unknown resource URI.
      class UnknownResource < StandardError; end

      # Raised when arguments do not match a tool's schema; turned into
      # an MCP tool result with isError: true.
      class InvalidArguments < StandardError; end

      # Tool annotations shared by every tool: all four read local state
      # only and never touch the network or the filesystem outside the
      # gem cache.
      READ_ONLY = {
        "readOnlyHint" => true,
        "destructiveHint" => false,
        "idempotentHint" => true,
        "openWorldHint" => false
      }.freeze

      CHECK_TEXT = {
        "name" => "check_text",
        "title" => "Check spelling in text",
        "description" => "Check a text for misspelled words with the local Kotoshu dictionary and " \
                         "return each misspelling with its character position and ranked suggestions. " \
                         "Runs offline from the gem cache: run `kotoshu setup <language>` once first so " \
                         "the dictionary is present. For source code, set code to true to split " \
                         "camelCase, snake_case and acronym identifiers into word parts.",
        "inputSchema" => {
          "type" => "object",
          "properties" => {
            "text" => { "type" => "string", "description" => "The text to check." },
            "language" => { "type" => "string", "description" => "Language code such as en, de, fr (default: en).",
                            "default" => "en" },
            "code" => { "type" => "boolean",
                        "description" => "Code-aware mode: check identifier word parts at their own offsets " \
                                         "(default: false).",
                        "default" => false }
          },
          "required" => ["text"],
          "additionalProperties" => false
        },
        "annotations" => READ_ONLY
      }.freeze

      SUGGEST_WORD = {
        "name" => "suggest_word",
        "title" => "Suggest corrections for a word",
        "description" => "Return ranked spelling suggestions for one misspelled word using the local " \
                         "dictionary and the configured suggestion strategies. The dictionary must be " \
                         "cached (`kotoshu setup <language>`).",
        "inputSchema" => {
          "type" => "object",
          "properties" => {
            "word" => { "type" => "string", "description" => "The misspelled word." },
            "language" => { "type" => "string", "description" => "Language code (default: en).", "default" => "en" },
            "max" => { "type" => "integer", "minimum" => 1, "maximum" => 20,
                       "description" => "Maximum suggestions to return (default: 5).", "default" => 5 }
          },
          "required" => ["word"],
          "additionalProperties" => false
        },
        "annotations" => READ_ONLY
      }.freeze

      GRAMMAR_CORRECT = {
        "name" => "grammar_correct",
        "title" => "Correct grammar with the neural model",
        "description" => "Correct a text sentence by sentence with the cached neural grammar model for " \
                         "the language and return the corrected text plus character-offset edits " \
                         "(before, after, label, confidence). Token-level editing: the model fixes the " \
                         "error classes it was trained on and does not rewrite whole sentences. Fetch a " \
                         "model first with `kotoshu grammar fetch <language>`. Research-licence models " \
                         "are covered by the model card.",
        "inputSchema" => {
          "type" => "object",
          "properties" => {
            "text" => { "type" => "string", "description" => "The text to correct." },
            "language" => { "type" => "string", "description" => "Language code with a grammar model (default: en).",
                            "default" => "en" },
            "rounds" => { "type" => "integer", "minimum" => 1, "maximum" => 8,
                          "description" => "Decode rounds (default: 4).", "default" => 4 },
            "min_confidence" => { "type" => "number", "minimum" => 0, "maximum" => 1,
                                  "description" => "Confidence floor for an edit; omit to use the artifact's " \
                                                   "serving.json calibration." }
          },
          "required" => ["text"],
          "additionalProperties" => false
        },
        "annotations" => READ_ONLY
      }.freeze

      DETECT_LANGUAGE = {
        "name" => "detect_language",
        "title" => "Detect the language of a text",
        "description" => "Identify the language of a text: lid-176 over 176 languages when the model is " \
                         "cached, the built-in heuristic otherwise. Returns the language code and a score.",
        "inputSchema" => {
          "type" => "object",
          "properties" => {
            "text" => { "type" => "string", "description" => "The text to identify." }
          },
          "required" => ["text"],
          "additionalProperties" => false
        },
        "annotations" => READ_ONLY
      }.freeze

      DEFINITIONS = [CHECK_TEXT, SUGGEST_WORD, GRAMMAR_CORRECT, DETECT_LANGUAGE].freeze

      RESOURCES = [
        {
          "uri" => "kotoshu://languages",
          "name" => "Supported languages",
          "description" => "Language codes the gem registers, and the languages with a published neural " \
                           "grammar model.",
          "mimeType" => "application/json"
        },
        {
          "uri" => "kotoshu://grammar/cache",
          "name" => "Cached grammar models",
          "description" => "Neural grammar model directories present in the local gem cache " \
                           "(kotoshu grammar fetch).",
          "mimeType" => "application/json"
        }
      ].freeze

      module_function

      # Dispatch one tools/call.
      #
      # @param name [String] tool name
      # @param arguments [Hash, nil] parsed JSON arguments
      # @param engine [#check, #suggest, #grammar_correct, #detect_language]
      # @return [Hash] MCP CallToolResult (content + structuredContent + isError)
      # @raise [UnknownTool] for a name not in {DEFINITIONS}
      def call(name, arguments, engine)
        args = arguments.is_a?(Hash) ? arguments : {}
        payload =
          case name
          when "check_text" then call_check(args, engine)
          when "suggest_word" then call_suggest(args, engine)
          when "grammar_correct" then call_grammar(args, engine)
          when "detect_language" then call_detect(args, engine)
          else raise UnknownTool, "Unknown tool: #{name}"
          end
        success_result(payload)
      rescue InvalidArguments, Engine::ToolError => e
        error_result(e.message)
      end

      # Read one resources/read URI.
      #
      # @param uri [String]
      # @param engine [#languages, #cached_grammar_models]
      # @return [Hash] MCP ReadResourceResult
      # @raise [UnknownResource] for a URI not in {RESOURCES}
      def read_resource(uri, engine)
        payload =
          case uri.to_s
          when "kotoshu://languages" then engine.languages
          when "kotoshu://grammar/cache" then engine.cached_grammar_models
          else raise UnknownResource, "Unknown resource: #{uri}"
          end
        {
          "contents" => [
            { "uri" => uri.to_s, "mimeType" => "application/json", "text" => JSON.generate(payload) }
          ]
        }
      end

      # MCP CallToolResult for a successful call.
      def success_result(payload)
        {
          "content" => [{ "type" => "text", "text" => JSON.generate(payload) }],
          "structuredContent" => payload,
          "isError" => false
        }
      end

      # MCP CallToolResult for a tool execution error (isError: true).
      def error_result(message)
        {
          "content" => [{ "type" => "text", "text" => message.to_s }],
          "isError" => true
        }
      end

      def call_check(args, engine)
        text = string_arg(args, "text", required: true)
        language = string_arg(args, "language", default: "en")
        code = bool_arg(args, "code", default: false)
        engine.check(text: text, language: language, code: code)
      end

      def call_suggest(args, engine)
        word = string_arg(args, "word", required: true)
        raise InvalidArguments, "argument word must not be empty" if word.empty?

        language = string_arg(args, "language", default: "en")
        max = integer_arg(args, "max", default: 5, range: 1..20)
        engine.suggest(word: word, language: language, max: max)
      end

      def call_grammar(args, engine)
        text = string_arg(args, "text", required: true)
        language = string_arg(args, "language", default: "en")
        rounds = integer_arg(args, "rounds", default: 4, range: 1..8)
        min_confidence = number_arg(args, "min_confidence", range: 0.0..1.0)
        engine.grammar_correct(text: text, language: language, rounds: rounds,
                               min_confidence: min_confidence)
      end

      def call_detect(args, engine)
        text = string_arg(args, "text", required: true)
        engine.detect_language(text: text)
      end

      def string_arg(args, key, required: false, default: nil)
        value = args[key]
        if value.nil?
          raise InvalidArguments, "missing required argument: #{key}" if required

          return default
        end
        raise InvalidArguments, "argument #{key} must be a string" unless value.is_a?(String)

        value
      end

      def bool_arg(args, key, default:)
        return default unless args.key?(key) && !args[key].nil?

        value = args[key]
        raise InvalidArguments, "argument #{key} must be a boolean" unless [true, false].include?(value)

        value
      end

      def integer_arg(args, key, default:, range:)
        return default unless args.key?(key) && !args[key].nil?

        value = args[key]
        raise InvalidArguments, "argument #{key} must be an integer" unless value.is_a?(Integer)
        unless range.cover?(value)
          raise InvalidArguments, "argument #{key} must be between #{range.min} and #{range.max}"
        end

        value
      end

      def number_arg(args, key, range:)
        return nil unless args.key?(key) && !args[key].nil?

        value = args[key]
        raise InvalidArguments, "argument #{key} must be a number" unless value.is_a?(Numeric)
        unless range.cover?(value)
          raise InvalidArguments, "argument #{key} must be between #{range.min} and #{range.max}"
        end

        value.to_f
      end
    end
  end
end
