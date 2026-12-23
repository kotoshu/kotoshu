# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "digest"
require "yeptris"

# The Typo::Engine resolve path (plan 131): cache-only, two-stage —
# nothing downloads, every absent link is a nil, and the armed case
# needs BOTH the native extension and parseable cached artifacts.
RSpec.describe Kotoshu::Typo::Engine do
  let(:temp_dir) { Dir.mktmpdir("kotoshu-typo-for") }
  let(:configuration) do
    config = Kotoshu::Configuration.new
    config.cache_path = temp_dir
    config
  end

  def seed_typo_pair(bytes: "fake-typo-biencoder-bytes" * 64)
    dir = File.join(temp_dir, "models", "typo")
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "typo.biencoder.onnx"), bytes)
    File.binwrite(File.join(dir, "typo.biencoder.vocab.json"), "{}")
    File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                  {
                                                    "file" => "typo.biencoder.onnx", "vocab_file" => "typo.biencoder.vocab.json",
                                                    "checksum" => Digest::SHA256.hexdigest(bytes),
                                                    "registry_id" => "kotoshu://models/typo/typo-biencoder",
                                                    "url" => "fixture", "cached_at" => Time.now.utc.iso8601
                                                  },
                                                  pretty: true
                                                ))
  end

  def seed_full_tier
    dir = File.join(temp_dir, "en", "models", "onnx")
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "fasttext.en.onnx"), "fake-full-tier")
    File.binwrite(File.join(dir, "fasttext.en.vocab.json"), "{}")
    File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                  {
                                                    "file" => "fasttext.en.onnx", "vocab_file" => "fasttext.en.vocab.json",
                                                    "checksum" => Digest::SHA256.hexdigest("fake-full-tier"),
                                                    "url" => "fixture", "cached_at" => Time.now.utc.iso8601
                                                  },
                                                  pretty: true
                                                ))
  end

  after { FileUtils.rm_rf(temp_dir) if File.exist?(temp_dir) }

  it "is nil when nothing is cached" do
    expect(described_class.for("en", configuration: configuration)).to be_nil
  end

  it "is nil when only the typo pair is cached (the tier is absent)" do
    seed_typo_pair
    expect(described_class.for("en", configuration: configuration)).to be_nil
  end

  it "is nil when the tier lacks its vocab sibling" do
    seed_typo_pair
    seed_full_tier
    File.delete(File.join(temp_dir, "en", "models", "onnx", "fasttext.en.vocab.json"))
    expect(described_class.for("en", configuration: configuration)).to be_nil
  end

  it "degrades to nil on unparseable artifacts (never raises)" do
    seed_typo_pair
    seed_full_tier
    # Both pairs cached but the bytes are fixtures: either the native
    # extension is absent (nil at the guard) or TypoModel.parse fails
    # (nil at the rescue) — both the silent-degrade contract.
    expect(described_class.for("en", configuration: configuration)).to be_nil
  end

  # The fully-armed path needs the native extension AND real
  # artifacts; it runs wherever both exist (the plan-131 verification
  # machine sets KOTOSHU_TYPO_E2E to "onnx,vocab,tier_onnx,tier_vocab"
  # paths) and skips otherwise.
  describe ".for armed" do
    let(:paths) { ENV["KOTOSHU_TYPO_E2E"].to_s.split(",") }

    it "arms and answers a rescored slate" do
      skip "needs the native typo surface + KOTOSHU_TYPO_E2E paths" unless
        defined?(Kotoshu::Native::TypoModel) && paths.size == 4

      onnx, vocab, tier_onnx, tier_vocab = paths
      dir = File.join(temp_dir, "models", "typo")
      FileUtils.mkdir_p(dir)
      FileUtils.cp(onnx, File.join(dir, "typo.biencoder.onnx"))
      FileUtils.cp(vocab, File.join(dir, "typo.biencoder.vocab.json"))
      File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                    {
                                                      "file" => "typo.biencoder.onnx", "vocab_file" => "typo.biencoder.vocab.json",
                                                      "checksum" => Digest::SHA256.file(onnx).hexdigest,
                                                      "registry_id" => "kotoshu://models/typo/typo-biencoder",
                                                      "url" => "fixture", "cached_at" => Time.now.utc.iso8601
                                                    },
                                                    pretty: true
                                                  ))
      tdir = File.join(temp_dir, "en", "models", "onnx")
      FileUtils.mkdir_p(tdir)
      FileUtils.cp(tier_onnx, File.join(tdir, "fasttext.en.onnx"))
      FileUtils.cp(tier_vocab, File.join(tdir, "fasttext.en.vocab.json"))
      File.write(File.join(tdir, "metadata.json"), Yeptris::JSON.dump(
                                                     {
                                                       "file" => "fasttext.en.onnx", "vocab_file" => "fasttext.en.vocab.json",
                                                       "checksum" => Digest::SHA256.file(tier_onnx).hexdigest,
                                                       "url" => "fixture", "cached_at" => Time.now.utc.iso8601
                                                     },
                                                     pretty: true
                                                   ))

      engine = described_class.for("en", configuration: configuration)
      expect(engine).not_to be_nil
      expect(engine.armed_via).to eq(:derived) # no matrix seeded → derive
      rows = engine.suggest("definately", max_suggestions: 5)
      expect(rows).not_to be_empty
      expect(rows.map(&:source).uniq).to eq(%w[typo_retrieval])
    end

    it "arms via the matrix when a KTM1 artifact is cached" do
      skip "needs the native typo surface + KOTOSHU_TYPO_E2E paths" unless
        defined?(Kotoshu::Native::TypoModel) &&
          Kotoshu::Native::TypoEngine.respond_to?(:matrix) &&
          paths.size == 4

      matrix = ENV["KOTOSHU_TYPO_MATRIX"].to_s
      skip "needs KOTOSHU_TYPO_MATRIX pointing at a .ktm1" unless File.file?(matrix)

      onnx, vocab, tier_onnx, tier_vocab = paths
      dir = File.join(temp_dir, "models", "typo")
      FileUtils.mkdir_p(dir)
      FileUtils.cp(onnx, File.join(dir, "typo.biencoder.onnx"))
      FileUtils.cp(vocab, File.join(dir, "typo.biencoder.vocab.json"))
      File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                    {
                                                      "file" => "typo.biencoder.onnx", "vocab_file" => "typo.biencoder.vocab.json",
                                                      "checksum" => Digest::SHA256.file(onnx).hexdigest,
                                                      "registry_id" => "kotoshu://models/typo/typo-biencoder",
                                                      "url" => "fixture", "cached_at" => Time.now.utc.iso8601
                                                    },
                                                    pretty: true
                                                  ))
      tdir = File.join(temp_dir, "en", "models", "onnx")
      FileUtils.mkdir_p(tdir)
      FileUtils.cp(tier_onnx, File.join(tdir, "fasttext.en.onnx"))
      FileUtils.cp(tier_vocab, File.join(tdir, "fasttext.en.vocab.json"))
      File.write(File.join(tdir, "metadata.json"), Yeptris::JSON.dump(
                                                     {
                                                       "file" => "fasttext.en.onnx", "vocab_file" => "fasttext.en.vocab.json",
                                                       "checksum" => Digest::SHA256.file(tier_onnx).hexdigest,
                                                       "url" => "fixture", "cached_at" => Time.now.utc.iso8601
                                                     },
                                                     pretty: true
                                                   ))
      # Seed the matrix + a matching registry entry so load_cached_typo_matrix resolves.
      mdir = File.join(temp_dir, "en", "models", "typo-matrix")
      FileUtils.mkdir_p(mdir)
      FileUtils.cp(matrix, File.join(mdir, "typo.matrix.en.ktm1"))
      sha = Digest::SHA256.file(matrix).hexdigest
      payload = Yeptris::JSON.dump(
        {
          "spec" => "kotoshu.resources/v1", "registry_version" => 2,
          "release_tag" => "v1.7.0",
          "resources" => {
            "kotoshu://models/en/typo-matrix" => {
              "type" => "model", "language" => "en",
              "tier" => { "name" => "typo-matrix", "dims" => 256,
                          "vocab_size" => 100_000, "quantization" => "int8-per-row" },
              "version" => "1.7.0",
              "urls" => { "primary" => nil,
                          "mirror" => "https://media.example/main/models/en/typo.matrix.en.ktm1" },
              "vocab_url" => nil, "sha256" => sha, "size_bytes" => File.size(matrix),
              "license" => "CC-BY-SA-3.0", "min_engine_version" => "1.1",
              "eval_ref" => nil
            }
          }
        },
        pretty: true
      )
      rdir = File.join(temp_dir, "registry")
      FileUtils.mkdir_p(rdir)
      File.binwrite(File.join(rdir, "registry.json"), payload)
      File.write(File.join(rdir, "metadata.json"), Yeptris::JSON.dump(
                                                     {
                                                       "url" => "fixture", "sha256" => Digest::SHA256.hexdigest(payload),
                                                       "cached_at" => Time.now.utc.iso8601
                                                     },
                                                     pretty: true
                                                   ))

      engine = described_class.for("en", configuration: configuration)
      expect(engine).not_to be_nil
      expect(engine.armed_via).to eq(:matrix)
      rows = engine.suggest("recieve", max_suggestions: 3)
      expect(rows).not_to be_empty
    end
  end
end
