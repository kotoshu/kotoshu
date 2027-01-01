# frozen_string_literal: true

require "set"

module Kotoshu
  module Cli
    # Runs the check pipeline over the files touched by a git diff and
    # keeps only errors whose line is in the changed-line set
    # (issue #527). The whole file still feeds the tokenizer, so error
    # offsets and surrounding context are exact; only the reporting is
    # restricted to changed lines.
    #
    # Quacks like {DirectoryCheck} for the CLI's directory result
    # presenters (outcomes, file_count, word_count, error_count,
    # failed?, suppressed_count, stale_count).
    class DiffCheck
      # Outcome for one changed file (same shape as DirectoryCheck's).
      FileOutcome = Struct.new(:path, :result, :application, keyword_init: true)

      TEXT_EXTENSIONS = DirectoryWalker::TEXT_EXTENSIONS

      attr_reader :outcomes

      # @param root [String] repository root
      # @param lines [Hash{String=>Set<Integer>}] changed lines relative
      #   to +root+
      # @param check [#call] callable(text, suggestions_filter:) ->
      #   Models::Result::DocumentResult
      # @param targets [Array<String>] explicit files/directories to
      #   narrow the changed files to (empty = all changed files)
      # @param baseline_path [String, nil] --baseline file
      # @param include_globs [Array<String>] --include globs
      # @param exclude_globs [Array<String>] --exclude globs
      # @param all_files [Boolean] true with --code: check changed files
      #   of any extension, not only the known text extensions
      def initialize(root:, lines:, check:, targets: [], baseline_path: nil,
                     include_globs: [], exclude_globs: [], all_files: false)
        @root = root
        @lines = lines
        @check = check
        @targets = Array(targets)
        @baseline_path = baseline_path
        @walker = DirectoryWalker.new(include_globs: include_globs, exclude_globs: exclude_globs)
        @all_files = all_files
        @outcomes = []
      end

      # Check every selected changed file.
      #
      # @return [Array<FileOutcome>]
      def run
        @outcomes = selected_files.map { |path| check_file(path) }
        @outcomes
      end

      # @return [Integer]
      def file_count
        @outcomes.size
      end

      # @return [Integer]
      def error_count
        @outcomes.sum { |outcome| outcome.result.error_count }
      end

      # @return [Integer]
      def word_count
        @outcomes.sum { |outcome| outcome.result.word_count }
      end

      # Whether any file failed: spelling errors or rule-pack findings.
      #
      # @return [Boolean]
      def failed?
        @outcomes.any? do |outcome|
          outcome.result.failed? || rule_findings(outcome.result).any?
        end
      end

      # Total rule-pack findings on changed lines across all files.
      #
      # @return [Integer]
      def rule_finding_count
        @outcomes.sum { |outcome| rule_findings(outcome.result).size }
      end

      # @return [Integer]
      def suppressed_count
        applications.sum(&:suppressed_count)
      end

      # @return [Integer]
      def stale_count
        applications.sum(&:stale_count)
      end

      private

      # Rule-pack findings attached to a result (empty without a profile).
      #
      # @return [Array<Hash>]
      def rule_findings(result)
        Array(result.metadata && result.metadata[:rule_findings])
      end

      def applications
        @outcomes.filter_map(&:application)
      end

      # Resolve targets into absolute file paths that are also changed.
      def selected_files
        if @targets.empty?
          default_changed_files
        else
          expand_targets.select { |path| changed_lines_for(path)&.any? }
        end
      end

      def default_changed_files
        @lines.keys.sort.filter_map do |relative|
          absolute = File.join(@root, relative)
          next unless File.file?(absolute)
          next unless @all_files || TEXT_EXTENSIONS.include?(File.extname(relative).downcase)

          absolute
        end
      end

      def expand_targets
        files = @targets.select { |target| File.file?(target) }
        @targets.select { |target| File.directory?(target) }.each do |dir|
          files.concat(@walker.files(dir))
        end
        files.uniq
      end

      # Changed-line set for an absolute path, or nil when the file has
      # no changed lines.
      def changed_lines_for(path)
        relative = relative_to_root(path)
        return nil if relative.nil?

        @lines[relative]
      end

      def relative_to_root(path)
        expanded = File.expand_path(path)
        root_prefix = "#{File.expand_path(@root)}/"
        return expanded.delete_prefix(root_prefix) if expanded.start_with?(root_prefix)

        nil
      end

      def check_file(path)
        text = File.read(path, encoding: Kotoshu.configuration.encoding).scrub
        lines = changed_lines_for(path)
        result = @check.call(text)
        filtered = filter_result(text, result, lines)
        application = apply_baseline(filtered, path)
        filtered = application.result if application
        FileOutcome.new(path: path, result: filtered, application: application)
      end

      def filter_result(text, result, lines)
        kept = result.errors.select do |error|
          line = Documents::SourcePosition.line_for_offset(text, error.position || 0)
          lines.include?(line)
        end
        metadata = (result.metadata || {}).dup
        if metadata[:rule_findings]
          metadata[:rule_findings] = metadata[:rule_findings].select do |finding|
            line = finding[:line] ||
              Documents::SourcePosition.line_for_offset(text, finding[:start_offset] || 0)
            lines.include?(line)
          end
        end
        Models::Result::DocumentResult.new(
          file: result.file,
          errors: kept,
          suppressed_errors: result.suppressed_errors,
          word_count: result.word_count,
          metadata: metadata
        )
      end

      def apply_baseline(result, path)
        return nil unless @baseline_path

        baseline_store.apply(result, file: path)
      end

      def baseline_store
        @baseline_store ||= Baseline::Store.load(@baseline_path)
      end
    end
  end
end
