# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/local_http_server"
require "fileutils"
require "tmpdir"
require "digest"
require "yeptris"

# Plan 131: the typo bi-encoder pair in ModelCache — resolved through
# the models registry exactly like the LID pair, plus the cache-only
# tier resolver the Typo::Engine resolve path uses (fixture-driven, no
# network, no doubles; the same style as model_cache_lid_spec.rb).
RSpec.describe Kotoshu::Cache::ModelCache do
  let(:temp_dir) { Dir.mktmpdir("kotoshu-model-typo") }
  let(:unreachable_registry) { Kotoshu::SourceRegistry.new(base_url: "http://127.0.0.1:9") }
  let(:audit_log) { Kotoshu::Integrity::AuditLog.new(path: File.join(temp_dir, "audit.log")) }
  let(:cache) do
    described_class.new(cache_path: temp_dir,
                        cache_ttl: 3600,
                        source_registry: unreachable_registry,
                        audit_log: audit_log)
  end

  let(:onnx_bytes) { ("fake-typo-biencoder-bytes" * 64).dup }
  let(:vocab_bytes) { '{"!": 1, "a": 2}'.dup }

  def seed_typo_cache
    dir = File.join(temp_dir, described_class::TYPO_DIRECTORY)
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "typo.biencoder.onnx"), onnx_bytes)
    File.binwrite(File.join(dir, "typo.biencoder.vocab.json"), vocab_bytes)
    File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                  {
                                                    "file" => "typo.biencoder.onnx", "vocab_file" => "typo.biencoder.vocab.json",
                                                    "checksum" => Digest::SHA256.hexdigest(onnx_bytes),
                                                    "registry_id" => described_class::TYPO_REGISTRY_ID,
                                                    "url" => "fixture", "cached_at" => Time.now.utc.iso8601
                                                  },
                                                  pretty: true
                                                ))
    dir
  end

  def seed_full_tier_cache(vocab: true)
    # :full maps to the untiered "{lang}:onnx" layout (the tier
    # resource id keeps full legacy-untiered)
    dir = File.join(temp_dir, "en", "models", "onnx")
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "fasttext.en.onnx"), "fake-full-tier")
    File.binwrite(File.join(dir, "fasttext.en.vocab.json"), "{}") if vocab
    File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                  {
                                                    "file" => "fasttext.en.onnx",
                                                    "vocab_file" => vocab ? "fasttext.en.vocab.json" : nil,
                                                    "checksum" => Digest::SHA256.hexdigest("fake-full-tier"),
                                                    "url" => "fixture", "cached_at" => Time.now.utc.iso8601
                                                  },
                                                  pretty: true
                                                ))
    dir
  end

  after { FileUtils.rm_rf(temp_dir) if File.exist?(temp_dir) }

  describe "typo constants" do
    it "addresses the registry resource under the models root" do
      expect(described_class::TYPO_REGISTRY_ID).to eq("kotoshu://models/typo/typo-biencoder")
      expect(described_class::TYPO_DIRECTORY).to eq(File.join("models", "typo"))
    end
  end

  describe "#load_cached_typo_biencoder / #typo_biencoder_cached?" do
    it "answers nil / false when nothing is cached" do
      expect(cache.load_cached_typo_biencoder).to be_nil
      expect(cache.typo_biencoder_cached?).to be false
    end

    it "resolves the pair from the cache with metadata" do
      dir = seed_typo_cache
      pair = cache.load_cached_typo_biencoder
      expect(pair[:onnx_path]).to eq(File.join(dir, "typo.biencoder.onnx"))
      expect(pair[:vocab_path]).to eq(File.join(dir, "typo.biencoder.vocab.json"))
      expect(pair[:metadata]["registry_id"]).to eq("kotoshu://models/typo/typo-biencoder")
      expect(cache.typo_biencoder_cached?).to be true
    end

    it "answers nil when the vocab sidecar is missing" do
      dir = seed_typo_cache
      File.delete(File.join(dir, "typo.biencoder.vocab.json"))
      expect(cache.load_cached_typo_biencoder).to be_nil
    end

    it "raises IntegrityError when the cached onnx fails its checksum" do
      dir = seed_typo_cache
      File.binwrite(File.join(dir, "typo.biencoder.onnx"), "tampered" + onnx_bytes)
      expect { cache.load_cached_typo_biencoder }
        .to raise_error(Kotoshu::IntegrityError, /kotoshu:\/\/models\/typo\/typo-biencoder/)
    end
  end

  describe "#download_typo_biencoder" do
    def seed_registry_with_empty_resources
      seed_registry_contents(
        Yeptris::JSON.dump({ "spec" => "kotoshu.resources/v1",
                             "registry_version" => 1, "release_tag" => "v1.6.0",
                             "resources" => {} }, pretty: true)
      )
    end

    def seed_registry(vocab_url)
      payload = Yeptris::JSON.dump(
        {
          "spec" => "kotoshu.resources/v1",
          "registry_version" => 1,
          "release_tag" => "v1.6.0",
          "resources" => {
            "kotoshu://models/typo/typo-biencoder" => {
              "type" => "model", "language" => "typo",
              "tier" => { "name" => "typo-biencoder", "dims" => 256,
                          "vocab_size" => 1821, "quantization" => "int8-dynamic" },
              "version" => "1.6.0",
              "urls" => { "primary" => "http://127.0.0.1:9/typo.onnx", "mirror" => nil },
              "vocab_url" => vocab_url, "sha256" => "0" * 64, "size_bytes" => 1,
              "license" => "CC-BY-SA-3.0", "min_engine_version" => "0.7", "eval_ref" => nil
            }
          }
        },
        pretty: true
      )
      seed_registry_contents(payload)
    end

    def seed_registry_contents(payload)
      dir = File.join(temp_dir, "registry")
      FileUtils.mkdir_p(dir)
      File.binwrite(File.join(dir, "registry.json"), payload)
      File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                    {
                                                      "url" => "#{unreachable_registry.base_url}/models-fasttext-onnx/main/registry.json",
                                                      "sha256" => Digest::SHA256.hexdigest(payload),
                                                      "cached_at" => Time.now.utc.iso8601
                                                    },
                                                    pretty: true
                                                  ))
    end

    it "raises the honest error for a pre-cut entry without vocab_url" do
      seed_registry("")
      expect { cache.download_typo_biencoder }
        .to raise_error(Kotoshu::Error, /carries no vocab_url yet/)
    end

    it "raises when the registry has no entry" do
      seed_registry_with_empty_resources
      expect { cache.download_typo_biencoder }
        .to raise_error(Kotoshu::Error, /no registry entry for kotoshu:\/\/models\/typo\/typo-biencoder/)
    end
  end

  describe "#load_cached_tier" do
    it "resolves the full tier with its vocab sibling" do
      seed_full_tier_cache
      tier = cache.load_cached_tier("en", :full)
      expect(tier[:model_path]).to end_with("fasttext.en.onnx")
      expect(tier[:vocab_path]).to end_with("fasttext.en.vocab.json")
    end

    it "omits vocab_path when the sibling is absent" do
      seed_full_tier_cache(vocab: false)
      tier = cache.load_cached_tier("en", :full)
      expect(tier[:model_path]).to end_with("fasttext.en.onnx")
      expect(tier).not_to have_key(:vocab_path)
    end

    it "answers nil when nothing is cached" do
      expect(cache.load_cached_tier("en", :full)).to be_nil
    end
  end
end

# Plan 135: miss-driven registry refresh. A stale cached registry
# (one that predates the typo pair) must not shadow the live one: a
# wanted-but-absent entry triggers a single registry refresh before
# the honest no-entry error. A real local HTTP server serves both the
# fresh registry and the artifacts; no network.
RSpec.describe "#download_typo_biencoder miss-driven refresh" do
  let(:temp_dir) { Dir.mktmpdir("kotoshu-model-typo-refresh") }
  let(:audit_log) { Kotoshu::Integrity::AuditLog.new(path: File.join(temp_dir, "audit.log")) }
  let(:cache) do
    Kotoshu::Cache::ModelCache.new(cache_path: temp_dir, cache_ttl: 3600,
                                   source_registry: Kotoshu::SourceRegistry.new(base_url: "http://127.0.0.1:9"),
                                   audit_log: audit_log)
  end

  after { FileUtils.rm_rf(temp_dir) if File.exist?(temp_dir) }

  def seed_stale_registry
    payload = Yeptris::JSON.dump(
      {
        "spec" => "kotoshu.resources/v1", "registry_version" => 1,
        "release_tag" => "v1.4.0", "resources" => {}
      },
      pretty: true
    )
    dir = File.join(temp_dir, "registry")
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "registry.json"), payload)
    File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                  {
                                                    "url" => "fixture", "sha256" => Digest::SHA256.hexdigest(payload),
                                                    "cached_at" => Time.now.utc.iso8601
                                                  },
                                                  pretty: true
                                                ))
  end

  def serve_fresh_registry_and_pair
    root = File.join(temp_dir, "server")
    registry_dir = File.join(root, "models-fasttext-onnx", "main")
    FileUtils.mkdir_p(registry_dir)
    onnx = "fresh-typo-biencoder-bytes"
    onnx_path = File.join(registry_dir, "typo.biencoder.onnx")
    vocab_path = File.join(registry_dir, "typo.biencoder.vocab.json")
    File.binwrite(onnx_path, onnx)
    File.binwrite(vocab_path, '{"a": 1}')
    sha = Digest::SHA256.hexdigest(onnx)
    base = nil # filled by the server once started
    File.binwrite(File.join(registry_dir, "registry.json"), Yeptris::JSON.dump(
                                                              {
                                                                "spec" => "kotoshu.resources/v1", "registry_version" => 2,
                                                                "release_tag" => "v1.7.0",
                                                                "resources" => {
                                                                  "kotoshu://models/typo/typo-biencoder" => {
                                                                    "type" => "model", "language" => "typo",
                                                                    "tier" => { "name" => "typo-biencoder", "dims" => 256,
                                                                                "vocab_size" => 1821, "quantization" => "int8-dynamic" },
                                                                    "version" => "1.7.0",
                                                                    "urls" => { "primary" => "@BASE@/models-fasttext-onnx/main/typo.biencoder.onnx",
                                                                                "mirror" => nil },
                                                                    "vocab_url" => "@BASE@/models-fasttext-onnx/main/typo.biencoder.vocab.json",
                                                                    "sha256" => sha, "size_bytes" => onnx.bytesize,
                                                                    "license" => "CC-BY-SA-3.0", "min_engine_version" => "0.7",
                                                                    "eval_ref" => nil
                                                                  }
                                                                }
                                                              },
                                                              pretty: true
                                                            ))
    root
  end

  it "refreshes once when the wanted entry is absent from the stale cache" do
    skip "LocalHttpServer unavailable" unless defined?(LocalHttpServer)

    seed_stale_registry
    root = serve_fresh_registry_and_pair
    registry_file = File.join(root, "models-fasttext-onnx", "main", "registry.json")
    server = LocalHttpServer.new(root: root)
    begin
      payload = File.read(registry_file).gsub("@BASE@", server.base_url)
      File.binwrite(registry_file, payload)
      meta = File.join(temp_dir, "registry", "metadata.json")
      m = Yeptris::JSON.load(File.read(meta))
      File.write(meta, Yeptris::JSON.dump(m.merge("sha256" => Digest::SHA256.hexdigest(payload)), pretty: true))
      fresh = Kotoshu::Cache::ModelCache.new(
        cache_path: temp_dir, cache_ttl: 3600,
        source_registry: Kotoshu::SourceRegistry.new(base_url: server.base_url),
        audit_log: audit_log
      )
      pair = fresh.download_typo_biencoder
      expect(pair).not_to be_nil
      expect(File.binread(pair[:onnx_path])).to eq("fresh-typo-biencoder-bytes")
      expect(pair[:metadata][:registry_id]).to eq("kotoshu://models/typo/typo-biencoder")
    ensure
      server.stop
    end
  end

  it "keeps the honest miss when the refresh cannot run (offline)" do
    seed_stale_registry
    expect { cache.download_typo_biencoder }
      .to raise_error(Kotoshu::Error, /no registry entry for kotoshu:\/\/models\/typo\/typo-biencoder/)
  end
end

# Plan 136: the prebuilt matrix resolves cache-only.
RSpec.describe "#load_cached_typo_matrix" do
  let(:temp_dir) { Dir.mktmpdir("kotoshu-matrix-resolve") }
  let(:audit_log) { Kotoshu::Integrity::AuditLog.new(path: File.join(temp_dir, "audit.log")) }
  let(:cache) do
    Kotoshu::Cache::ModelCache.new(cache_path: temp_dir, cache_ttl: 3600,
                                   source_registry: Kotoshu::SourceRegistry.new(base_url: "http://127.0.0.1:9"),
                                   audit_log: audit_log)
  end

  after { FileUtils.rm_rf(temp_dir) if File.exist?(temp_dir) }

  def seed_matrix_cache(bytes: "KT" + "M1fake", paired_tier_sha: ("c" * 64),
                        primary: nil,
                        mirror: "https://media.example/main/models/en/typo.matrix.en.ktm1")
    dir = File.join(temp_dir, "en", "models", "typo-matrix")
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "typo.matrix.en.ktm1"), bytes)
    sha = Digest::SHA256.hexdigest(bytes)
    payload = Yeptris::JSON.dump(
      {
        "spec" => "kotoshu.resources/v1", "registry_version" => 2,
        "release_tag" => "v1.7.0",
        "resources" => {
          "kotoshu://models/en/typo-matrix" => {
            "type" => "model", "language" => "en",
            "tier" => { "name" => "typo-matrix", "dims" => 256,
                        "vocab_size" => 10, "quantization" => "int8-per-row" },
            "version" => "1.7.0",
            "urls" => { "primary" => primary,
                        "mirror" => mirror },
            "vocab_url" => nil, "sha256" => sha, "size_bytes" => bytes.bytesize,
            "license" => "CC-BY-SA-3.0", "min_engine_version" => "1.1",
            "eval_ref" => nil,
            "paired_vocab_sha256" => paired_tier_sha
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
    unless paired_tier_sha.nil?
      File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                    {
                                                      "file" => "typo.matrix.en.ktm1", "checksum" => sha,
                                                      "registry_id" => "kotoshu://models/en/typo-matrix",
                                                      "paired_tier_sha256" => paired_tier_sha,
                                                      "cached_at" => Time.now.utc.iso8601
                                                    },
                                                    pretty: true
                                                  ))
    end
    sha
  end

  it "answers nil with nothing cached" do
    expect(cache.load_cached_typo_matrix("en")).to be_nil
  end

  it "resolves the cached artifact when the registry sha matches" do
    seed_matrix_cache
    path = cache.load_cached_typo_matrix("en")
    expect(path).to end_with("typo.matrix.en.ktm1")
    expect(File.binread(path)).to start_with("KTM1")
  end

  it "resolves when only the primary URL carries the asset name (mirror null)" do
    seed_matrix_cache(
      primary: "https://github.com/kotoshu/models-fasttext-onnx/releases/download/v1.8.0/typo.matrix.en.ktm1",
      mirror: nil
    )
    path = cache.load_cached_typo_matrix("en")
    expect(path).to end_with("typo.matrix.en.ktm1")
  end

  it "answers nil when the resolved path is a directory, not the artifact" do
    seed_matrix_cache
    dir = File.join(temp_dir, "en", "models", "typo-matrix")
    FileUtils.rm(File.join(dir, "typo.matrix.en.ktm1"))
    FileUtils.mkdir_p(File.join(dir, "typo.matrix.en.ktm1"))
    File.binwrite(File.join(dir, "typo.matrix.en.ktm1", "inner"), "x")
    expect(cache.load_cached_typo_matrix("en")).to be_nil
  end

  it "answers nil when the cached bytes fail the sha" do
    seed_matrix_cache
    File.binwrite(File.join(temp_dir, "en", "models", "typo-matrix", "typo.matrix.en.ktm1"),
                  "tampered-bytes")
    expect(cache.load_cached_typo_matrix("en")).to be_nil
  end

  it "loads when the stated tier matches the recorded pairing (plan 142)" do
    seed_matrix_cache(paired_tier_sha: "d" * 64)
    expect(cache.load_cached_typo_matrix("en", paired_tier_sha256: "d" * 64))
      .to end_with("typo.matrix.en.ktm1")
  end

  it "answers nil when the matrix pairs with a different tier (plan 142)" do
    seed_matrix_cache(paired_tier_sha: "d" * 64)
    expect(cache.load_cached_typo_matrix("en", paired_tier_sha256: "e" * 64)).to be_nil
  end

  it "stays loadable when no pairing was recorded (pre-plan-14 cache)" do
    seed_matrix_cache(paired_tier_sha: nil)
    expect(cache.load_cached_typo_matrix("en", paired_tier_sha256: "e" * 64))
      .to end_with("typo.matrix.en.ktm1")
  end
end
