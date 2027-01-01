# frozen_string_literal: true

require "spec_helper"
require "kotoshu"

# The Markdown prose tokenizer used for rule-pack checks on .md files:
# fenced code, inline code, link targets and comments are skipped;
# headings get levels and list items their markers/number.
RSpec.describe Kotoshu::Documents::MarkdownDocument do
  let(:source) do
    <<~MD
      ---
      title: Front matter
      ---

      # Report Title

      This is **bold** prose with `inline code` and a [link text](https://example.com).

      ```ruby
      puts "ignored code"
      ```

      <!-- a comment -->

      - Bullet one
      - Bullet two

      1. First step
      2. Second step

      | Name | Value |
      |------|-------|
      | Mass | 5 kg  |

      Final paragraph.
    MD
  end

  it "is the :markdown parser" do
    expect(Kotoshu::Documents.parser_for(:markdown)).to eq(described_class)
    doc = Kotoshu::Documents.parse("Text.", format: :markdown)
    expect(doc).to be_a(described_class)
    expect(doc.format).to eq(:markdown)
  end

  it "extracts prose, headings, list items and table cells only" do
    doc = described_class.from_string(source)
    text = doc.flattened_text
    expect(text).to include("Report Title")
    expect(text).to include("This is bold prose with  and a link text.")
    expect(text).to include("Bullet one")
    expect(text).to include("First step")
    expect(text).to include("Mass")
    expect(text).to include("Final paragraph.")
    expect(text).not_to include("ignored code")
    expect(text).not_to include("Front matter")
    expect(text).not_to include("a comment")
    expect(text).not_to include("inline code")
    expect(text).not_to include("https://example.com")
  end

  it "marks headings and list metadata" do
    doc = described_class.from_string(source)
    heading = doc.text_nodes.find { |n| n.format == :heading }
    expect(heading.text).to eq("Report Title")
    expect(heading.metadata[:level]).to eq(1)

    ordered = doc.text_nodes.select { |n| n.metadata[:list] == :ordered }
    expect(ordered.map(&:text)).to eq(["First step", "Second step"])
    expect(ordered.map { |n| n.metadata[:number] }).to eq([1, 2])
  end

  it "keeps every node text an exact source slice" do
    doc = described_class.from_string(source)
    doc.text_nodes.each do |node|
      slice = source[node.source_range.start.offset...node.source_range.end.offset]
      expect(node.text).to eq(slice)
    end
  end
end
