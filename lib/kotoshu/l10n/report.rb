# frozen_string_literal: true

require "yeptris"

module Kotoshu
  module L10n
    # One localization QA run: the checked files (path -> segments), the
    # findings, and the JSON / SARIF / text renderings.
    #
    # JSON is keyed by file path and segment id:
    #   { "success": false, "findingCount": 1, "files": {
    #       "de.po": { "greeting": [ { "rule_id": "...", ... } ] } } }
    #
    # SARIF is 2.1.0 with one run, the rule descriptors in
    # tool.driver.rules, and each result located by artifactLocation uri,
    # startLine and logicalLocations/properties segmentId.
    class Report
      attr_reader :locale, :files, :findings

      # @param locale [String, nil] target locale of the run
      # @param files [Hash<String, Array<Segment>>] checked files
      # @param findings [Array<Finding>]
      def initialize(locale: nil, files: {}, findings: [])
        @locale = locale
        @files = files
        @findings = findings
      end

      # @return [Boolean] true when no findings were emitted
      def success?
        findings.empty?
      end

      # @return [Integer]
      def file_count
        files.size
      end

      # @return [Integer]
      def segment_count
        files.values.sum(&:length)
      end

      # @return [Integer]
      def finding_count
        findings.size
      end

      # Structured JSON payload.
      #
      # @return [Hash]
      def json_hash
        grouped = findings.group_by { |finding| [finding.file, finding.segment_id] }
        files_payload = files.each_with_object({}) do |(path, segments), out|
          out[path] = segments.each_with_object({}) do |segment, per_segment|
            next if per_segment.key?(segment.id)

            items = grouped[[path, segment.id]]
            next if items.nil? || items.empty?

            per_segment[segment.id] = items.map { |item| Finding.as_json(item) }
          end
        end
        {
          "success" => success?,
          "locale" => locale,
          "fileCount" => file_count,
          "segmentCount" => segment_count,
          "findingCount" => finding_count,
          "files" => files_payload
        }
      end

      # @return [String] pretty JSON
      def to_json(*_args)
        Yeptris::JSON.dump(json_hash, pretty: true)
      end

      # SARIF 2.1.0 document.
      #
      # @return [Hash]
      def sarif_hash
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
                  "rules" => Checks.sarif_rules
                }
              },
              "results" => findings.map { |finding| sarif_result(finding) }
            }
          ]
        }
      end

      # @return [String] pretty SARIF JSON
      def to_sarif
        Yeptris::JSON.dump(sarif_hash, pretty: true)
      end

      # Human-readable report.
      #
      # @return [String]
      def to_text
        return "No catalog files found." if files.empty?

        lines = files.map { |path, segments| text_section(path, segments) }
        lines << "#{file_count} #{plural(file_count, 'file')} checked, " \
                 "#{segment_count} segments, #{finding_count} #{plural(finding_count, 'finding')}"
        lines.join("\n")
      end

      private

      def text_section(path, segments)
        items = findings.select { |finding| finding.file == path }
        header = if items.empty?
                   "OK #{path} (#{segments.length} #{plural(segments.length, 'segment')}, no findings)"
                 else
                   "FAIL #{path} (#{segments.length} #{plural(segments.length, 'segment')}, " \
                     "#{items.length} #{plural(items.length, 'finding')})"
                 end
        lines = [header]
        items.each do |finding|
          rule = finding.rule_id.to_s.sub("kotoshu/l10n/", "")
          lines << "  #{finding.segment_id} (line #{finding.line}) [#{rule}] #{finding.message}"
        end
        lines.join("\n")
      end

      def plural(count, word)
        count == 1 ? word : "#{word}s"
      end

      def sarif_result(finding)
        properties = { "segmentId" => finding.segment_id, "locale" => finding.locale }.compact
        properties["details"] = finding.details if finding.details && !finding.details.empty?
        {
          "ruleId" => finding.rule_id,
          "level" => finding.severity == Finding::SEVERITY_ERROR ? "error" : "warning",
          "message" => { "text" => finding.message },
          "locations" => [
            {
              "physicalLocation" => {
                "artifactLocation" => { "uri" => finding.file.to_s },
                "region" => { "startLine" => finding.line || 1 }
              },
              "logicalLocations" => [
                { "name" => finding.segment_id.to_s, "kind" => "segment" }
              ]
            }
          ],
          "properties" => properties
        }
      end
    end
  end
end
