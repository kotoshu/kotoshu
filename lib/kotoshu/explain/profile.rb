# frozen_string_literal: true

require "fileutils"
require "time"
require "lutaml/model"
Kotoshu::LutamlCompat.apply!

module Kotoshu
  module Explain
    # One recurring word in a learner profile record.
    class ProfileWord < Lutaml::Model::Serializable
      attribute :word, :string
      attribute :after, :string
      attribute :error_class, :string
      attribute :count, :integer, default: 1

      # @param word [String]
      # @param after [String]
      # @param error_class [String]
      # @param count [Integer]
      def initialize(word: "", after: "", error_class: "other", count: 1, **kwargs)
        super(word: word.to_s, after: after.to_s, error_class: error_class.to_s,
              count: count, **kwargs)
      end
    end

    # One explain run stored in the profile: when, language, per-class
    # counts, and the words that triggered edits.
    class ProfileRecord < Lutaml::Model::Serializable
      attribute :at, :string
      attribute :language, :string, default: "en"
      attribute :counts, :hash, default: {}
      attribute :words, ProfileWord, collection: true

      # @param at [String] ISO 8601 UTC timestamp
      # @param language [String]
      # @param counts [Hash{String=>Integer}]
      # @param words [Array<ProfileWord>]
      def initialize(at: "", language: "en", counts: {}, words: [], **kwargs)
        super(at: at.to_s, language: language.to_s, counts: counts, words: words, **kwargs)
      end
    end

    # Local learner profile (issue #526): an opt-in JSON file under
    # ~/.config/kotoshu/ (`learner-profile.json`, override with
    # KOTOSHU_LEARNER_PROFILE) holding a list of explain records.
    #
    # The profile is local-only: nothing in this class reads or writes
    # the network, and the file itself is the JSON export.
    class Profile < Lutaml::Model::Serializable
      VERSION = 1
      DEFAULT_FILENAME = "learner-profile.json"

      attribute :version, :integer, default: VERSION
      attribute :records, ProfileRecord, collection: true

      # @param version [Integer]
      # @param records [Array<ProfileRecord>]
      def initialize(version: VERSION, records: [], **kwargs)
        super
      end

      class << self
        # Default profile path: KOTOSHU_LEARNER_PROFILE, else
        # `<config_path>/learner-profile.json` (~/.config/kotoshu/).
        #
        # @return [String]
        def default_path
          ENV.fetch("KOTOSHU_LEARNER_PROFILE", nil) ||
            File.join(Kotoshu::Paths.config_path, DEFAULT_FILENAME)
        end

        # Load the profile from disk; a missing file is an empty profile.
        #
        # @param path [String]
        # @return [Profile]
        def load_file(path = default_path)
          return new unless File.file?(path)

          from_json(File.read(path, encoding: "UTF-8"))
        rescue Lutaml::Model::InvalidValueError, RuntimeError
          new
        end

        # Record one explain report into the profile and save it.
        #
        # @param report [Report]
        # @param path [String]
        # @param at [Time] timestamp (default: now)
        # @return [Profile]
        def record_report!(report, path: default_path, at: Time.now.utc)
          profile = load_file(path)
          profile.records << build_record(report, at: at)
          profile.save(path)
          profile
        end

        # Build a ProfileRecord from an explain report.
        #
        # @param report [Report]
        # @param at [Time]
        # @return [ProfileRecord]
        def build_record(report, at: Time.now.utc)
          counts = report.counts.reject { |_klass, count| count.to_i.zero? }
          words = report.edits.reject { |edit| edit.before.to_s.strip.empty? }
            .group_by { |edit| [edit.before.to_s.strip.downcase, edit.after.to_s.strip.downcase, edit.error_class] }
            .map do |(word, after, error_class), group|
              ProfileWord.new(word: word, after: after, error_class: error_class,
                              count: group.size)
            end
          ProfileRecord.new(at: at.utc.iso8601, language: report.language,
                            counts: counts, words: words)
        end
      end

      # Write the profile as pretty JSON, creating the directory.
      #
      # @param path [String]
      # @return [String] the path written
      def save(path = self.class.default_path)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, export, encoding: "UTF-8")
        path
      end

      # The profile as pretty JSON (the export format).
      #
      # @return [String]
      def export
        require "yeptris"
        Yeptris::JSON.dump(self.class.as_json(self), pretty: true)
      end

      # Total edits per class across all records.
      #
      # @return [Hash{String=>Integer}]
      def class_totals
        totals = Taxonomy::CLASSES.to_h { |klass| [klass, 0] }
        records.each do |record|
          record.counts.each do |klass, count|
            totals[klass] = totals.fetch(klass, 0) + count.to_i
          end
        end
        totals
      end

      # The most frequent words across all records, by (word, after,
      # class).
      #
      # @param limit [Integer]
      # @return [Array<ProfileWord>]
      def top_words(limit: 10)
        grouped = Hash.new(0)
        records.each do |record|
          record.words.each do |entry|
            grouped[[entry.word, entry.after, entry.error_class]] += entry.count.to_i
          end
        end
        grouped.map do |(word, after, error_class), count|
          ProfileWord.new(word: word, after: after, error_class: error_class, count: count)
        end.sort_by { |entry| [-entry.count, entry.word] }.first(limit)
      end
    end
  end
end
