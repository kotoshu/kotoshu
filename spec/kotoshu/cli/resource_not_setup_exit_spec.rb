# frozen_string_literal: true

require "spec_helper"
require "open3"
require "tmpdir"
require "fileutils"

# Regression spec for issue #542: an unset language must exit 3 with an
# "Error:" line on stderr, never an uncaught exception and stack trace.
# Drives the real exe in an empty XDG home (no dictionaries or models
# cached) with non-TTY stdin, so AutoSetup declines without prompting.
RSpec.describe "kotoshu CLI unset-language exit status (#542)" do
  around do |example|
    Dir.mktmpdir do |dir|
      @home = dir
      @workdir = File.join(dir, "repo")
      FileUtils.mkdir_p(@workdir)
      File.write(File.join(@workdir, "doc.txt"), "helo\n")
      example.run
    end
  end

  def lib_dir
    File.expand_path("../../../lib", __dir__)
  end

  def exe_path
    File.expand_path("../../../exe/kotoshu", __dir__)
  end

  def run_cli(*args, stdin_data: "")
    env = {
      "XDG_CACHE_HOME" => File.join(@home, "cache"),
      "XDG_CONFIG_HOME" => File.join(@home, "config"),
      "XDG_DATA_HOME" => File.join(@home, "local"),
      "KOTOSHU_PERSONAL_DIC" => File.join(@home, "personal.dic"),
      "KOTOSHU_CACHE_PATH" => nil,
      "KOTOSHU_CONFIG_PATH" => nil,
      "KOTOSHU_DATA_PATH" => nil
    }
    stdout, stderr, status = Open3.capture3(
      env, Gem.ruby, "-I", lib_dir, exe_path, *args,
      stdin_data: stdin_data, chdir: @workdir
    )
    [stdout, stderr, status.exitstatus]
  end

  def expect_exit_3(stderr, code)
    expect(code).to eq(3)
    expect(stderr).to start_with("Error: ")
    expect(stderr).to include("not set up")
    expect(stderr).not_to include("ResourceUnavailable")
    expect(stderr).not_to match(/\.rb:\d+:in /)
    expect(stderr).not_to include("from ")
  end

  it "exits 3 for an unset language on stdin" do
    stdout, stderr, code = run_cli("check", "--language", "zz", "--format", "json",
                                   stdin_data: "helo\n")

    expect_exit_3(stderr, code)
    expect(stdout).to eq("")
  end

  it "exits 3 for an unset language on a file" do
    stdout, stderr, code = run_cli("check", "doc.txt", "--language", "de", "--format", "json")

    expect_exit_3(stderr, code)
    expect(stderr).to include("Language 'de' is not set up")
    expect(stdout).to eq("")
  end

  it "exits 3 for an unset language in directory mode" do
    stdout, stderr, code = run_cli("check", ".", "--language", "zz", "--format", "json")

    expect_exit_3(stderr, code)
    expect(stderr).to include("Language 'zz' is not set up")
    expect(stdout).to eq("")
  end

  it "exits 3 for the grammar subcommand without a cached model" do
    stdout, stderr, code = run_cli("grammar", "correct", "--language", "zz", "He go.")

    expect(code).to eq(3)
    expect(stderr).to start_with("Error: ")
    expect(stderr).to include("no grammar model for zz")
    expect(stderr).not_to match(/\.rb:\d+:in /)
    expect(stdout).to eq("")
  end
end
