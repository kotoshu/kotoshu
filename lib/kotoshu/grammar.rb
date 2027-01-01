# frozen_string_literal: true

module Kotoshu
  # Grammar rules infrastructure for Kotoshu.
  #
  # This module provides configuration-driven grammar checking
  # where all linguistic data is stored in YAML files.
  module Grammar
    autoload :Rule, "kotoshu/grammar/rule"
    autoload :PatternRule, "kotoshu/grammar/pattern_rule"
    autoload :DocumentRule, "kotoshu/grammar/document_rule"
    autoload :DocumentChecks, "kotoshu/grammar/document_checks"
    autoload :TextSegments, "kotoshu/grammar/text_segments"
    autoload :ProseView, "kotoshu/grammar/document_checks"
    autoload :RulePacks, "kotoshu/grammar/rule_packs"
    autoload :UnknownProfileError, "kotoshu/grammar/rule_packs"
    autoload :UnknownRuleError, "kotoshu/grammar/rule_packs"
    autoload :Readability, "kotoshu/grammar/readability"
    autoload :RuleEngine, "kotoshu/grammar/rule_engine"
    autoload :RuleLoader, "kotoshu/grammar/rule_loader"
    autoload :PosTagger, "kotoshu/grammar/pos_tagger"
    autoload :PosTagset, "kotoshu/grammar/pos_tagset"
    autoload :UrPosTagger, "kotoshu/grammar/pos_tagger_ur"
    autoload :Checker, "kotoshu/grammar/checker"
    autoload :KoreanSpacing, "kotoshu/grammar/korean_spacing"
    autoload :ByteBpe, "kotoshu/grammar/byte_bpe"
    autoload :SpmBpe, "kotoshu/grammar/spm_bpe"
    autoload :ZhSegmenter, "kotoshu/grammar/zh_segmenter"
    autoload :Morphology, "kotoshu/grammar/morphology"
    autoload :Tagger, "kotoshu/grammar/tagger"
    autoload :GectorDecoder, "kotoshu/grammar/gector_decoder"
    autoload :Corrector, "kotoshu/grammar/corrector"
    autoload :ModelStore, "kotoshu/grammar/model_store"
    autoload :AcceptHead, "kotoshu/grammar/accept_head"

    module Loaders
      autoload :PosMapper, "kotoshu/grammar/loaders/pos_mapper"
      autoload :LanguageToolXml, "kotoshu/grammar/loaders/languagetool_xml"
    end

    module PatternMatchers
      autoload :BaseMatcher, "kotoshu/grammar/pattern_matchers/base_matcher"
      autoload :VowelSoundMatcher, "kotoshu/grammar/pattern_matchers/vowel_sound_matcher"
      autoload :PossessiveContextMatcher, "kotoshu/grammar/pattern_matchers/possessive_context_matcher"
      autoload :PossessiveContractionMatcher, "kotoshu/grammar/pattern_matchers/possessive_contraction_matcher"
      autoload :DoubleNegativeMatcher, "kotoshu/grammar/pattern_matchers/double_negative_matcher"
      autoload :PhraseMatcher, "kotoshu/grammar/pattern_matchers/phrase_matcher"
      autoload :SentenceStartMatcher, "kotoshu/grammar/pattern_matchers/sentence_start_matcher"
      autoload :WordListMatcher, "kotoshu/grammar/pattern_matchers/word_list_matcher"
      autoload :PosSequenceMatcher, "kotoshu/grammar/pattern_matchers/pos_sequence_matcher"
    end
  end
end
