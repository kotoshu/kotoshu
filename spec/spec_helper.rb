# frozen_string_literal: true

require 'simplecov'
SimpleCov.start do
  add_filter '/spec/'
  add_filter '/examples/'
  # minimum_coverage 80 # TODO: Re-enable when coverage increases
end

require 'kotoshu'
require 'tmpdir'
require_relative 'spylls_test_helper'

# Hermetic personal dictionary (plan 105): Spellchecker#check consults
# ~/.config/kotoshu/personal.dic, so without a pin the suite would both
# depend on and mutate the developer's real personal dictionary. Specs
# that exercise the personal dictionary set KOTOSHU_PERSONAL_DIC
# themselves (around hooks); this default only isolates everything
# else. Per-process path, so parallel/sequential runs never share one.
ENV['KOTOSHU_PERSONAL_DIC'] ||= File.join(Dir.tmpdir, "kotoshu-spec-personal-#{Process.pid}.dic")

# Hermetic local learner (#532): like the personal dictionary above,
# keep any spec that enables personalization away from the developer's
# real ~/.config/kotoshu/personalization.json. Per-process path so
# parallel/sequential runs never share one.
ENV['KOTOSHU_PERSONALIZATION_PATH'] ||= File.join(Dir.tmpdir, "kotoshu-spec-personalization-#{Process.pid}.json")

# Load shared examples for foundation components
require_relative 'support/shared_examples' if File.exist?(File.expand_path(
                                                            'support/shared_examples.rb', __dir__
                                                          ))
require_relative 'support/language_fixtures' if File.exist?(File.expand_path(
                                                              'support/language_fixtures.rb', __dir__
                                                            ))

RSpec.configure do |config|
  # Include SpyllsTestHelper so its methods are available in all tests
  config.include SpyllsTestHelper

  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = '.rspec_status'

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end

  # Run specs in random order to surface order dependencies
  config.order = :random

  # Seed global randomizer in this process using the `--seed` option.
  # This allows you to rerun failed specs with the same seed
  Kernel.srand config.seed

  # Allow focusing on specific tests
  # config.filter_run_when_focusing = true

  # Run all tests when not focusing
  config.run_all_when_everything_filtered = true

  # Enable verifying doubled instance method names
  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
    mocks.verify_doubled_constant_names = true
  end

  # Skip network tests by default (they download dictionaries)
  # Run with: NETWORK_TESTS=1 bundle exec rspec
  config.filter_run_excluding :network unless ENV.fetch('NETWORK_TESTS', nil)

  # Skip slow tests by default (full-dictionary suggestion sweeps, etc.)
  # Run with: SLOW_TESTS=1 bundle exec rspec
  config.filter_run_excluding :slow unless ENV.fetch('SLOW_TESTS', nil)

  # Skip DeBERTa spm-asset tests by default (need offline-converted assets).
  config.filter_run_excluding :spm_assets unless ENV.fetch('SPM_ASSETS', nil)

  # Skip ONNX-dependent tests by default (need onnxruntime + cached model).
  # Run with: ONNX_TESTS=1 bundle exec rspec
  config.filter_run_excluding :onnx unless ENV.fetch('ONNX_TESTS', nil)
  # Skip CJK tests by default (need the jieba-derived zh dict built locally).
  config.filter_run_excluding :cjk unless ENV.fetch('CJK_TESTS', nil)
end
