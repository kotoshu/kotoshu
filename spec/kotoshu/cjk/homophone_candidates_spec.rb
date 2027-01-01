# frozen_string_literal: true

require "spec_helper"

RSpec.describe Kotoshu::Cjk::HomophoneCandidates do
  # A small variant-pure zh-Hans-CN lexicon in frequency order.
  let(:words) do
    %w[出现 现在 发现 关系 认识 可是 可以 一点 意见 已经 自己 知道 知道 地道 到底 的 得 地]
  end
  let(:strict) { described_class.new(words: words, language: "zh-Hans-CN", level: :strict) }

  it "rejects non-Chinese languages and unknown variants" do
    expect { described_class.new(words: words, language: "en") }
      .to raise_error(ArgumentError, /language must be one of/)
    expect { described_class.new(words: words, language: "zh") }
      .to raise_error(ArgumentError, /language must be one of/)
    expect { described_class.new(words: words, level: :phonetic) }
      .to raise_error(ArgumentError, /pinyin level/)
  end

  it "accepts each variant-pure Chinese code" do
    Kotoshu::Cjk::CHINESE_VARIANTS.each do |variant|
      expect(described_class.new(words: words, language: variant).language).to eq(variant)
    end
  end

  it "generates a single-character tone-strict homophone candidate with its rank" do
    cands = strict.candidates("出线", max_substitutions: 1, limit: 10)
    hit = cands.find { |c| c.word == "出现" }
    expect(hit).not_to be_nil
    expect(hit.substitutions).to eq(1)
    expect(hit.positions).to eq([1])
    expect(hit.rank).to eq(1)
    expect(cands.first.word).to eq("出现")
  end

  it "does not generate a non-homophone candidate" do
    cands = strict.candidates("出线", max_substitutions: 2, limit: 20)
    expect(cands.map(&:word)).not_to include("现在")
    expect(cands.map(&:word)).to include("出现")
  end

  it "returns nothing for a token with no homophone in the lexicon" do
    expect(strict.candidates("中国", max_substitutions: 2)).to eq([])
  end

  it "ranks by substitutions first, then dictionary frequency order" do
    # 工 gong1 / 公 gong1 and 第 di4 / 地 di4 are tone-strict homophones.
    lexicon = %w[田地 工地 公地]
    layer = described_class.new(words: lexicon, language: "zh-Hans-CN", level: :strict)
    cands = layer.candidates("公第", max_substitutions: 2)
    expect(cands.map(&:word)).to eq(%w[公地 工地])
    expect(cands.map(&:substitutions)).to eq([1, 2])
    # Within one substitution count, the earlier lexicon word wins.
    expect(layer.candidates("工第", max_substitutions: 1).map(&:word)).to eq(["工地"])
  end

  it "widens with the toneless level" do
    # 线 xian4 and 先 xian1 share the toneless syllable but not the tone.
    lexicon = %w[出现 先前 出线]
    strict_layer = described_class.new(words: lexicon, language: "zh-Hans-CN", level: :strict)
    toneless_layer = described_class.new(words: lexicon, language: "zh-Hans-CN", level: :toneless)
    expect(strict_layer.candidates("出线", max_substitutions: 1).map(&:word)).to include("出现")
    expect(strict_layer.candidates("出先", max_substitutions: 1).map(&:word)).not_to include("出线")
    expect(toneless_layer.candidates("出线", max_substitutions: 1).map(&:word)).to include("出现")
  end

  it "merges the Mandarin confusable pairs at the fuzzy level" do
    # 壮 zhuang4 vs 转 zhuan3/zhuan4: uan/uang is a fuzzy final pair.
    lexicon = %w[壮大 转大]
    fuzzy = described_class.new(words: lexicon, language: "zh-Hans-CN", level: :fuzzy)
    strict_layer = described_class.new(words: lexicon, language: "zh-Hans-CN", level: :strict)
    expect(fuzzy.candidates("壮大", max_substitutions: 1).map(&:word)).to include("转大")
    expect(strict_layer.candidates("壮大", max_substitutions: 1).map(&:word)).not_to include("转大")
    expect(Kotoshu::Cjk::Pinyin.fuzzy("zhuang4")).to eq("zuan")
    expect(Kotoshu::Cjk::Pinyin.fuzzy("zhuan4")).to eq("zuan")
    expect(Kotoshu::Cjk::Pinyin.fuzzy("xiang1")).to eq(Kotoshu::Cjk::Pinyin.fuzzy("xian1"))
    expect(Kotoshu::Cjk::Pinyin.fuzzy("neng2")).to eq(Kotoshu::Cjk::Pinyin.fuzzy("leng2"))
  end

  it "exposes char homophones and homophone? for the configured level" do
    expect(strict.homophone?("线", "现")).to be(true)
    expect(strict.homophone?("线", "先")).to be(false)
    expect(strict.char_homophones("线")).to include("现")
    expect(strict.rank_of("出现")).to eq(1)
    expect(strict.lexicon_size).to eq(words.uniq.length)
  end
end

RSpec.describe Kotoshu::Cjk::Pinyin do
  it "strips tones and extracts initials and finals" do
    expect(described_class.toneless("xian4")).to eq("xian")
    expect(described_class.toneless("de")).to eq("de")
    expect(described_class.initial_final("zhuang4")).to eq(%w[zh uang])
    expect(described_class.initial_final("an1")).to eq(["", "an"])
    expect(described_class.initial_final("er2")).to eq(["", "er"])
  end

  it "computes keys at the three levels" do
    expect(described_class.key("xian4", :strict)).to eq("xian4")
    expect(described_class.key("xian4", :toneless)).to eq("xian")
    expect(described_class.key("xian4", :fuzzy)).to eq("xian")
    expect(described_class.key("xiang4", :fuzzy)).to eq("xian")
    expect(described_class.key("shang4", :fuzzy)).to eq("san")
    expect(described_class.key("chuan2", :fuzzy)).to eq("cuan")
  end

  it "normalizes level names and rejects unknown ones" do
    expect(described_class.normalize_level("fuzzy")).to eq(:fuzzy)
    expect { described_class.normalize_level(:other) }.to raise_error(ArgumentError)
  end
end
