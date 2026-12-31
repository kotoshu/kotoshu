# frozen_string_literal: true

require "thor"
require "yeptris"

module Kotoshu
  module Cli
    # Neural grammar correction CLI — wired as `kotoshu grammar <subcommand>`
    # in cli.rb. The model is fetched once into the gem cache
    # (<cache>/grammar/<language>) and corrected through
    # {Kotoshu.grammar_correct}.
    class GrammarCommand < Thor
      class_option :language,
                   type: :string,
                   default: "en",
                   desc: "Language code (en, fr, de, ...)",
                   aliases: ["-l"]

      class_option :format,
                   type: :string,
                   enum: %w[text json],
                   default: "text",
                   desc: "Output format (text, json)",
                   aliases: ["-f"]

      desc "fetch LANGUAGE", "Download a neural grammar model into the gem cache"
      method_option :force,
                    type: :boolean,
                    default: false,
                    desc: "Re-download files already present"
      method_option :repo,
                    type: :string,
                    default: nil,
                    desc: "Override the Hugging Face model repository"
      def fetch(language)
        result = Kotoshu::Grammar::ModelStore.fetch(
          language, repo: options[:repo], force: options[:force]
        )
        puts "grammar model #{result[:repo]} -> #{result[:dir]} " \
             "(#{result[:files].length} files, #{result[:written].length} downloaded)"
      rescue Kotoshu::Grammar::ModelStore::FetchError => e
        raise Errors::ResourceUnavailable, e.message
      end

      desc "correct [TEXT]", "Correct text with the neural grammar model"
      long_desc <<~DESC
        Corrects TEXT (or stdin) with the neural grammar model in the
        gem cache for the language, or the directory given by
        --model-dir. Prints the corrected text, or the full result
        (corrected text, character-offset edits) with --format json.
      DESC
      method_option :model_dir,
                    type: :string,
                    default: nil,
                    desc: "Grammar model directory (default: <cache>/grammar/<language>)"
      method_option :rounds,
                    type: :numeric,
                    default: 4,
                    desc: "Decode rounds"
      method_option :min_confidence,
                    type: :numeric,
                    default: nil,
                    desc: "Confidence floor (default: the artifact's serving.json)"
      def correct(text = nil)
        result = Kotoshu.grammar_correct(
          read_text(text),
          language: options[:language],
          model_dir: options[:model_dir],
          rounds: options[:rounds],
          min_confidence: options[:min_confidence]
        )
        if options[:format] == "json"
          puts Yeptris::JSON.dump(result, pretty: true)
        else
          puts result[:corrected]
        end
      rescue Kotoshu::Grammar::Corrector::ModelUnavailable => e
        raise Errors::ResourceUnavailable, e.message
      end

      private

      def read_text(text)
        return text unless text.nil?

        raise Errors::UsageError, "no text given (pass TEXT or pipe it on stdin)" if $stdin.tty?

        $stdin.read
      end
    end
  end
end
