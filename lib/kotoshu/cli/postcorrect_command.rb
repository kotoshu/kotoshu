# frozen_string_literal: true

require "yeptris"

module Kotoshu
  module Cli
    # Implementation of `kotoshu postcorrect` (wired as a command on
    # {Cli} in cli.rb).
    #
    # Corrects ASR transcripts (+--source asr+) and OCR text
    # (+--source ocr+) with script-aware tokenisation, the original OCR
    # confusion table, diacritic restoration through the dictionary and
    # the dictionary edit sweep. Only non-word tokens are changed;
    # real-word corrections are off because no calibrated contextual
    # layer is shipped.
    class PostcorrectCommand
      # @param options [Hash] the Thor options hash (language, format,
      #   source, dictionary, vocabulary, file, max_edits, edit_sweep)
      def initialize(options)
        @options = options
      end

      # Run the command and return the text to print.
      #
      # @param text [String, nil] TEXT argument, or nil for --file/stdin
      # @return [String]
      # @raise [Errors::UsageError] bad options or missing input
      # @raise [Errors::ResourceUnavailable] language not set up
      def run(text = nil)
        source = @options[:source].to_s.downcase
        unless %w[asr ocr].include?(source)
          raise Errors::UsageError, "postcorrect needs --source asr or --source ocr"
        end

        input, origin = read_input(text)
        language = resolve_language(input)
        dictionary = load_dictionary(language)
        result = Kotoshu::Postcorrect.correct(
          input,
          source: source.to_sym,
          language: language,
          dictionary: dictionary,
          vocabulary: @options[:vocabulary],
          max_edits: @options[:max_edits] || 2,
          edit_sweep: @options[:edit_sweep].nil? || @options[:edit_sweep],
          frequency_ranked: @options[:frequency_ranked] ? true : false
        )

        case @options[:format].to_s
        when "json" then Yeptris::JSON.dump(payload(result), pretty: true)
        when "sarif" then Yeptris::JSON.dump(sarif_document(result, origin), pretty: true)
        else result.corrected
        end
      rescue Kotoshu::ResourceNotSetupError => e
        raise Errors::ResourceUnavailable, e.message
      rescue Kotoshu::DictionaryNotFoundError, Errno::ENOENT => e
        raise Errors::UsageError, e.message
      end

      SARIF_KINDS = {
        "ocr_confusion" => "OCR glyph confusion from the original confusion table",
        "homoglyph" => "Cross-script look-alike normalisation",
        "diacritic" => "Diacritic restoration through the dictionary",
        "edit_sweep" => "Dictionary edit-sweep correction",
        "merge" => "Join two tokens into one dictionary word",
        "split" => "Split one token into two dictionary words"
      }.freeze

      private

      def read_input(text)
        return [File.read(@options[:file], encoding: "UTF-8"), @options[:file]] if @options[:file]
        return [text, "stdin"] if text
        return [$stdin.read, "stdin"] unless $stdin.tty?

        raise Errors::UsageError, "no text given (pass TEXT, --file, or pipe it on stdin)"
      end

      def resolve_language(text)
        default = Kotoshu.configuration.default_language || "en"
        result = LanguageResolver.new(
          flag_value: @options[:language],
          default_language: default
        ).resolve(text: text)
        warn "# #{result.note}" if result.note
        result.language || default
      end

      def load_dictionary(language)
        path = @options[:dictionary]
        if path
          Kotoshu::Dictionary::PlainText.new(path, language_code: language)
        else
          Kotoshu.spellchecker_for(language).dictionary
        end
      end

      # Machine-readable result shape (camelCase keys, like the check
      # command's JSON output).
      def payload(result)
        {
          "source" => result.source.to_s,
          "language" => result.language,
          "input" => result.text,
          "corrected" => result.corrected,
          "changed" => result.changed?,
          "editCount" => result.edits.length,
          "tokenCount" => result.token_count,
          "realWordCorrections" => result.real_word_corrections,
          "limits" => result.limits,
          "edits" => result.edits.map { |edit| edit_json(edit) }
        }
      end

      def edit_json(edit)
        {
          "start" => edit.char_start,
          "end" => edit.char_end,
          "byteStart" => edit.byte_start,
          "byteEnd" => edit.byte_end,
          "line" => edit.line,
          "column" => edit.column,
          "before" => edit.before,
          "after" => edit.after,
          "kind" => edit.kind.to_s,
          "rule" => edit.rule,
          "confidence" => edit.confidence,
          "distance" => edit.distance,
          "alternatives" => edit.alternatives
        }
      end

      def sarif_document(result, origin)
        {
          "version" => "2.1.0",
          "$schema" => "https://json.schemastore.org/sarif-2.1.0.json",
          "runs" => [
            {
              "tool" => {
                "driver" => {
                  "name" => "kotoshu",
                  "version" => Kotoshu::VERSION,
                  "informationUri" => "https://github.com/kotoshu/kotoshu",
                  "rules" => sarif_rules
                }
              },
              "properties" => {
                "source" => result.source.to_s,
                "language" => result.language,
                "tokenCount" => result.token_count,
                "realWordCorrections" => result.real_word_corrections,
                "limits" => result.limits
              },
              "results" => result.edits.map { |edit| sarif_result(edit, origin) }
            }
          ]
        }
      end

      def sarif_rules
        SARIF_KINDS.map do |kind, description|
          {
            "id" => "kotoshu/postcorrect-#{kind.tr('_', '-')}",
            "name" => kind.split("_").map(&:capitalize).join,
            "shortDescription" => { "text" => description }
          }
        end
      end

      def sarif_result(edit, origin)
        length = edit.char_end - edit.char_start
        region = {
          "startLine" => edit.line,
          "startColumn" => edit.column,
          "charOffset" => edit.char_start,
          "charLength" => length
        }
        {
          "ruleId" => "kotoshu/postcorrect-#{edit.kind.to_s.tr('_', '-')}",
          "level" => "warning",
          "message" => {
            "text" => "'#{edit.before}' -> '#{edit.after}' (#{edit.kind}, confidence #{edit.confidence})"
          },
          "locations" => [
            {
              "physicalLocation" => {
                "artifactLocation" => { "uri" => origin },
                "region" => region
              }
            }
          ],
          "fixes" => [
            {
              "description" => { "text" => "Replace '#{edit.before}' with '#{edit.after}'" },
              "artifactChanges" => [
                {
                  "artifactLocation" => { "uri" => origin },
                  "replacements" => [
                    {
                      "deletedRegion" => {
                        "charOffset" => edit.char_start,
                        "charLength" => length
                      },
                      "insertedContent" => { "text" => edit.after }
                    }
                  ]
                }
              ]
            }
          ],
          "properties" => {
            "kind" => edit.kind.to_s,
            "rule" => edit.rule,
            "confidence" => edit.confidence,
            "distance" => edit.distance,
            "alternatives" => edit.alternatives
          }
        }
      end
    end
  end
end
