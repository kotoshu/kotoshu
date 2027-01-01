# frozen_string_literal: true

require "open3"
require "fileutils"
require "tmpdir"

# Shared helpers for the developer-workflow (#527) and explainable-edits
# (#526) specs: an isolated XDG home seeded from the fixture Hunspell
# dictionary, a subprocess CLI runner, and a git fixture-repo helper.
module WorkflowFixture
  FIXTURES = File.expand_path("../fixtures", __dir__)
  DICT_AFF = File.join(FIXTURES, "dictionaries/hunspell/workflow.aff")
  DICT_DIC = File.join(FIXTURES, "dictionaries/hunspell/workflow.dic")
  ESSAY = File.join(FIXTURES, "explain/essay.txt")
  LIB = File.expand_path("../../lib", __dir__)
  EXE = File.expand_path("../../exe/kotoshu", __dir__)

  ENV_KEYS = %w[
    XDG_CACHE_HOME XDG_CONFIG_HOME XDG_DATA_HOME
    KOTOSHU_PERSONAL_DIC KOTOSHU_LEARNER_PROFILE
  ].freeze

  # Run the block with an isolated XDG home and the fixture en
  # dictionary set up; restores the environment afterwards.
  def with_workflow_home
    saved = ENV_KEYS.to_h { |key| [key, ENV.fetch(key, nil)] }
    Dir.mktmpdir do |dir|
      ENV["XDG_CACHE_HOME"] = File.join(dir, "cache")
      ENV["XDG_CONFIG_HOME"] = File.join(dir, "config")
      ENV["XDG_DATA_HOME"] = File.join(dir, "local")
      ENV["KOTOSHU_PERSONAL_DIC"] = File.join(dir, "config/kotoshu/personal.dic")
      ENV.delete("KOTOSHU_LEARNER_PROFILE")
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker
      Kotoshu.setup(:en, aff: DICT_AFF, dic: DICT_DIC)
      yield dir
    ensure
      restore_env(saved)
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker
    end
  end

  def restore_env(saved)
    saved.each do |key, value|
      value.nil? ? ENV.delete(key) : ENV[key] = value
    end
  end

  # Run the real executable in a subprocess against the isolated home.
  #
  # @return [Array(String, String, Process::Status)] stdout, stderr, status
  def run_kotoshu(*args, env: {}, chdir: nil, stdin_data: nil)
    full_env = ENV_KEYS.each_with_object({}) do |key, out|
      value = ENV.fetch(key, nil)
      out[key] = value unless value.nil?
    end
    full_env.merge!(env)
    options = {}
    options[:chdir] = chdir if chdir
    options[:stdin_data] = stdin_data unless stdin_data.nil?
    Open3.capture3(full_env, Gem.ruby, "-I", LIB, EXE, *args, **options)
  end

  # Run the block with ENV overrides, restoring after.
  def with_env(overrides)
    saved = overrides.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    overrides.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    restore_env(saved)
  end

  # Run git with a deterministic identity; raises on failure.
  def git!(repo, *args)
    env = {
      "GIT_AUTHOR_NAME" => "Fixture Author",
      "GIT_AUTHOR_EMAIL" => "fixture@example.com",
      "GIT_COMMITTER_NAME" => "Fixture Author",
      "GIT_COMMITTER_EMAIL" => "fixture@example.com"
    }
    stdout, stderr, status = Open3.capture3(env, "git", "-C", repo, *args)
    raise "git #{args.join(' ')} failed: #{stderr}" unless status.success?

    stdout
  end

  # Create a git repository with an initial commit.
  def init_fixture_repo(repo)
    FileUtils.mkdir_p(repo)
    git!(repo, "init", "-q")
    git!(repo, "config", "user.name", "Fixture Author")
    git!(repo, "config", "user.email", "fixture@example.com")
    git!(repo, "checkout", "-q", "-b", "main")
  end
end

RSpec.configure do |config|
  config.include WorkflowFixture
end
