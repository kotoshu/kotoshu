# frozen_string_literal: true

module Kotoshu
  # CJK lane helpers: pinyin/homophone candidate lookup over a
  # variant-pure frequency list, and the Korean spacing rule tier.
  #
  # Variant separation is a hard rule of this lane: a Chinese lexicon is
  # always one of zh-Hans-CN, zh-Hant-TW, zh-Hant-HK or zh-Hant and is
  # never mixed with another variant; the pinyin table is script-neutral
  # character data (CC-CEDICT pinyin column, CC-BY-SA 4.0, embedded
  # frozen in data/confusion/pinyin.json).
  module Cjk
    autoload :HomophoneCandidates, "kotoshu/cjk/homophone_candidates"
    autoload :Pinyin, "kotoshu/cjk/pinyin"

    # Chinese variants the homophone layer accepts. Each keeps its own
    # frequency list; no conversion runs between variants.
    CHINESE_VARIANTS = %w[zh-Hans-CN zh-Hant-TW zh-Hant-HK zh-Hant].freeze
  end
end
