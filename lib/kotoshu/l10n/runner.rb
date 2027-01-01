# frozen_string_literal: true

module Kotoshu
  module L10n
    # Walks paths (catalog files and/or directories), reads each catalog,
    # filters segments to the requested locale, runs the checks and
    # returns a {Report}. Read-only: catalog files are never modified.
    class Runner
      SKIP_DIRS = %w[.git .hg .svn node_modules vendor target build dist .bundle coverage].freeze

      # @param locale [String, nil] requested target locale
      # @param glossary [Glossary, nil]
      # @param checks [Array<Symbol>] checks to run
      # @param spellchecker [#call, nil] overrides Kotoshu.check(text, language:)
      # @param detector [#call, :default, nil] language detector override
      def initialize(locale: nil, glossary: nil, checks: Checker::DEFAULT_CHECKS,
                     spellchecker: nil, detector: :default)
        @locale = locale
        @checker = Checker.new(locale: locale, glossary: glossary, checks: checks,
                               spellchecker: spellchecker, detector: detector)
      end

      # @param paths [Array<String>] files and/or directories
      # @return [Report]
      def run(paths)
        files = {}
        findings = []
        paths.each do |path|
          raise ArgumentError, "No such file or directory: #{path}" unless File.exist?(path)

          if File.directory?(path)
            discover_files(path).each do |file|
              process_file(file, files, findings, from_directory: true)
            end
          elsif File.file?(path)
            process_file(path, files, findings, from_directory: false)
          end
        end
        Report.new(locale: resolved_locale(files), files: files, findings: findings)
      end

      private

      def discover_files(dir)
        results = []
        walk(dir, results)
        results.sort
      end

      def walk(dir, results)
        Dir.children(dir).sort.each do |entry|
          next if entry.start_with?(".")

          full = File.join(dir, entry)
          if File.symlink?(full)
            next
          elsif File.directory?(full)
            next if SKIP_DIRS.include?(entry)

            walk(full, results)
          elsif File.file?(full)
            results << full if Reader.catalog_extension?(full) && Reader.catalog_file?(full)
          end
        end
      end

      def process_file(file, files, findings, from_directory:)
        raw = Reader.read(file, locale: @locale, skip_default_values: from_directory)
        segments = filter_locale(raw)
        return if raw.any? && segments.empty?

        files[file] = segments
        findings.concat(@checker.check(segments, file: file))
      end

      def filter_locale(segments)
        return segments if @locale.nil? || @locale.to_s.empty?

        segments.filter_map do |segment|
          if segment.locale.nil? || segment.locale.to_s.empty?
            segment.locale = @locale
            segment
          elsif L10n.locales_match?(segment.locale, @locale)
            segment
          end
        end
      end

      def resolved_locale(files)
        return @locale unless @locale.nil? || @locale.to_s.empty?

        files.values.flatten.map(&:locale).compact.uniq.first
      end
    end
  end
end
