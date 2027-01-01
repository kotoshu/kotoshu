# frozen_string_literal: true

require "spec_helper"
require "rake"
require "fileutils"
require "tmpdir"
require "kotoshu/tasks/rule_task"

# The Metanorma / Rake rule-pack hook (issue #524): runs a rule pack
# over AsciiDoc sources without a dictionary and fails the build on
# error-severity findings.
RSpec.describe Kotoshu::Tasks::RuleTask do
  around do |example|
    Dir.mktmpdir do |dir|
      @root = dir
      @app = Rake::Application.new
      Rake.application = @app
      example.run
      Rake.application = nil
    end
  end

  def write(relative, content)
    path = File.join(@root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def run_task(name)
    Rake::Task["kotoshu:#{name}"].invoke
    0
  rescue SystemExit => e
    e.status
  end

  def capture_output
    original = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original
  end

  it "defines kotoshu:rules and kotoshu:metanorma tasks" do
    described_class.new(:rules)
    described_class.new(:metanorma, default_profile: "iso")

    names = Rake::Task.tasks.map(&:to_s)
    expect(names).to include("kotoshu:rules", "kotoshu:metanorma")
  end

  it "collects AsciiDoc sources under the root by default" do
    write("sources/a.adoc", "= A\n")
    write("sources/b.asciidoc", "= B\n")
    write("sources/ignored.rb", "puts 1\n")

    task = described_class.new(:rules) { |t| t.root = @root }
    expect(task.target_files).to eq([
                                      File.join(@root, "sources", "a.adoc"),
                                      File.join(@root, "sources", "b.asciidoc")
                                    ])
  end

  it "fails the build on an error-severity finding and names the rule" do
    write("doc.adoc", "= Scope\n\nThe instrument must work.\n")
    Kotoshu::Tasks::MetanormaTask.new { |t| t.root = @root }

    output = capture_output { @status = run_task(:metanorma) }
    expect(@status).to eq(1)
    expect(output).to include("[ISO_SHALL_NOT_MUST]")
    expect(output).to include("1 file(s) checked, 1 rule finding(s)")
  end

  it "succeeds on a clean document" do
    write("doc.adoc", "= Scope\n\nThe instrument shall work.\n")
    Kotoshu::Tasks::MetanormaTask.new { |t| t.root = @root }

    output = capture_output { @status = run_task(:metanorma) }
    expect(@status).to eq(0)
    expect(output).to include("1 file(s) checked, 0 rule finding(s)")
  end

  it "skips code blocks and attributes when checking AsciiDoc prose" do
    text = <<~ADOC
      = Scope

      :attribute: value

      [source,ruby]
      ----
      The instrument must work.
      ----

      The instrument shall work.
    ADOC
    write("doc.adoc", text)
    Kotoshu::Tasks::MetanormaTask.new { |t| t.root = @root }

    output = capture_output { @status = run_task(:metanorma) }
    expect(@status).to eq(0)
    expect(output).not_to include("ISO_SHALL_NOT_MUST")
  end

  it "honors a custom profile and explicit files" do
    file = write("legal.adoc", "= Agreement\n\nThe buyer may not resell the goods.\n")
    described_class.new(:legal) do |t|
      t.profile = "legal"
      t.files = [file]
    end

    output = capture_output { @status = run_task(:legal) }
    expect(@status).to eq(1)
    expect(output).to include("[LEGAL_MAY_NOT]")
  end

  it "can be configured not to fail the build" do
    write("doc.adoc", "= Scope\n\nThe instrument must work.\n")
    Kotoshu::Tasks::MetanormaTask.new do |t|
      t.root = @root
      t.fail_on_error = false
    end

    capture_output { @status = run_task(:metanorma) }
    expect(@status).to eq(0)
  end
end
