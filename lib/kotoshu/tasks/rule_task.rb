# frozen_string_literal: true

module Kotoshu
  module Tasks
    # Rake task that runs a rule pack over AsciiDoc / Metanorma sources
    # without requiring a spelling dictionary. Wire it into a document
    # build so a style violation fails the build:
    #
    #   require "kotoshu/tasks"
    #   Kotoshu::Tasks::MetanormaTask.new          # rake kotoshu:metanorma
    #   task html: "kotoshu:metanorma"             # run before the build
    #
    # Or configure a custom task:
    #
    #   Kotoshu::Tasks::RuleTask.new(:house_style) do |t|
    #     t.files = FileList["sources/**/*.adoc"]
    #     t.profile = "iso"
    #   end
    #
    # Only prose is checked: AsciiDoc source and listing blocks,
    # attribute entries and passthrough blocks are skipped by
    # {Documents::AsciidocDocument}. A finding at or above +severity_floor+
    # (+"error"+ by default) aborts the build when +fail_on_error+ is set.
    class RuleTask
      include Rake::DSL

      SEVERITIES = %w[warning error].freeze

      attr_accessor :name, :files, :root, :profile, :rules, :language,
                    :fail_on_error, :severity_floor, :format

      # @param name [Symbol] task name under the kotoshu namespace
      # @param default_profile [String, nil] profile used when the block
      #   does not set one
      # @yieldparam task [RuleTask] self for configuration
      def initialize(name = :rules, default_profile: nil, &block)
        @name = name
        @files = nil
        @root = Dir.pwd
        @profile = default_profile
        @rules = nil
        @language = "en"
        @fail_on_error = true
        @severity_floor = "error"
        @format = :auto
        yield self if block

        define
      end

      # The files the task checks: the configured list, or every
      # AsciiDoc source under +root+.
      #
      # @return [Array<String>]
      def target_files
        return Array(files) if files

        (Dir.glob(File.join(root, "**", "*.adoc")) +
          Dir.glob(File.join(root, "**", "*.asciidoc"))).sort
      end

      private

      def define
        desc "Check documents against a kotoshu rule pack"
        namespace :kotoshu do
          task(name) { run }
        end
      end

      def run
        checker = build_checker
        finding_count = 0
        failing_count = 0
        checked = 0
        target_files.each do |path|
          next unless File.file?(path)

          checked += 1
          text = File.read(path).scrub
          findings = checker.result(text)[:findings]
          findings.each do |finding|
            finding_count += 1
            failing_count += 1 if failing?(finding)
            puts "#{path}:#{finding[:line]}: [#{finding[:rule_id]}] #{finding[:message]}"
          end
        end
        puts "#{checked} file(s) checked, #{finding_count} rule finding(s)"
        return unless fail_on_error && failing_count.positive?

        abort("kotoshu: #{failing_count} rule finding(s) at or above " \
              "'#{severity_floor}' in #{checked} file(s)")
      end

      def build_checker
        resolved = rules.nil? ? nil : Grammar::RulePacks.resolve(rules, language: language)
        Grammar::Checker.new(language: language, profile: profile, rules: resolved,
                             format: format)
      end

      def failing?(finding)
        severity = (finding[:severity] || "warning").to_s
        SEVERITIES.index(severity).to_i >= SEVERITIES.index(severity_floor).to_i
      end
    end

    # Rule task preconfigured for Metanorma document builds: defaults to
    # the ISO/IEC house-style pack and AsciiDoc sources, and fails the
    # build on error-severity findings.
    class MetanormaTask < RuleTask
      def initialize(name = :metanorma, &block)
        super(name, default_profile: "iso", &block)
      end
    end
  end
end
