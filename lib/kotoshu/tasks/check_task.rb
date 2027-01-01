# frozen_string_literal: true

module Kotoshu
  # Rake integration namespace (plan 89). Requiring
  # `kotoshu/tasks` installs the default {CheckTask}; build custom
  # tasks by constructing {CheckTask} yourself.
  module Tasks
    # Rake task checking a repository text files with the plan-88
    # file selection (plan 89, item 3).
    #
    # @example Default task via require
    #   # Rakefile
    #   require "kotoshu/tasks"
    #   # provides rake kotoshu:check over the repo text files
    #
    # @example Configured
    #   Kotoshu::Tasks::CheckTask.new do |t|
    #     t.files = FileList["_posts/**/*.md"]
    #     t.language = "en"
    #     t.fail_on_error = true
    #   end
    class CheckTask
      include Rake::DSL

      # @param name [Symbol] task name under the kotoshu namespace
      # @yieldparam task [CheckTask] self for configuration
      def initialize(name = :check, &block)
        @name = name
        @files = nil
        @root = Dir.pwd
        @language = nil
        @fail_on_error = true
        @baseline_path = nil
        @profile = nil
        @rules = nil
        yield self if block

        define
      end

      attr_accessor :name, :files, :root, :language, :fail_on_error, :baseline_path,
                    :profile, :rules

      # The files the task will check: the configured list, or the
      # plan-88 selection over the root.
      #
      # @return [Array<String>]
      def target_files
        return Array(files) if files

        Cli::DirectoryWalker.new.files(root)
      end

      private

      # Register the kotoshu:<name> task.
      def define
        desc "Check spelling in the repository text files"
        namespace :kotoshu do
          task(name) { run }
        end
      end

      # Run the check and abort on errors when fail_on_error.
      def run
        runner = Cli::DirectoryCheck.new(
          target_files,
          check: lambda do |text, suggestions_filter: nil, source: nil|
            check_text(text, suggestions_filter: suggestions_filter, source: source)
          end,
          baseline_path: baseline_path
        )
        runner.run
        report(runner)
        if fail_on_error && runner.failed?
          spelling = "#{runner.error_count} spelling error(s)"
          if runner.rule_finding_count.positive?
            abort("kotoshu: #{spelling}, #{runner.rule_finding_count} rule finding(s) in " \
                  "#{runner.file_count} file(s)")
          else
            abort("kotoshu: #{spelling} in #{runner.file_count} file(s)")
          end
        end
      end

      # Check one text through the configured language, plus the
      # configured rule profile when set.
      #
      # @param text [String] file contents
      # @param suggestions_filter [#call, nil] baseline budget filter
      #   (plan 116) — see Baseline::Store#suggestions_filter_for
      # @param source [String, nil] file path (selects the document
      #   format for rule packs)
      # @return [Models::Result::DocumentResult]
      def check_text(text, suggestions_filter: nil, source: nil)
        result = if language
                   Kotoshu.spellchecker_for(language).check(text, suggestions_filter: suggestions_filter)
                 else
                   Kotoshu.check(text, suggestions_filter: suggestions_filter)
                 end
        attach_rule_findings(result, text, source) if profile || rules
        result
      end

      # Run the selected rule pack over +text+ and attach its findings
      # and readability report to the result metadata.
      def attach_rule_findings(result, text, source)
        lang = (language || Kotoshu.configuration.default_language || "en").to_s
        prof = profile
        resolved = nil
        if rules && prof.nil?
          if rules.is_a?(String) && Grammar::RulePacks.pack?(rules)
            prof = rules
          elsif rules.is_a?(String) && rules.include?(",")
            resolved = Grammar::RulePacks.resolve(rules.split(",").map(&:strip))
          else
            resolved = Grammar::RulePacks.resolve(rules)
          end
        end
        format = if source.to_s.match?(/\.(adoc|asciidoc)\z/i)
                   :asciidoc
                 elsif source.to_s.match?(/\.(md|markdown|mdx)\z/i)
                   :markdown
                 else
                   :auto
                 end
        checker = Grammar::Checker.new(language: lang, profile: prof, rules: resolved,
                                       format: format)
        outcome = checker.result(text)
        result.metadata[:rule_profile] = prof || "rules:#{rules}"
        result.metadata[:rule_findings] = outcome[:findings]
        result.metadata[:readability] = outcome[:readability] if outcome[:readability]
        result
      end

      # Print one line per file with errors plus a summary.
      def report(runner)
        runner.outcomes.each do |outcome|
          outcome.result.each_error do |error|
            suggestions = error.has_suggestions? ? " -> #{error.top_suggestions(3).join(', ')}" : ""
            puts "#{outcome.path}: #{error.word}#{suggestions}"
          end
          Array(outcome.result.metadata[:rule_findings]).each do |finding|
            puts "#{outcome.path}:#{finding[:line]}: [#{finding[:rule_id]}] #{finding[:message]}"
          end
        end
        summary = "#{runner.file_count} file(s) checked, #{runner.error_count} error(s)"
        rule_count = runner.rule_finding_count
        summary += ", #{rule_count} rule finding(s)" if rule_count.positive?
        puts summary
      end
    end
  end
end
