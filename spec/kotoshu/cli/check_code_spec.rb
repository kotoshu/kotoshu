# frozen_string_literal: true

require "spec_helper"
require "open3"
require "tmpdir"

# `kotoshu check --code` end to end: the identifier parts are checked
# one by one, and the plain mode still sees the whole identifier as a
# single word. Drives the real exe in a temp XDG home like the other
# CLI specs.
RSpec.describe "kotoshu check --code", :network do
  let(:ruby) { Gem.ruby }
  let(:exe) { File.expand_path("exe/kotoshu", Dir.pwd) }

  around do |ex|
    Dir.mktmpdir do |dir|
      ENV["XDG_CACHE_HOME"] = "#{dir}/cache"
      ENV["XDG_CONFIG_HOME"] = "#{dir}/config"
      ENV["XDG_DATA_HOME"] = "#{dir}/local"
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker
      Kotoshu.setup(:en, want: %i[spelling])
      @temp_file = File.join(dir, "input.rb")
      File.write(@temp_file, "helloWroldWorld = 1\n")
      ex.run
    end
  end

  def run_cli(*args)
    env = {
      "XDG_CACHE_HOME" => ENV.fetch("XDG_CACHE_HOME"),
      "XDG_CONFIG_HOME" => ENV.fetch("XDG_CONFIG_HOME"),
      "XDG_DATA_HOME" => ENV.fetch("XDG_DATA_HOME")
    }
    stdout, status = Open3.capture2e(env, ruby, "-S", "bundle", "exec", exe, "check", *args)
    [stdout, status]
  end

  it "reports the misspelled identifier part with --code" do
    output, status = run_cli("--code", "--language", "en", @temp_file)

    expect(output).to include("Wrold")
    expect(output).not_to include("helloWroldWorld")
    expect(status.exitstatus).to eq(1)
  end

  it "still reports the whole identifier without the flag" do
    output, status = run_cli("--language", "en", @temp_file)

    expect(output).to include("helloWroldWorld")
    expect(status.exitstatus).to eq(1)
  end
end
