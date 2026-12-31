# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require "kotoshu/grammar"

RSpec.describe Kotoshu::Grammar::ModelStore do
  let(:tmpdir) { Dir.mktmpdir("kotoshu-grammar-store") }

  let(:tree) do
    [
      { "path" => "gec-tagger.int8.onnx" },
      { "path" => "labels.json" },
      { "path" => "pieces.json" },
      { "path" => "charsmap.json" },
      { "path" => "serving.json" },
      { "path" => "README.md" }
    ]
  end

  around do |example|
    old = ENV.fetch("KOTOSHU_CACHE_PATH", nil)
    ENV["KOTOSHU_CACHE_PATH"] = tmpdir
    example.run
  ensure
    old.nil? ? ENV.delete("KOTOSHU_CACHE_PATH") : ENV["KOTOSHU_CACHE_PATH"] = old
  end

  after { FileUtils.rm_rf(tmpdir) }

  def fake_getter(tree = self.tree)
    calls = []
    getter = lambda do |url|
      calls << url
      if url.end_with?("/tree/main")
        JSON.generate(tree)
      else
        "content of #{url.split('/').last}"
      end
    end
    [getter, calls]
  end

  describe ".repo_for" do
    it "maps the language codes to the shipped repositories" do
      expect(described_class.repo_for("en")).to eq("kotoshu/grammar-en")
      expect(described_class.repo_for("FR")).to eq("kotoshu/grammar-fr")
      expect(described_class.repo_for("zh-hans")).to eq("kotoshu/grammar-cjk")
    end

    it "raises FetchError for a language without a grammar model" do
      expect { described_class.repo_for("xx") }
        .to raise_error(described_class::FetchError, /no grammar model repository/)
    end
  end

  describe ".fetch" do
    it "downloads only the loadable files into the gem cache directory" do
      getter, calls = fake_getter
      result = described_class.fetch("fr", getter: getter)
      dir = File.join(tmpdir, "grammar", "fr")
      expect(result[:dir]).to eq(dir)
      expect(result[:repo]).to eq("kotoshu/grammar-fr")
      expect(result[:files]).to eq(%w[gec-tagger.int8.onnx labels.json pieces.json charsmap.json serving.json])
      expect(result[:written]).to eq(result[:files])
      expect(File.read(File.join(dir, "labels.json"))).to eq("content of labels.json")
      expect(File.exist?(File.join(dir, "README.md"))).to be(false)
      expect(calls.first).to eq("https://huggingface.co/api/models/kotoshu/grammar-fr/tree/main")
    end

    it "skips files already present unless force is set" do
      getter, = fake_getter
      described_class.fetch("fr", getter: getter)
      getter2, = fake_getter
      expect(described_class.fetch("fr", getter: getter2)[:written]).to eq([])
      expect(described_class.fetch("fr", force: true, getter: getter2)[:written].length).to eq(5)
    end

    it "refuses a repository that is not a grammar model" do
      getter, = fake_getter([{ "path" => "README.md" }])
      expect { described_class.fetch("fr", getter: getter) }
        .to raise_error(described_class::FetchError, /not a grammar model/)
    end
  end
end
