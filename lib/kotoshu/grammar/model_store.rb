# frozen_string_literal: true

require "json"
require "fileutils"

module Kotoshu
  module Grammar
    # Fetches the shipped neural grammar model for a language from its
    # Hugging Face repository (kotoshu/grammar-<lang>) into the gem
    # cache directory (<cache>/grammar/<language>) — the directory
    # {Corrector} reads by default.
    #
    # The repository tree is listed through the Hub API and every file
    # the tagger loads is downloaded: the ONNX tagger, labels.json,
    # the tokenizer files (pieces.json + charsmap.json for deberta-v3
    # family artifacts, vocab.json + merges.txt for roberta-family
    # ones), serving.json, accept_head.json and the prefix_space marker
    # when present.
    module ModelStore
      # Raised when the model cannot be located or downloaded.
      class FetchError < StandardError; end

      # language code -> Hugging Face model repository
      REPOS = {
        "en" => "kotoshu/grammar-en", "fr" => "kotoshu/grammar-fr",
        "es" => "kotoshu/grammar-es", "de" => "kotoshu/grammar-de",
        "ru" => "kotoshu/grammar-ru", "pt" => "kotoshu/grammar-pt",
        "nl" => "kotoshu/grammar-nl", "pl" => "kotoshu/grammar-pl",
        "it" => "kotoshu/grammar-it", "uk" => "kotoshu/grammar-uk",
        "tr" => "kotoshu/grammar-tr", "sr" => "kotoshu/grammar-sr",
        "el" => "kotoshu/grammar-el", "ur" => "kotoshu/grammar-ur",
        "ko" => "kotoshu/grammar-ko",
        "zh" => "kotoshu/grammar-cjk", "zh-hans" => "kotoshu/grammar-cjk",
        "zh-hant" => "kotoshu/grammar-cjk", "ja" => "kotoshu/grammar-cjk"
      }.freeze

      # Files the tagger loads; anything else in the repository is skipped.
      FILES = %w[
        gec-tagger.int8.onnx labels.json pieces.json charsmap.json
        vocab.json merges.txt prefix_space serving.json accept_head.json
      ].freeze

      HUB = "https://huggingface.co"

      module_function

      # The Hugging Face repository for a language code.
      #
      # @param language [String]
      # @return [String]
      # @raise [FetchError] when the language has no grammar model
      def repo_for(language)
        REPOS[language.to_s.downcase] or
          raise FetchError, "no grammar model repository for language #{language.inspect}"
      end

      # Download the model files into the gem cache location.
      #
      # @param language [String] language code
      # @param repo [String, nil] override the repository
      # @param force [Boolean] re-download files that are already present
      # @param getter [#call, nil] HTTP GET (injectable for tests)
      # @return [Hash] { dir:, repo:, files: [present names], written: [downloaded names] }
      def fetch(language, repo: nil, force: false, getter: nil)
        repo ||= repo_for(language)
        getter ||= default_getter
        names = available_files(repo, getter)
        dir = Corrector.default_model_dir(language)
        FileUtils.mkdir_p(dir)
        written = []
        names.each do |name|
          dest = File.join(dir, name)
          next if !force && File.file?(dest) && File.size(dest).positive?

          body = getter.call("#{HUB}/#{repo}/resolve/main/#{name}")
          raise FetchError, "download failed: #{repo}/#{name}" if body.nil?

          tmp = "#{dest}.part"
          File.binwrite(tmp, body)
          File.rename(tmp, dest)
          written << name
        end
        { dir: dir, repo: repo, files: names, written: written }
      end

      # The loadable files of a model repository.
      def available_files(repo, getter)
        body = getter.call("#{HUB}/api/models/#{repo}/tree/main")
        raise FetchError, "cannot list #{repo}: empty response" if body.nil?

        tree = JSON.parse(body)
        names = tree.map { |entry| entry["path"] } & FILES
        missing = %w[gec-tagger.int8.onnx labels.json] - names
        unless missing.empty?
          raise FetchError, "#{repo} is not a grammar model: missing #{missing.join(', ')}"
        end

        names
      rescue JSON::ParserError => e
        raise FetchError, "cannot parse the #{repo} file list: #{e.message}"
      end

      def default_getter
        lambda do |url|
          Kotoshu::Integrity::NetHTTP.get(url)
        rescue Kotoshu::Integrity::NetHTTP::HttpError,
               Kotoshu::Integrity::NetHTTP::TooManyRedirects => e
          raise FetchError, e.message
        end
      end
    end
  end
end
