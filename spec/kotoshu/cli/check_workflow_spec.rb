# frozen_string_literal: true

require "spec_helper"
require "open3"
require "tmpdir"
require "fileutils"
require "yeptris"
require_relative "../../support/workflow_fixture"

RSpec.describe "kotoshu check developer workflow (issue #527)" do
  describe Kotoshu::Cli::GitDiff do
    it "parses multi-file -U0 hunks into new-file line sets" do
      patch = <<~PATCH
        diff --git a/doc.txt b/doc.txt
        --- a/doc.txt
        +++ b/doc.txt
        @@ -1,0 +2,2 @@
        +added one
        +added two
        @@ -10,2 +11,0 @@
        -removed
        -removed too
        diff --git a/new.md b/new.md
        new file mode 100644
        --- /dev/null
        +++ b/new.md
        @@ -0,0 +1,1 @@
        +new line
        diff --git a/gone.txt b/gone.txt
        --- a/gone.txt
        +++ /dev/null
        @@ -1,1 +0,0 @@
        -gone
      PATCH
      lines = described_class.parse_hunks(patch)
      expect(lines.keys).to match_array(%w[doc.txt new.md])
      expect(lines["doc.txt"].to_a.sort).to eq([2, 3])
      expect(lines["new.md"].to_a).to eq([1])
    end

    it "splits a revision range into two git revision arguments" do
      expect(described_class.range_args("HEAD")).to eq(["HEAD"])
      expect(described_class.range_args("HEAD~2:HEAD")).to eq(["HEAD~2", "HEAD"])
      expect(described_class.range_args("origin/main:HEAD")).to eq(["origin/main", "HEAD"])
    end
  end

  describe Kotoshu::Cli::CommitMessage do
    it "sanitizes comments and the scissors section without moving offsets" do
      raw = "Add thing\n\nBody wrold.\n# comment recieve\n# ------------------------ >8 ------------------------\ndiff +langauge\n"
      cleaned = described_class.sanitize(raw)
      expect(cleaned.length).to eq(raw.length)
      expect(cleaned).to include("Add thing")
      expect(cleaned).to include("Body wrold.")
      expect(cleaned).not_to include("recieve")
      expect(cleaned).not_to include("langauge")
      expect(cleaned.lines.length).to eq(raw.lines.length)
    end

    it "flags subject length over 72 characters" do
      subject = "Add " + ("documentation " * 6).strip
      expect(subject.length).to be > 72
      findings = described_class.conventions("#{subject}\n")
      expect(findings.map(&:rule_id)).to include("CM_SUBJECT_LENGTH")
    end

    it "flags a subject period and a non-imperative first word" do
      findings = described_class.conventions("Added a feature.\n")
      expect(findings.map(&:rule_id)).to include("CM_SUBJECT_PERIOD", "CM_IMPERATIVE")
    end

    it "flags a body that does not follow a blank line" do
      findings = described_class.conventions("Add a feature\nBody text.\n")
      expect(findings.map(&:rule_id)).to include("CM_BLANK_LINE")
    end

    it "accepts a clean imperative subject with a blank line before the body" do
      findings = described_class.conventions("Add workflow checks\n\nBody text here.\n")
      expect(findings).to eq([])
    end

    it "does not flag imperative -ed/-ing lookalikes" do
      expect(described_class.conventions("Need more tests\n").map(&:rule_id)).to eq([])
      expect(described_class.conventions("Bring the docs\n").map(&:rule_id)).to eq([])
    end
  end

  describe "CLI --diff, --staged and --commit-msg" do
    around do |example|
      with_workflow_home do |home|
        @home = home
        @repo = File.join(home, "repo")
        init_fixture_repo(@repo)
        File.write(File.join(@repo, "essay.txt"),
                   "Hello wrold here.\nThis line is clean.\nAnother recieve here.\n")
        File.write(File.join(@repo, "other.txt"), "Keep recieve unchanged.\n")
        git!(@repo, "add", "essay.txt", "other.txt")
        git!(@repo, "commit", "-qm", "Initial commit")
        File.write(File.join(@repo, "essay.txt"),
                   "Hello wrold here.\nThis line is clean with langauge.\nAnother recieve here.\n")
        example.run
      end
    end

    it "reports only errors on changed lines with --diff" do
      stdout, stderr, status = run_kotoshu("check", "--diff", "HEAD", "--language", "en", chdir: @repo)
      expect(status.exitstatus).to eq(1), stderr
      expect(stdout).to include("langauge")
      expect(stdout).not_to include("wrold")
      expect(stdout).not_to include("recieve")
    end

    it "emits the directory JSON shape for --diff --format json" do
      stdout, stderr, status = run_kotoshu("check", "--diff", "HEAD", "--language", "en",
                                           "--format", "json", chdir: @repo)
      expect(status.exitstatus).to eq(1), stderr
      payload = Yeptris::JSON.load(stdout)
      expect(payload["fileCount"]).to eq(1)
      expect(payload["errorCount"]).to eq(1)
      expect(payload["files"].first["errors"].map { |e| e["word"] }).to eq(["langauge"])
    end

    it "narrows --diff to explicit file targets and reports nothing for unchanged files" do
      stdout, _stderr, status = run_kotoshu("check", "--diff", "HEAD", "--language", "en",
                                            "other.txt", chdir: @repo)
      expect(status.exitstatus).to eq(0)
      expect(stdout).to include("No changed lines to check")

      stdout, _stderr, status = run_kotoshu("check", "--diff", "HEAD", "--language", "en",
                                            ".", chdir: @repo)
      expect(status.exitstatus).to eq(1)
      expect(stdout).to include("langauge")
    end

    it "checks only staged lines with --staged" do
      stdout, _stderr, status = run_kotoshu("check", "--staged", "--language", "en", chdir: @repo)
      expect(status.exitstatus).to eq(0)
      expect(stdout).to include("No changed lines to check")

      git!(@repo, "add", "essay.txt")
      stdout, _stderr, status = run_kotoshu("check", "--staged", "--language", "en", chdir: @repo)
      expect(status.exitstatus).to eq(1)
      expect(stdout).to include("langauge")
      expect(stdout).not_to include("wrold")
    end

    it "supports a REV1:REV2 commit range" do
      git!(@repo, "add", "essay.txt")
      git!(@repo, "commit", "-qm", "Second commit")
      stdout, stderr, status = run_kotoshu("check", "--diff", "HEAD~1:HEAD", "--language", "en",
                                           chdir: @repo)
      expect(status.exitstatus).to eq(1), stderr
      expect(stdout).to include("langauge")
    end

    it "reports rule-pack findings only on changed lines with --profile" do
      git!(@repo, "checkout", "--", "essay.txt")
      File.write(File.join(@repo, "essay.txt"),
                 "Hello wrold here.\nThis must be clean.\nAnother recieve here.\n")
      git!(@repo, "add", "essay.txt")
      git!(@repo, "commit", "-qm", "Add a rule violation")
      File.write(File.join(@repo, "essay.txt"),
                 "Hello wrold here.\nThis must be clean.\nAnother recieve here.\n" \
                 "The value must be set with langauge.\n")

      stdout, stderr, status = run_kotoshu("check", "--diff", "HEAD", "--language", "en",
                                           "--profile", "iso", chdir: @repo)
      expect(status.exitstatus).to eq(1), stderr
      expect(stdout).to include("ISO_SHALL_NOT_MUST")
      expect(stdout).to include("line 4")
      expect(stdout).not_to include("line 2")
      expect(stdout).not_to include("wrold")
      expect(stdout).not_to include("recieve")

      stdout, stderr, status = run_kotoshu("check", "--diff", "HEAD", "--language", "en",
                                           "--profile", "iso", "--format", "json", chdir: @repo)
      expect(status.exitstatus).to eq(1), stderr
      payload = Yeptris::JSON.load(stdout)
      expect(payload["ruleFindingCount"]).to eq(1)
      finding = payload["files"].first["ruleFindings"].first
      expect(finding["rule_id"]).to eq("ISO_SHALL_NOT_MUST")
      expect(finding["line"]).to eq(4)
    end

    it "rejects an invalid revision with a usage error" do
      _stdout, stderr, status = run_kotoshu("check", "--diff", "no-such-rev", "--language", "en",
                                            chdir: @repo)
      expect(status.exitstatus).to eq(2)
      expect(stderr).to match(/Error:/)
    end

    it "rejects --diff outside a git repository with a usage error" do
      outside = File.join(@home, "plain")
      FileUtils.mkdir_p(outside)
      File.write(File.join(outside, "doc.txt"), "Hello wrold.\n")
      _stdout, stderr, status = run_kotoshu("check", "--diff", "HEAD", "--language", "en",
                                            chdir: outside)
      expect(status.exitstatus).to eq(2)
      expect(stderr).to match(/not a git repository|Error:/)
    end

    it "rejects --diff and --staged together" do
      _stdout, stderr, status = run_kotoshu("check", "--diff", "HEAD", "--staged",
                                            "--language", "en", chdir: @repo)
      expect(status.exitstatus).to eq(2)
      expect(stderr).to include("use either --diff or --staged")
    end

    it "includes changed code files only with --code when no target is given" do
      git!(@repo, "checkout", "--", "essay.txt")
      File.write(File.join(@repo, "code.rb"), "def helloWorld; end\n")
      git!(@repo, "add", "code.rb")
      git!(@repo, "commit", "-qm", "Add code")
      File.write(File.join(@repo, "code.rb"), "def helloWrold; end\n")

      stdout, _stderr, status = run_kotoshu("check", "--diff", "HEAD", "--language", "en",
                                            chdir: @repo)
      expect(status.exitstatus).to eq(0)
      expect(stdout).to include("No changed lines to check")

      stdout, stderr, status = run_kotoshu("check", "--diff", "HEAD", "--code", "--language", "en",
                                           chdir: @repo)
      expect(status.exitstatus).to eq(1), stderr
      expect(stdout).to include("Wrold")
    end
  end

  describe "CLI --commit-msg" do
    around do |example|
      with_workflow_home do |home|
        @home = home
        example.run
      end
    end

    it "reports spelling errors in the message and ignores comments and the scissors section" do
      path = File.join(@home, "COMMIT_EDITMSG")
      File.write(path, <<~MSG)
        Add workflow checks

        This body line has langauge and stays.
        # Please enter the commit message for your changes.
        # ------------------------ >8 ------------------------
        +wrold recieve in the diff section
      MSG
      stdout, stderr, status = run_kotoshu("check", "--commit-msg", path, "--language", "en")
      expect(status.exitstatus).to eq(1), stderr
      expect(stdout).to include("FAIL")
      expect(stdout).to include("langauge")
      expect(stdout).not_to include("wrold")
      expect(stdout).not_to include("recieve")
    end

    it "emits JSON with the conventions block only when --commit-conventions is given" do
      path = File.join(@home, "COMMIT_EDITMSG")
      File.write(path, "Add workflow checks\n\nBody text here.\n")

      stdout, _stderr, status = run_kotoshu("check", "--commit-msg", path, "--language", "en",
                                            "--format", "json")
      expect(status.exitstatus).to eq(0)
      payload = Yeptris::JSON.load(stdout)
      expect(payload["errorCount"]).to eq(0)
      expect(payload).not_to have_key("conventions")

      File.write(path, "Added workflow checks\nBody text here.\n")
      stdout, _stderr, status = run_kotoshu("check", "--commit-msg", path, "--language", "en",
                                            "--format", "json", "--commit-conventions")
      expect(status.exitstatus).to eq(1)
      payload = Yeptris::JSON.load(stdout)
      expect(payload["errorCount"]).to eq(0)
      expect(payload["conventions"].map { |f| f["rule_id"] })
        .to include("CM_IMPERATIVE", "CM_BLANK_LINE")
    end

    it "prints convention findings in text mode" do
      path = File.join(@home, "COMMIT_EDITMSG")
      File.write(path, "Added workflow checks.\n")
      stdout, _stderr, status = run_kotoshu("check", "--commit-msg", path, "--language", "en",
                                            "--commit-conventions")
      expect(status.exitstatus).to eq(1)
      expect(stdout).to include("Commit message conventions:")
      expect(stdout).to include("CM_IMPERATIVE")
      expect(stdout).to include("CM_SUBJECT_PERIOD")
    end

    it "accepts a clean message with conventions enabled" do
      path = File.join(@home, "COMMIT_EDITMSG")
      File.write(path, "Add workflow checks\n\nBody text here.\n")
      stdout, _stderr, status = run_kotoshu("check", "--commit-msg", path, "--language", "en",
                                            "--commit-conventions")
      expect(status.exitstatus).to eq(0)
      expect(stdout).to include("Commit message conventions: OK")
    end

    it "rejects a missing commit-message file with a usage error" do
      _stdout, stderr, status = run_kotoshu("check", "--commit-msg", File.join(@home, "nope.txt"))
      expect(status.exitstatus).to eq(2)
      expect(stderr).to include("File not found")
    end
  end
end
