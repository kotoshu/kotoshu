# frozen_string_literal: true

require "spec_helper"
require "lutaml/model"

# The Ruby 4.1 lane guard: a prebuilt lutaml before 0.12.48 carries a
# Ruby 4.1 slice built against 4.1.0-preview1 (ABI 5), which segfaults on
# the 4.1.0 final runtime (kotoshu#405). The guard keeps lutaml on its
# pure-Ruby KV lane for that one combination so the slice never loads.
RSpec.describe Kotoshu::LutamlCompat do
  def broken?(ruby:, lutaml:, platform:)
    described_class.broken_slice?(ruby_version: ruby, lutaml_version: lutaml,
                                  lutaml_platform: platform)
  end

  describe ".broken_slice?" do
    it "flags a prebuilt lutaml before 0.12.48 on Ruby 4.1" do
      expect(broken?(ruby: "4.1.0", lutaml: "0.12.47", platform: "arm64-darwin")).to be(true)
      expect(broken?(ruby: "4.1.0", lutaml: "0.12.39", platform: "x86_64-linux")).to be(true)
    end

    it "flags the later Ruby 4.1 patch releases the same way" do
      expect(broken?(ruby: "4.1.2", lutaml: "0.12.47", platform: "x86_64-darwin")).to be(true)
    end

    it "leaves a source-built lutaml alone: it is compiled against the running Ruby" do
      expect(broken?(ruby: "4.1.0", lutaml: "0.12.47", platform: "ruby")).to be(false)
    end

    it "leaves lutaml 0.12.48 and later alone: those withhold the 4.1 slice" do
      expect(broken?(ruby: "4.1.0", lutaml: "0.12.48", platform: "arm64-darwin")).to be(false)
      expect(broken?(ruby: "4.1.0", lutaml: "0.13.0", platform: "arm64-darwin")).to be(false)
    end

    it "leaves Ruby before 4.1 alone" do
      expect(broken?(ruby: "4.0.7", lutaml: "0.12.47", platform: "arm64-darwin")).to be(false)
      expect(broken?(ruby: "3.4.11", lutaml: "0.12.47", platform: "arm64-darwin")).to be(false)
    end

    it "leaves an unknown platform alone" do
      expect(broken?(ruby: "4.1.0", lutaml: "0.12.47", platform: "")).to be(false)
    end
  end

  describe ".apply!" do
    let(:config) { Lutaml::Model::Config }

    it "reports the lane in effect without raising on this runtime" do
      expect(%i[auto ruby native]).to include(described_class.apply!)
    end

    it "is idempotent" do
      first = described_class.apply!

      expect(described_class.apply!).to eq(first)
    end

    it "leaves a lane the host chose explicitly alone" do
      original = config.native_kv_lane
      config.native_kv_lane = :native
      expect(described_class.apply!).to eq(:native)
    ensure
      config.native_kv_lane = original
    end
  end
end
