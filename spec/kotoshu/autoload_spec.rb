# frozen_string_literal: true

require "spec_helper"

# Guard: every `autoload` target declared under lib/ must resolve to a
# file inside the gem. A missing target compiles and passes tests (the
# constant is never touched) but raises LoadError in a released gem the
# moment a consumer reaches that code path (issue #467: SpmBpe and
# ZhSegmenter were autoloaded from grammar.rb while their files lived
# only as untracked working-tree files).
RSpec.describe "autoload targets" do
  it "every autoload under lib/ resolves to an existing file" do
    lib = File.expand_path("../../lib", __dir__)
    missing = Dir.glob(File.join(lib, "**", "*.rb")).flat_map do |file|
      File.read(file).scan(/^\s*autoload\s+:(\w+),\s*"([^"]+)"/).filter_map do |const, path|
        next if File.exist?(File.join(lib, "#{path}.rb"))

        "#{file.delete_prefix("#{lib}/")}: #{const} -> lib/#{path}.rb"
      end
    end

    expect(missing).to eq([])
  end
end
