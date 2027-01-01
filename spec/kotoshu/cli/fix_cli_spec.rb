# frozen_string_literal: true

require "spec_helper"
require "yeptris"
require "tmpdir"
require "fileutils"
require_relative "../../support/workflow_fixture"

RSpec.describe "kotoshu fix (issue #527)" do
  around do |example|
    with_workflow_home do |home|
      @home = home
      @doc = File.join(home, "doc.txt")
      example.run
    end
  end

  it "leaves clean text byte-identical" do
    clean = "Hello world. This is a clean sentence.\n"
    File.binwrite(@doc, clean)
    _stdout, stderr, status = run_kotoshu("fix", "--language", "en", @doc)
    expect(status.exitstatus).to eq(0), stderr
    expect(File.binread(@doc)).to eq(clean.b)
  end

  it "writes fixes in place and reports each one" do
    File.write(@doc, "We accomodate recieve.\n")
    stdout, stderr, status = run_kotoshu("fix", "--language", "en", @doc)
    expect(status.exitstatus).to eq(0), stderr
    expect(File.read(@doc)).to eq("We accommodate receive.\n")
    expect(stdout).to include("line 1: 'accomodate' -> 'accommodate'")
    expect(stdout).to include("Applied 2 fixes in 1 file(s)")
  end

  it "does not write with --dry-run" do
    original = "We recieve the langauge.\n"
    File.write(@doc, original)
    stdout, _stderr, status = run_kotoshu("fix", "--dry-run", "--language", "en", @doc)
    expect(status.exitstatus).to eq(0)
    expect(File.read(@doc)).to eq(original)
    expect(stdout).to include("Dry run: 2 fixes proposed")
    expect(stdout).to include("'recieve' -> 'receive'")
  end

  it "prints a unified diff and does not write with --diff" do
    original = "We recieve the langauge.\n"
    File.write(@doc, original)
    stdout, _stderr, status = run_kotoshu("fix", "--diff", "--language", "en", @doc)
    expect(status.exitstatus).to eq(0)
    expect(File.read(@doc)).to eq(original)
    expect(stdout).to include("--- a/#{@doc}")
    expect(stdout).to include("+++ b/#{@doc}")
    expect(stdout).to include("-#{original.chomp}")
    expect(stdout).to include("+We receive the language.")
  end

  it "emits a structured JSON patch" do
    File.write(@doc, "We recieve the langauge.\n")
    stdout, stderr, status = run_kotoshu("fix", "--dry-run", "--language", "en",
                                         "--format", "json", @doc)
    expect(status.exitstatus).to eq(0), stderr
    payload = Yeptris::JSON.load(stdout)
    expect(payload["dryRun"]).to be(true)
    expect(payload["appliedCount"]).to eq(2)
    expect(payload["skippedCount"]).to eq(0)
    file = payload["files"].first
    expect(file["path"]).to eq(@doc)
    expect(file["changed"]).to be(true)
    expect(file["written"]).to be(false)
    expect(file["edits"].map { |e| [e["before"], e["after"], e["kind"], e["confidence"]] })
      .to eq([["recieve", "receive", "spelling", 0.95],
              ["langauge", "language", "spelling", 0.95]])
    expect(file["diff"]).to include("-We recieve the langauge.")
  end

  it "honours --threshold and reports skipped suggestions" do
    original = "We recieve it.\n"
    File.write(@doc, original)
    stdout, _stderr, status = run_kotoshu("fix", "--dry-run", "--threshold", "0.99",
                                          "--language", "en", "--format", "json", @doc)
    expect(status.exitstatus).to eq(0)
    payload = Yeptris::JSON.load(stdout)
    expect(payload["appliedCount"]).to eq(0)
    expect(payload["skippedCount"]).to eq(1)
    skip = payload["files"].first["skipped"].first
    expect(skip["reason"]).to eq("below_threshold")
    expect(skip["before"]).to eq("recieve")
    expect(skip["suggestion"]).to eq("receive")
    expect(File.read(@doc)).to eq(original)
  end

  it "never touches a personal-dictionary word" do
    personal = ENV.fetch("KOTOSHU_PERSONAL_DIC")
    FileUtils.mkdir_p(File.dirname(personal))
    File.write(personal, "recieve\n")
    File.write(@doc, "We recieve the langauge.\n")
    _stdout, stderr, status = run_kotoshu("fix", "--language", "en", @doc)
    expect(status.exitstatus).to eq(0), stderr
    expect(File.read(@doc)).to eq("We recieve the language.\n")
  end

  it "processes directory targets with the text-extension walker" do
    dir = File.join(@home, "prose")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "a.txt"), "We recieve it.\n")
    File.write(File.join(dir, "b.bin"), "We recieve it.\n")
    _stdout, stderr, status = run_kotoshu("fix", "--language", "en", dir)
    expect(status.exitstatus).to eq(0), stderr
    expect(File.read(File.join(dir, "a.txt"))).to eq("We receive it.\n")
    expect(File.read(File.join(dir, "b.bin"))).to eq("We recieve it.\n")
  end

  it "requires the cached grammar model for --grammar" do
    File.write(@doc, "He have a book.\n")
    stdout, stderr, status = run_kotoshu("fix", "--grammar", "--language", "en", @doc)
    expect(status.exitstatus).to eq(3)
    expect(stdout + stderr).to include("no grammar model")
    expect(File.read(@doc)).to eq("He have a book.\n")
  end

  it "requires a target" do
    _stdout, stderr, status = run_kotoshu("fix", "--language", "en")
    expect(status.exitstatus).to eq(2)
    expect(stderr).to include("fix needs at least one file or directory")
  end
end
