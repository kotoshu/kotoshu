# frozen_string_literal: true

require "lutaml/model"
Kotoshu::LutamlCompat.apply!

module Kotoshu
  module Cli
    # Commit-message checking helpers (issue #527): strips the git
    # comment template and the scissors section without moving
    # character offsets, and an opt-in original convention tier
    # (subject length, imperative mood, blank line before the body).
    module CommitMessage
      SCISSORS = /^# -+ >8 -+$/
      MAX_SUBJECT_LENGTH = 72

      # Words ending in -ed/-ing that are not past/gerund forms.
      ALLOWED_IMPERATIVE = %w[
        need feed seed speed bleed breed shed embed red bed led wed fled sped
        read bring string thing ping ring sing swing spring wing king
        during nothing something anything everything
      ].freeze

      # Third-person verb forms common in commit subjects.
      COMMON_3SG = %w[
        adds fixes updates removes changes bumps implements refactors
        documents improves corrects supports moves renames deletes creates
        reverts merges closes opens enables disables allows drops keeps
        renames simplifies clarifies restores upgrades downgrades
      ].freeze

      # One convention finding.
      class Finding < Lutaml::Model::Serializable
        attribute :rule_id, :string
        attribute :message, :string
        attribute :line, :integer, default: 1
        attribute :offset, :integer, default: 0
        attribute :length, :integer, default: 0
        attribute :severity, :string, default: "warning"

        # @param rule_id [String]
        # @param message [String]
        # @param line [Integer]
        # @param offset [Integer]
        # @param length [Integer]
        # @param severity [String]
        def initialize(rule_id: "", message: "", line: 1, offset: 0, length: 0,
                       severity: "warning", **kwargs)
          super(rule_id: rule_id.to_s, message: message.to_s, line: line,
                offset: offset, length: length, severity: severity.to_s, **kwargs)
        end
      end

      module_function

      # Replace git comment lines and everything from the scissors line
      # down with spaces, preserving character offsets and newlines.
      #
      # @param text [String] raw commit message file contents
      # @return [String] same length as +text+, checkable
      def sanitize(text)
        cutting = false
        text.to_s.lines.map do |line|
          if cutting || line.match?(SCISSORS) || line.start_with?("#")
            cutting = true if line.match?(SCISSORS)
            line.gsub(/[^\n]/, " ")
          else
            line
          end
        end.join
      end

      # Opt-in commit-message conventions. Original checks; enable with
      # `--commit-conventions`.
      #
      # @param text [String] raw commit message file contents
      # @return [Array<Finding>]
      def conventions(text)
        cleaned = sanitize(text)
        lines = cleaned.lines
        subject_index = lines.index { |line| !line.strip.empty? }
        return [] if subject_index.nil?

        subject = lines[subject_index].chomp
        offset = lines[0...subject_index].sum(&:length)
        findings = []
        if subject.length > MAX_SUBJECT_LENGTH
          findings << Finding.new(
            rule_id: "CM_SUBJECT_LENGTH",
            message: "Subject is #{subject.length} characters; keep it at #{MAX_SUBJECT_LENGTH} or fewer",
            line: subject_index + 1, offset: offset, length: subject.length
          )
        end
        if subject.end_with?(".")
          findings << Finding.new(
            rule_id: "CM_SUBJECT_PERIOD",
            message: "Subject ends with a period",
            line: subject_index + 1,
            offset: offset + subject.length - 1, length: 1
          )
        end
        first_word = subject[/\A[[:alpha:]']+/].to_s
        if non_imperative?(first_word)
          findings << Finding.new(
            rule_id: "CM_IMPERATIVE",
            message: "Use the imperative mood in the subject (for example 'Add ...', not 'Added ...')",
            line: subject_index + 1, offset: offset, length: first_word.length
          )
        end

        next_line = lines[subject_index + 1]
        if next_line && !next_line.strip.empty?
          next_offset = lines[0..subject_index].sum(&:length)
          findings << Finding.new(
            rule_id: "CM_BLANK_LINE",
            message: "Separate the subject from the body with a blank line",
            line: subject_index + 2, offset: next_offset, length: next_line.chomp.length
          )
        end
        findings
      end

      # True when the subject's first word is not an imperative verb.
      #
      # @param word [String]
      # @return [Boolean]
      def non_imperative?(word)
        w = word.to_s.downcase
        return false if w.empty? || ALLOWED_IMPERATIVE.include?(w)
        return true if COMMON_3SG.include?(w)
        return true if w.end_with?("ed") && w.length > 3
        return true if w.end_with?("ing") && w.length > 4

        false
      end
    end
  end
end
