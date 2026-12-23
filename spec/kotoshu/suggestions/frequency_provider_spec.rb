# frozen_string_literal: true

require 'spec_helper'
require 'kotoshu/suggestions'
require "yeptris"
require 'time'
require 'tmpdir'

# Direct spec for FrequencyProvider — extracted from
# EditDistanceStrategy in TODO 56 T5.1 step 3 Phase A so the
# strategy constructor stops performing disk IO and network
# access on every instantiation.
RSpec.describe Kotoshu::Suggestions::FrequencyProvider do
  let(:provider) { described_class.new }

  describe '#tiers_for' do
    it 'returns a hash with :top_50, :top_200, :top_1000 keys' do
      tiers = provider.tiers_for('en')
      expect(tiers).to be_a(Hash)
      expect(tiers.keys).to contain_exactly(:top_50, :top_200, :top_1000)
    end

    it 'returns Set instances for each tier' do
      tiers = provider.tiers_for('en')
      expect(tiers[:top_50]).to be_a(Set)
      expect(tiers[:top_200]).to be_a(Set)
      expect(tiers[:top_1000]).to be_a(Set)
    end

    it 'memoizes per-language — second call returns the same object' do
      first = provider.tiers_for('en')
      second = provider.tiers_for('en')
      expect(second).to be(first)
    end

    # A cache double with explicit state, not rspec mocks (house
    # rule): expired = data present but past TTL; absent = nothing.
    FakeFrequencyCache = Struct.new(:tiers, :data_present, keyword_init: true) do
      def available?(_language_code)
        false
      end

      def cached_data?(_language_code)
        data_present
      end

      def load_cached(_language_code)
        { tiers: tiers }
      end
    end

    it 'prefers expired cached tiers over the YAML dataset (plan 117)' do
      kelly_tiers = {
        top_50: Set.new(%w[the]),
        top_200: Set.new(%w[the help]),
        top_1000: Set.new(%w[the help hello])
      }
      provider = described_class.new(
        frequency_cache: FakeFrequencyCache.new(tiers: kelly_tiers, data_present: true)
      )

      expect(provider.tiers_for('en')).to eq(kelly_tiers)
    end

    it 'asks cached_data? (TTL-independent), not only available?' do
      cache = FakeFrequencyCache.new(tiers: nil, data_present: false)
      provider = described_class.new(frequency_cache: cache)

      expect { provider.tiers_for('en') }.not_to raise_error
    end

    it 'serves the frozen embedded Kelly tiers for en when no cache exists (plan 119)' do
      cache = FakeFrequencyCache.new(tiers: nil, data_present: false)
      provider = described_class.new(frequency_cache: cache)
      tiers = provider.tiers_for('en')

      aggregate_failures do
        expect(tiers[:top_50].size).to eq(47)
        expect(tiers[:top_200].size).to eq(185)
        expect(tiers[:top_1000].size).to eq(907)
        # The dataset signature that diverged the engines (plan 117):
        # Kelly holds the single letter in top_1000, never top_50.
        expect(tiers[:top_50]).not_to include('a')
        expect(tiers[:top_1000]).to include('a')
        expect(tiers[:top_50]).to include('the')
        # Multi-word Kelly entries survive as single members.
        expect(tiers[:top_1000]).to include('United Kingdom')
      end
    end

    it 'prefers present cache data over the frozen tiers' do
      kelly_tiers = {
        top_50: Set.new(%w[the]),
        top_200: Set.new(%w[the help]),
        top_1000: Set.new(%w[the help hello])
      }
      provider = described_class.new(
        frequency_cache: FakeFrequencyCache.new(tiers: kelly_tiers, data_present: true)
      )

      expect(provider.tiers_for('en')).to eq(kelly_tiers)
    end

    it 'returns EMPTY_TIERS for an unknown language' do
      tiers = provider.tiers_for('xx')
      expect(tiers[:top_50]).to be_empty
      expect(tiers[:top_200]).to be_empty
      expect(tiers[:top_1000]).to be_empty
    end

    it 'caches per-language independently (different languages → different tiers)' do
      en = provider.tiers_for('en')
      xx = provider.tiers_for('xx')
      expect(en).not_to be(xx)
    end
  end

  describe 'EMPTY_TIERS' do
    it 'is frozen' do
      expect(described_class::EMPTY_TIERS).to be_frozen
    end

    it 'has empty sets for all three tiers' do
      expect(described_class::EMPTY_TIERS[:top_50]).to be_empty
      expect(described_class::EMPTY_TIERS[:top_200]).to be_empty
      expect(described_class::EMPTY_TIERS[:top_1000]).to be_empty
    end
  end

  describe 'network isolation (cache-only hot path)' do
    # Real recording subclass (no doubles): counts download attempts,
    # performs none. Any recorded attempt is a hot-path violation.
    recording_cache = Class.new(Kotoshu::Cache::FrequencyCache) do
      attr_reader :download_attempts

      def initialize(**kwargs)
        super
        @download_attempts = []
      end

      def download_resource(resource_id, _dest_path)
        @download_attempts << resource_id
        nil
      end
    end

    # Kelly-format frequency.json with a sentinel word that does NOT
    # exist in the bundled YAML fallback — so assertions can tell a
    # genuine cache read apart from a silent fallback.
    def seed_cache(cache, dir, cached_at:)
      frequency_json = File.join(dir, 'source-frequency.json')
      File.write(frequency_json, Yeptris::JSON.dump({
                                                      tiers: {
                                                        top_50: { words: ['zzkellyonly'] },
                                                        top_200: { words: [] },
                                                        top_1000: { words: [] }
                                                      }
                                                    }))
      result = cache.install_local('en', path: frequency_json)
      metadata = Yeptris::JSON.load(File.read(result[:metadata_path]))
      metadata['cached_at'] = cached_at.utc.iso8601
      metadata['version'] = cached_at.utc.iso8601
      File.write(result[:metadata_path], Yeptris::JSON.dump(metadata))
    end

    it 'never attempts a download on a cold cache (falls back to YAML tiers)' do
      Dir.mktmpdir('kotoshu-freq-cold') do |dir|
        cache = recording_cache.new(cache_path: dir)
        provider = described_class.new(frequency_cache: cache)

        tiers = provider.tiers_for('en')

        expect(cache.download_attempts).to be_empty
        expect(tiers.keys).to contain_exactly(:top_50, :top_200, :top_1000)
      end
    end

    it 'never attempts a download when the cached data is TTL-expired' do
      Dir.mktmpdir('kotoshu-freq-expired') do |dir|
        cache = recording_cache.new(cache_path: dir)
        seed_cache(cache, dir, cached_at: Time.now - (8 * 86_400))
        provider = described_class.new(frequency_cache: cache)

        provider.tiers_for('en')

        expect(cache.download_attempts).to be_empty
      end
    end

    it 'reads fresh cached tiers (not the YAML fallback) without any download attempt' do
      Dir.mktmpdir('kotoshu-freq-fresh') do |dir|
        cache = recording_cache.new(cache_path: dir)
        seed_cache(cache, dir, cached_at: Time.now)
        provider = described_class.new(frequency_cache: cache)

        tiers = provider.tiers_for('en')

        expect(cache.download_attempts).to be_empty
        expect(tiers[:top_50]).to include('zzkellyonly')
      end
    end
  end

  describe 'variant-code cascade (exact → script-fold → base)' do
    # Per-code fake: the real cache serves whole payloads keyed by the
    # exact code; a miss returns nil (house rule — no rspec doubles).
    CodeKeyedCache = Struct.new(:lists, keyword_init: true) do
      def cached_data?(code) = lists.key?(code)
      def load_cached(code)  = lists[code]
    end

    def payload(words)
      {
        tiers: {
          top_50: Set.new(words.first(1)),
          top_200: Set.new(words),
          top_1000: Set.new(words)
        },
        full_list: words,
        ranks: words.each_with_index.to_h { |w, i| [w, i + 1] }
      }
    end

    it 'indexes the exact variant-pure list when one exists' do
      cache = CodeKeyedCache.new(lists: {
                                   'zh-Hant' => payload(%w[hant_word]),
                                   'zh-Hant-HK' => payload(%w[hk_word]),
                                   'zh' => payload(%w[mixed_word])
                                 })
      provider = described_class.new(frequency_cache: cache)
      expect(provider.full_list_for('zh-Hant-HK')).to eq(%w[hk_word])
    end

    it 'falls to the script-folded list before the script-mixed base (the zh separation rule)' do
      cache = CodeKeyedCache.new(lists: {
                                   'zh-Hant' => payload(%w[hant_word]),
                                   'zh' => payload(%w[mixed_word])
                                 })
      provider = described_class.new(frequency_cache: cache)
      expect(provider.full_list_for('zh-Hant-HK')).to eq(%w[hant_word])
    end

    it 'keeps the plain base-code fallback for region-only codes (en-US → en)' do
      cache = CodeKeyedCache.new(lists: { 'en' => payload(%w[base_word]) })
      provider = described_class.new(frequency_cache: cache)
      expect(provider.full_list_for('en-US')).to eq(%w[base_word])
    end
  end
end
