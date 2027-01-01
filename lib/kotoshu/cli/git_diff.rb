# frozen_string_literal: true

require "open3"
require "set"

module Kotoshu
  module Cli
    # Reads `git diff -U0` and maps changed files to the line numbers
    # that changed in the new version of each file (issue #527).
    module GitDiff
      # Raised when git cannot be run or the revision range is invalid.
      class GitError < StandardError; end

      HUNK = /\A@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@/
      # Git writes "/dev/null" in patch headers on every platform
      # (including Windows, where File::NULL is "NUL").
      DEV_NULL = "/dev/null" # rubocop:disable Style/FileNull -- git writes /dev/null on every platform

      module_function

      # Run git diff for +cwd+ and return the changed lines.
      #
      # @param cwd [String] directory inside the repository
      # @param range [String, nil] "<rev>" (working tree vs rev) or
      #   "<rev1>:<rev2>" (committed range)
      # @param staged [Boolean] diff the index against HEAD
      # @return [Hash] { root: String, lines: Hash<String => Set<Integer>> }
      #   with paths relative to the repository root
      # @raise [GitError]
      def changed_lines(cwd:, range: nil, staged: false)
        root = toplevel(cwd)
        args = ["-C", root, "-c", "core.quotePath=false", "diff",
                "--no-color", "--no-ext-diff", "--unified=0",
                "--src-prefix=a/", "--dst-prefix=b/"]
        args << "--cached" if staged
        if !staged && range && !range.empty?
          args.concat(range_args(range))
        end
        args << "--"
        stdout, stderr, status = Open3.capture3("git", *args)
        raise GitError, stderr.strip.empty? ? "git diff failed" : stderr.strip unless status.success?

        { root: root, lines: parse_hunks(stdout) }
      rescue Errno::ENOENT
        raise GitError, "git executable not found"
      end

      # Repository top level for +cwd+.
      #
      # @param cwd [String]
      # @return [String]
      def toplevel(cwd)
        stdout, stderr, status = Open3.capture3("git", "-C", cwd, "rev-parse", "--show-toplevel")
        unless status.success?
          message = stderr.strip
          message = "not a git repository: #{cwd}" if message.empty?
          raise GitError, message
        end
        stdout.strip
      rescue Errno::ENOENT
        raise GitError, "git executable not found"
      end

      # Translate a "<rev>" or "<rev1>:<rev2>" range into git diff
      # revision arguments.
      #
      # @param range [String]
      # @return [Array<String>]
      def range_args(range)
        text = range.to_s
        if text.include?(":")
          left, right = text.split(":", 2)
          return [left, right] unless left.empty? || right.empty?
        end
        [text]
      end

      # Parse `git diff -U0` output into path => Set of new-file lines.
      #
      # @param patch [String]
      # @return [Hash<String => Set<Integer>>]
      def parse_hunks(patch)
        changed = {}
        path = nil
        patch.each_line do |line|
          if line.start_with?("+++ ")
            target = line[4..].to_s.chomp
            path = target == DEV_NULL ? nil : unquote(target.delete_prefix("b/"))
          elsif line.start_with?("@@ ") && path
            match = HUNK.match(line)
            next unless match

            start = match[1].to_i
            count = match[2] ? match[2].to_i : 1
            next if count <= 0 || start <= 0

            lines = changed[path] ||= Set.new
            (start...(start + count)).each { |number| lines << number }
          end
        end
        changed
      end

      def unquote(path)
        text = path.to_s
        return text unless text.start_with?('"') && text.end_with?('"')

        text[1..-2].gsub(/\\(.)/) do
          escape = Regexp.last_match(1)
          case escape
          when "n" then "\n"
          when "t" then "\t"
          else escape
          end
        end
      end
    end
  end
end
