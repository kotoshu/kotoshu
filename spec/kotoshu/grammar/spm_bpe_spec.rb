# frozen_string_literal: true

require "spec_helper"
require "yeptris"

# The DeBERTa-v3 sentencepiece assets (pieces.json, charsmap.json,
# fixtures.json) are generated offline by scripts/deberta_spm_convert.py
# into ~/.cache/kotoshu-gec/deberta_assets. These specs replay the
# HF-frozen fixtures byte-identically and need those assets on disk —
# like :onnx specs they are opt-in via SPM_ASSETS=1.
RSpec.describe Kotoshu::Grammar::SpmBpe do
  ASSETS = ENV.fetch("KOTOSHU_SPM_ASSETS") do
    File.join(Dir.home, ".cache", "kotoshu-gec", "deberta_assets")
  end

  subject(:spm) do
    described_class.new(File.join(ASSETS, "pieces.json"),
                        File.join(ASSETS, "charsmap.json"))
  end

  let(:fixtures) do
    Yeptris::JSON.load(File.read(File.join(ASSETS, "fixtures.json")))
  end

  describe "HF fixture replay", :spm_assets do
    it "replays input_ids byte-identically for the whole corpus" do
      skip "assets not generated (run scripts/deberta_spm_convert.py)" unless File.directory?(ASSETS)

      expect(spm.encode_words(fixtures["words"])).to eq(fixtures["input_ids"])
    end

    it "replays word alignment exactly" do
      skip "assets not generated" unless File.directory?(ASSETS)

      expect(spm.alignment(fixtures["words"])).to eq(fixtures["word_ids"])
    end
  end

  describe "token semantics", :spm_assets do
    it "returns a whole-vocab chunk as a single id" do
      skip "assets not generated" unless File.directory?(ASSETS)

      ids = spm.encode_words(["society"])
      expect(ids.length).to eq(3) # CLS + ▁society + SEP
      expect(ids).to eq(spm.encode_words(["society"])) # deterministic
    end

    it "composes combining marks canonically but leaves compatibility forms unknown" do
      skip "assets not generated" unless File.directory?(ASSETS)

      decomposed = "e" + "́"
      expect(spm.encode_words([decomposed]).length).to eq(3) # CLS + ▁é + SEP
      expect(spm.encode_words([decomposed])[1]).to eq(spm.encode_words(["é"])[1])

      ligature = spm.encode_words(["ﬁ"]) # ﬁ is compat-only: not composed
      expect(ligature.length).to eq(4) # CLS + ▁ + [UNK] + SEP
    end

    it "fuses consecutive unknown characters into one [UNK]" do
      skip "assets not generated" unless File.directory?(ASSETS)

      expect(spm.encode_words(["１２３"]).length).to eq(4) # CLS + ▁ + [UNK] + SEP
    end

    it "frames with [CLS]/[SEP] and masks all-ones" do
      skip "assets not generated" unless File.directory?(ASSETS)

      ids = spm.encode_words(["hello"])
      expect(ids.first).to eq(1)
      expect(ids.last).to eq(2)
      expect(spm.mask_for(ids)).to all(eq(1))
    end
  end
end
