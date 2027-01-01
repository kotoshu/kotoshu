# frozen_string_literal: true

require "spec_helper"

RSpec.describe Kotoshu::Postcorrect do
  let(:en_words) do
    %w[modern over hello simple table good zero world the quick brown fox
       become receive their there to too a lot into another password
       technology only one time form don that]
  end
  let(:en_dict) { Kotoshu::Dictionary::PlainText.from_words(en_words, language_code: "en") }

  def correct(text, source: :ocr, language: "en", dictionary: en_dict, **opts)
    described_class.correct(text, source: source, language: language,
                                  dictionary: dictionary, **opts)
  end

  describe Kotoshu::Postcorrect::Tokenizer do
    it "tracks character and byte offsets across lines and scripts" do
      tokens = described_class.tokenize("héllo, wörld\nrnodern", source: :ocr)
      words = tokens.select(&:word?)
      expect(words.map(&:text)).to eq(%w[héllo wörld rnodern])
      first = words.first
      expect(first.char_start).to eq(0)
      expect(first.char_end).to eq(5)
      expect(first.byte_start).to eq(0)
      expect(first.byte_end).to eq(6)
      last = words.last
      expect(last.line).to eq(2)
      expect(last.column).to eq(1)
      expect(last.char_start).to eq(13)
      expect(last.byte_start).to eq(15)
    end

    it "keeps digits inside a word token and marks pure numbers" do
      tokens = described_class.tokenize("he1lo 123 4pm", source: :asr)
      expect(tokens.select(&:word?).map(&:text)).to eq(%w[he1lo 4pm])
      expect(tokens.find { |t| t.text == "123" }.kind).to eq(:number)
    end

    it "marks mixed scripts and splits Han characters one per token" do
      expect(described_class.token_script("p\u0430ssword")).to eq(:mixed)
      expect(described_class.token_script("中文")).to eq(:han)
      tokens = described_class.tokenize("中文", source: :ocr)
      expect(tokens.map(&:text)).to eq(%w[中 文])
      expect(tokens.map(&:script)).to eq(%i[han han])
    end

    it "keeps Hangul eojeol whole" do
      tokens = described_class.tokenize("한국어 공부", source: :asr)
      expect(tokens.select(&:word?).map(&:text)).to eq(%w[한국어 공부])
      expect(tokens.first.script).to eq(:hangul)
    end
  end

  describe "OCR confusion corrections" do
    it "corrects the original OCR confusion classes with exact offsets" do
      result = correct("rnodern 0ver he1lo 5imple")
      expect(result.corrected).to eq("modern over hello simple")
      expect(result.edits.map { |e| [e.before, e.after, e.kind, e.rule] }).to eq(
        [
          ["rnodern", "modern", :ocr_confusion, "ocr:rn->m"],
          ["0ver", "over", :ocr_confusion, "ocr:0->o"],
          ["he1lo", "hello", :ocr_confusion, "ocr:1->l"],
          ["5imple", "simple", :ocr_confusion, "ocr:5->s"]
        ]
      )
      first = result.edits.first
      expect([first.char_start, first.char_end]).to eq([0, 7])
      expect([first.byte_start, first.byte_end]).to eq([0, 7])
      expect(first.confidence).to eq(0.86)
      expect(first.alternatives.first[:text]).to eq("modern")
    end

    it "preserves capitalisation when applying a table entry" do
      result = correct("Rnodern He1lo")
      expect(result.corrected).to eq("Modern Hello")
    end

    it "requires two table replacements when one is not enough" do
      clashing = Kotoshu::Dictionary::PlainText.from_words(%w[modern], language_code: "en")
      result = correct("rn0dern", dictionary: clashing)
      expect(result.corrected).to eq("modern")
      expect(result.edits.first.distance).to eq(2)
      expect(result.edits.first.rule).to eq("ocr:rn->m+ocr:0->o")
    end

    it "never applies the OCR table for the ASR source" do
      result = correct("he1lo 0ver", source: :asr)
      expect(result.edits).to be_empty
      expect(result.corrected).to eq("he1lo 0ver")
    end

    it "leaves pure numbers alone" do
      result = correct("123 100")
      expect(result.edits).to be_empty
    end

    it "does not rewrite a token that is already a dictionary word" do
      # "modern" is a word; replacing rn->m does not apply to a valid word.
      result = correct("modern")
      expect(result.corrected).to eq("modern")
    end
  end

  describe "cross-script look-alike normalisation" do
    let(:en_dict) { Kotoshu::Dictionary::PlainText.from_words(%w[password], language_code: "en") }

    it "maps mixed-script look-alikes to the dominant script" do
      mixed = "p\u0430ssw\u043Erd" # Cyrillic a and o
      result = correct(mixed)
      expect(result.corrected).to eq("password")
      expect(result.edits.first.kind).to eq(:homoglyph)
      expect(result.edits.first.rule).to eq("homoglyph:cyrillic->latin")
      expect(result.edits.first.char_start).to eq(0)
      expect(result.edits.first.char_end).to eq(8)
    end

    it "leaves a single-script token in that script" do
      ru_dict = Kotoshu::Dictionary::PlainText.from_words(%w[пароль], language_code: "ru")
      result = correct("пароль", language: "ru", dictionary: ru_dict)
      expect(result.edits).to be_empty
    end

    it "does not rewrite a mixed-script token whose normalised form is not a word" do
      result = correct("p\u0430ssw\u043Erd", dictionary: Kotoshu::Dictionary::PlainText.from_words(%w[other], language_code: "en"))
      expect(result.edits).to be_empty
    end
  end

  describe "diacritic restoration" do
    it "restores French accents through the dictionary fold" do
      dict = Kotoshu::Dictionary::PlainText.from_words(%w[élève très après déjà], language_code: "fr")
      result = correct("eleve tres apres deja", language: "fr", dictionary: dict)
      expect(result.corrected).to eq("élève très après déjà")
      expect(result.edits.map(&:kind)).to eq(%i[diacritic diacritic diacritic diacritic])
      expect(result.edits.first.confidence).to eq(0.9)
      expect(result.edits.first.rule).to eq("diacritic:fold")
    end

    it "restores German umlauts and sharp s, including capitalised tokens" do
      dict = Kotoshu::Dictionary::PlainText.from_words(%w[über Straße Größe], language_code: "de")
      result = correct("uber Strasse Größe", language: "de", dictionary: dict)
      expect(result.corrected).to eq("über Straße Größe")
      expect(result.edits.map(&:before)).to eq(%w[uber Strasse])
    end

    it "restores Spanish, Vietnamese, Polish and Turkish marks" do
      es = Kotoshu::Dictionary::PlainText.from_words(%w[niño árbol canción], language_code: "es")
      expect(correct("nino arbol cancion", language: "es", dictionary: es).corrected)
        .to eq("niño árbol canción")

      vi = Kotoshu::Dictionary::PlainText.from_words(%w[tiếng Việt đẹp], language_code: "vi")
      expect(correct("tieng Viet dep", language: "vi", dictionary: vi).corrected)
        .to eq("tiếng Việt đẹp")

      pl = Kotoshu::Dictionary::PlainText.from_words(%w[żółw książka], language_code: "pl")
      expect(correct("zolw ksiazka", language: "pl", dictionary: pl).corrected)
        .to eq("żółw książka")

      tr = Kotoshu::Dictionary::PlainText.from_words(%w[öğrenci güzel], language_code: "tr")
      expect(correct("ogrenci guzel", language: "tr", dictionary: tr).corrected)
        .to eq("öğrenci güzel")
    end

    it "leaves a token that is itself a dictionary word (real-word case)" do
      dict = Kotoshu::Dictionary::PlainText.from_words(%w[el él], language_code: "es")
      result = correct("el", language: "es", dictionary: dict)
      expect(result.edits).to be_empty
      expect(result.corrected).to eq("el")
    end

    it "preserves the case of restored words" do
      dict = Kotoshu::Dictionary::PlainText.from_words(%w[élève], language_code: "fr")
      result = correct("Eleve", language: "fr", dictionary: dict)
      expect(result.corrected).to eq("Élève")
    end

    it "is a no-op for languages outside the diacritic list" do
      result = correct("eleve", language: "en", edit_sweep: false,
                                dictionary: Kotoshu::Dictionary::PlainText.from_words(%w[élève], language_code: "en"))
      expect(result.edits).to be_empty
    end
  end

  describe "dictionary edit sweep" do
    it "corrects non-word typos" do
      result = correct("taht recieve", source: :asr)
      expect(result.corrected).to eq("that receive")
      expect(result.edits.map(&:kind)).to eq(%i[edit_sweep edit_sweep])
      expect(result.edits.first.rule).to eq("edit_sweep:symspell")
    end

    it "leaves short tokens and all-caps acronyms alone" do
      dict = Kotoshu::Dictionary::PlainText.from_words(%w[the], language_code: "en")
      result = correct("teh ONNX mg ab", source: :asr, dictionary: dict)
      expect(result.edits).to be_empty
    end

    it "leaves camelCase identifiers alone" do
      dict = Kotoshu::Dictionary::PlainText.from_words(%w[ruby gems], language_code: "en")
      result = correct("RubyGems", source: :ocr, dictionary: dict)
      expect(result.edits).to be_empty
    end

    it "is disabled with edit_sweep: false" do
      result = correct("taht recieve", source: :asr, edit_sweep: false)
      expect(result.edits).to be_empty
    end

    it "respects max_edits" do
      dict = Kotoshu::Dictionary::PlainText.from_words(%w[receive], language_code: "en")
      expect(correct("recieve", source: :asr, dictionary: dict, max_edits: 1).corrected).to eq("receive")
      expect(correct("recieve", source: :asr, dictionary: dict, max_edits: 1).edits.first.distance).to eq(1)
    end
  end

  describe "token split and join" do
    it "joins two tokens that form one dictionary word" do
      result = correct("mod ern the quick", source: :ocr)
      expect(result.corrected).to eq("modern the quick")
      expect(result.edits.first.kind).to eq(:merge)
      expect(result.edits.first.before).to eq("mod ern")
      expect([result.edits.first.char_start, result.edits.first.char_end]).to eq([0, 7])
    end

    it "does not join two valid words" do
      result = correct("the quick", source: :ocr)
      expect(result.edits).to be_empty
    end

    it "does not join across a newline" do
      dict = Kotoshu::Dictionary::PlainText.from_words(%w[modern], language_code: "en")
      result = correct("mod\nern", dictionary: dict)
      expect(result.edits).to be_empty
      expect(result.corrected).to eq("mod\nern")
    end

    it "splits one token into two dictionary words" do
      result = correct("thequick", source: :asr)
      expect(result.corrected).to eq("the quick")
      expect(result.edits.first.kind).to eq(:split)
      expect(result.edits.first.after).to eq("the quick")
    end
  end

  describe "contract" do
    it "reports real-word corrections as disabled and states its limits" do
      result = correct("their there")
      expect(result.real_word_corrections).to be(false)
      expect(result.limits.join(" ")).to include("real-word corrections are disabled")
      expect(result.limits.join(" ")).to include("no punctuation restoration")
      expect(result.changed?).to be(false)
    end

    it "protects vocabulary terms from correction" do
      result = correct("rnodern", vocabulary: ["rnodern"])
      expect(result.edits).to be_empty
    end

    it "rejects an unknown source" do
      expect { correct("text", source: :fax) }.to raise_error(ArgumentError, /source/)
    end

    it "keeps offsets exact for multi-byte text" do
      dict = Kotoshu::Dictionary::PlainText.from_words(%w[deja modern], language_code: "fr")
      text = "très rnodern"
      result = correct(text, language: "fr", dictionary: dict)
      expect(result.corrected).to eq("très modern")
      edit = result.edits.first
      expect(edit.before).to eq("rnodern")
      expect(text[edit.char_start...edit.char_end]).to eq("rnodern")
      expect(text.byteslice(edit.byte_start...edit.byte_end)).to eq("rnodern")
    end
  end
end
