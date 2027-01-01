# frozen_string_literal: true

require "spec_helper"

RSpec.describe Kotoshu::Grammar::KoreanSpacing do
  let(:ko_dict) do
    Kotoshu::Dictionary::PlainText.from_words(
      %w[먹다 하다 받다 출생 학교 학생 사과 서울 집 친구 사람 먹어],
      language_code: "ko"
    )
  end
  let(:spacing) { described_class.new(dictionary: ko_dict) }

  def check(text, instance: spacing)
    instance.check(text)
  end

  def targets(text, instance: spacing)
    check(text, instance: instance).map { |f| [f[:rule_id], f[:target_word], f[:suggestions].first] }
  end

  describe "particles" do
    it "attaches multi-syllable particles to the preceding word" do
      expect(targets("학교 에서 공부한다")).to eq([["KO_SPACING_PARTICLE", "학교 에서", "학교에서"]])
      expect(targets("학생 에게 물었다")).to eq([["KO_SPACING_PARTICLE", "학생 에게", "학생에게"]])
      expect(targets("친구 처럼 지낸다")).to eq([["KO_SPACING_PARTICLE", "친구 처럼", "친구처럼"]])
    end

    it "attaches single-syllable particles" do
      expect(targets("학교 에 간다")).to eq([["KO_SPACING_PARTICLE", "학교 에", "학교에"]])
      expect(targets("학생 의 책")).to eq([["KO_SPACING_PARTICLE", "학생 의", "학생의"]])
      expect(targets("그것 만 남았다")).to eq([["KO_SPACING_PARTICLE", "그것 만", "그것만"]])
    end

    it "requires the matching allomorph for 을/를, 은/는, 와/과 and 로/으로" do
      expect(targets("사과 를 먹는다")).to eq([["KO_SPACING_PARTICLE", "사과 를", "사과를"]])
      expect(targets("학생 을 만났다")).to eq([["KO_SPACING_PARTICLE", "학생 을", "학생을"]])
      expect(targets("학교 을 간다")).to eq([])
      expect(targets("학생 를 만났다")).to eq([])
      expect(targets("학생 은 간다")).to eq([["KO_SPACING_PARTICLE", "학생 은", "학생은"]])
      expect(targets("학교 는 간다")).to eq([["KO_SPACING_PARTICLE", "학교 는", "학교는"]])
      expect(targets("학교 은 간다")).to eq([])
      expect(targets("사과 와 배")).to eq([["KO_SPACING_PARTICLE", "사과 와", "사과와"]])
      expect(targets("학생 과 선생님")).to eq([["KO_SPACING_PARTICLE", "학생 과", "학생과"]])
      expect(targets("학교 과 배")).to eq([])
      expect(targets("서울 로 간다")).to eq([["KO_SPACING_PARTICLE", "서울 로", "서울로"]])
      expect(targets("학교 로 간다")).to eq([["KO_SPACING_PARTICLE", "학교 로", "학교로"]])
      expect(targets("집 로 간다")).to eq([])
      expect(targets("집 으로 간다")).to eq([["KO_SPACING_PARTICLE", "집 으로", "집으로"]])
      expect(targets("서울 으로 간다")).to eq([])
    end

    it "does not attach 만 after a ㄹ-final word" do
      expect(targets("그럴 만 하다")).to eq([])
    end

    it "does not chain particles and protects the noun 도" do
      expect(targets("에 에 간다")).to eq([])
      # 도 (province, degree) is excluded from the particle list because it
      # is a common noun; see docs/cjk-lane.md.
      expect(targets("5개의 도")).to eq([])
      expect(targets("지방자치단체를 도")).to eq([])
    end
  end

  describe "endings" do
    it "attaches standalone multi-syllable endings to the stem" do
      expect(targets("먹 었어요")).to eq([["KO_SPACING_ENDING", "먹 었어요", "먹었어요"]])
      expect(targets("학생 입니다")).to eq([["KO_SPACING_ENDING", "학생 입니다", "학생입니다"]])
      expect(targets("학교 예요")).to eq([["KO_SPACING_ENDING", "학교 예요", "학교예요"]])
      expect(targets("학생 예요")).to eq([])
    end

    it "does not treat a standalone verb as an ending fragment" do
      expect(targets("그는 일을 합니다.")).to eq([])
    end
  end

  describe "numbers and units" do
    it "attaches an Arabic numeral and its counter" do
      expect(targets("사과 3 개")).to eq([["KO_SPACING_NUMBER_UNIT", "3 개", "3개"]])
      expect(targets("학생 10 명")).to eq([["KO_SPACING_NUMBER_UNIT", "10 명", "10명"]])
      expect(targets("값은 1,000 원")).to eq([["KO_SPACING_NUMBER_UNIT", "1,000 원", "1,000원"]])
      expect(targets("3 개월 동안")).to eq([["KO_SPACING_NUMBER_UNIT", "3 개월", "3개월"]])
    end

    it "does not touch a unit that is part of a longer word or a ratio particle 대" do
      expect(targets("3 개의 사과")).to eq([])
      expect(targets("비율은 72 대 28이다")).to eq([])
    end
  end

  describe "auxiliary verbs" do
    it "splits a joined verb and auxiliary 보다 when the stem is a dictionary verb" do
      expect(targets("먹어보다")).to eq([["KO_SPACING_AUXILIARY", "먹어보다", "먹어 보다"]])
      expect(targets("해보다")).to eq([["KO_SPACING_AUXILIARY", "해보다", "해 보다"]])
    end

    it "requires the dictionary for the 보다 split" do
      no_dict = described_class.new
      expect(targets("먹어보다", instance: no_dict)).to eq([])
    end

    it "does not split lexicalized compounds or noun + comparative particle 보다" do
      expect(targets("돌아보다")).to eq([])
      expect(targets("알아보다")).to eq([])
      expect(targets("바라보다")).to eq([])
      expect(targets("출생아보다")).to eq([])
    end

    it "splits joined 주다 and 싶다 forms" do
      expect(targets("해주다")).to eq([["KO_SPACING_AUXILIARY", "해주다", "해 주다"]])
      expect(targets("가고싶다")).to eq([["KO_SPACING_AUXILIARY", "가고싶다", "가고 싶다"]])
      expect(targets("먹고싶어요")).to eq([["KO_SPACING_AUXILIARY", "먹고싶어요", "먹고 싶어요"]])
    end

    it "splits joined -(으)ㄹ 수 있다/없다 only after a ㄹ-final syllable" do
      expect(targets("할수있다")).to eq([["KO_SPACING_CAN", "할수있다", "할 수 있다"]])
      expect(targets("먹을수있어요")).to eq([["KO_SPACING_CAN", "먹을수있어요", "먹을 수 있어요"]])
      expect(targets("볼수없다")).to eq([["KO_SPACING_CAN", "볼수없다", "볼 수 없다"]])
      expect(targets("먹수있다")).to eq([])
    end
  end

  describe "finding shape" do
    it "reports inclusive character offsets, tokens and the sentence" do
      text = "오늘은 학교 에 간다. 내일은 집 에 온다."
      findings = check(text)
      expect(findings.length).to eq(2)
      first = findings.first
      expect(first[:type]).to eq("spacing")
      expect(first[:tokens]).to eq(%w[학교 에])
      expect(text[first[:start_offset]..first[:end_offset]]).to eq("학교 에")
      expect(first[:sentence]).to eq("오늘은 학교 에 간다.")
      expect(first[:message]).to include("학교에")
    end

    it "returns the tier for ko only" do
      expect(described_class.for("ko")).to be_a(described_class)
      expect(described_class.for("ko-KR")).to be_a(described_class)
      expect(described_class.for("en")).to be_nil
    end
  end

  describe "spacing-aware dictionary lookup" do
    it "accepts a dictionary word directly or after stripping a particle or ending" do
      expect(described_class.spacing_aware_lookup?("학교", ko_dict)).to be(true)
      expect(described_class.spacing_aware_lookup?("학교에", ko_dict)).to be(true)
      expect(described_class.spacing_aware_lookup?("사과를", ko_dict)).to be(true)
      expect(described_class.spacing_aware_lookup?("서울로", ko_dict)).to be(true)
      expect(described_class.spacing_aware_lookup?("학생입니다", ko_dict)).to be(true)
      expect(described_class.spacing_aware_lookup?("먹었어요", ko_dict)).to be(true)
      expect(described_class.spacing_aware_lookup?("없는단어에", ko_dict)).to be(false)
      expect(described_class.spacing_aware_lookup?("학교", nil)).to be(false)
    end
  end

  describe "clean-text verification" do
    # A 122,073-character excerpt of the Korean Wikipedia articles
    # 한국어, 대한민국 and 서울특별시, retrieved 2027-01-02 through the
    # MediaWiki API (CC BY-SA 4.0). sha256 of the fixture:
    # 1e9745992417a2d22b2d6a462599e9cf4c36947ae81592ba80089af181ae3ac3
    let(:fixture_path) { File.expand_path("../../fixtures/grammar/ko_wikipedia_clean.txt", __dir__) }
    let(:clean_text) { File.read(fixture_path, encoding: "UTF-8") }

    it "emits only the two genuine spacing errors present in the source text" do
      instance = described_class.new(dictionary: ko_dict)
      findings = instance.check(clean_text)
      expect(findings.map { |f| [f[:rule_id], f[:target_word], f[:suggestions].first] }).to eq(
        [
          ["KO_SPACING_PARTICLE", "미소공위 마저", "미소공위마저"],
          ["KO_SPACING_PARTICLE", "월 부터", "월부터"]
        ]
      )
      findings.each do |finding|
        expect(clean_text[finding[:start_offset]..finding[:end_offset]]).to eq(finding[:target_word])
      end
    end
  end

  describe "grammar checker integration" do
    it "includes spacing findings in Kotoshu.grammar_check for Korean" do
      findings = Kotoshu.grammar_check("학교 에 간다.", language: "ko")
      spacing_findings = findings.select { |f| f[:type] == "spacing" }
      expect(spacing_findings.map { |f| f[:rule_id] }).to eq(["KO_SPACING_PARTICLE"])
      expect(spacing_findings.first[:suggestions]).to eq(["학교에"])
    end
  end
end
