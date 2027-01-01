# frozen_string_literal: true

require "spec_helper"
require "yeptris"
require "tmpdir"
require_relative "../../support/workflow_fixture"

RSpec.describe "kotoshu explain (issue #526)" do
  around do |example|
    with_workflow_home do |home|
      @home = home
      example.run
    end
  end

  it "runs on the fixture essay and prints counts matching the edits" do
    stdout, stderr, status = run_kotoshu("explain", WorkflowFixture::ESSAY, "--language", "en")
    expect(status.exitstatus).to eq(0), stderr
    expect(stdout).to include("Explain #{WorkflowFixture::ESSAY}: 10 edit(s)")
    expect(stdout).to include("Counts by class:")
    expect(stdout).to include("agreement       2")
    expect(stdout).to include("preposition     2")
    expect(stdout).to include("spelling        1")
    expect(stdout).to include("Class notes:")
    expect(stdout).to include("Vocabulary (Kelly frequency tiers):")
    expect(stdout).to include("teaching aid, not a graded rubric")
  end

  it "emits the documented JSON shape whose counts equal the edits" do
    stdout, stderr, status = run_kotoshu("explain", WorkflowFixture::ESSAY, "--language", "en",
                                         "--format", "json")
    expect(status.exitstatus).to eq(0), stderr
    payload = Yeptris::JSON.load(stdout)
    expect(payload["language"]).to eq("en")
    expect(payload["taxonomy_version"]).to eq("1")
    expect(payload["sources"]).to eq("grammar" => "rules", "spelling" => true)
    expect(payload["counts"].keys).to eq(Kotoshu::Explain::Taxonomy::CLASSES)
    expect(payload["counts"].values.sum).to eq(payload["edits"].size)
    expect(payload["edits"].first).to include(
      "start_offset", "end_offset", "line", "before", "after", "error_class", "source"
    )
    expect(payload["why"].keys).to match_array(payload["counts"].select { |_k, v| v.positive? }.keys)
    expect(payload["frequency"]["available"]).to be(true)
    expect(payload["frequency"]["tiers"]).to eq(%w[top_50 top_200 top_1000])
    expect(payload["frequency"]["document_band"]).to be_a(String)
  end

  it "reads text from stdin when no argument is given" do
    stdout, stderr, status = run_kotoshu("explain", "--language", "en", "--format", "json",
                                         stdin_data: "He go to school.\n")
    expect(status.exitstatus).to eq(0), stderr
    payload = Yeptris::JSON.load(stdout)
    expect(payload["counts"]["agreement"]).to eq(1)
    expect(payload["edits"].first["before"]).to eq("He go")
    expect(payload["edits"].first["after"]).to eq("goes")
  end

  it "accepts inline text" do
    stdout, _stderr, status = run_kotoshu("explain", "He go to school.", "--language", "en",
                                          "--format", "json")
    expect(status.exitstatus).to eq(0)
    payload = Yeptris::JSON.load(stdout)
    expect(payload["counts"]["agreement"]).to eq(1)
  end

  it "rejects sarif output for explain" do
    _stdout, stderr, status = run_kotoshu("explain", "Hello world.", "--language", "en",
                                          "--format", "sarif")
    expect(status.exitstatus).to eq(2)
    expect(stderr).to include("explain supports --format text or json")
  end

  it "is opt-in for the learner profile and persists across runs" do
    profile_path = File.join(@home, "config/kotoshu/learner-profile.json")

    _stdout, _stderr, status = run_kotoshu("explain", WorkflowFixture::ESSAY, "--language", "en")
    expect(status.exitstatus).to eq(0)
    expect(File).not_to exist(profile_path)

    _stdout, stderr, status = run_kotoshu(
      "explain", WorkflowFixture::ESSAY, "--language", "en", "--profile",
      env: { "KOTOSHU_LEARNER_PROFILE" => profile_path }
    )
    expect(status.exitstatus).to eq(0), stderr
    _stdout, _stderr, status = run_kotoshu(
      "explain", WorkflowFixture::ESSAY, "--language", "en", "--profile",
      env: { "KOTOSHU_LEARNER_PROFILE" => profile_path }
    )
    expect(status.exitstatus).to eq(0)
    expect(File).to exist(profile_path)

    exported = Yeptris::JSON.load(File.read(profile_path))
    expect(exported["version"]).to eq(1)
    expect(exported["records"].size).to eq(2)
    expect(exported["records"].last["counts"]["agreement"]).to eq(2)

    reloaded = Kotoshu::Explain::Profile.load_file(profile_path)
    expect(reloaded.records.size).to eq(2)
    expect(reloaded.class_totals["agreement"]).to eq(4)
    expect(reloaded.top_words(limit: 50).map(&:word)).to include("he go")
  end
end
