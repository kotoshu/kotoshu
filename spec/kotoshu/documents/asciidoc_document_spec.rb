# frozen_string_literal: true

require "spec_helper"
require "kotoshu"

# The AsciiDoc/Metanorma prose tokenizer: prose nodes keep exact source
# slices so findings map back to source offsets; source, listing,
# literal, passthrough and comment blocks as well as attribute entries
# and inline markup are skipped.
RSpec.describe Kotoshu::Documents::AsciidocDocument do
  let(:source) do
    <<~ADOC
      = Report Title

      :attribute: value

      == Scope

      This is *bold* prose with `inline code` and a https://example.com[link text].

      [source,ruby]
      ----
      puts "ignored source block"
      ----

      ----
      ignored listing block
      ----

      ++++
      ignored passthrough block
      ++++

      ....
      ignored literal block
      ....

      // ignored comment line
      ////
      ignored comment block
      ////

      [NOTE]
      ====
      An admonition body.
      ====

      . First step
      . Second step

      * Bullet one
      * Bullet two

      |Name |Value
      |Mass |5 kg

      Final paragraph.
    ADOC
  end

  it "is registered as the :asciidoc parser" do
    expect(Kotoshu::Documents.parser_for(:asciidoc)).to eq(described_class)
    doc = Kotoshu::Documents.parse("Plain text.", format: :asciidoc)
    expect(doc).to be_a(described_class)
    expect(doc.format).to eq(:asciidoc)
  end

  it "extracts only prose, headings, list items and table cells" do
    doc = described_class.from_string(source)
    text = doc.flattened_text
    expect(text).to include("Report Title")
    expect(text).to include("This is bold prose with  and a link text.")
    expect(text).to include("An admonition body.")
    expect(text).to include("First step")
    expect(text).to include("Bullet one")
    expect(text).to include("Mass")
    expect(text).to include("Final paragraph.")
    expect(text).not_to include("ignored source block")
    expect(text).not_to include("ignored listing block")
    expect(text).not_to include("ignored passthrough block")
    expect(text).not_to include("ignored literal block")
    expect(text).not_to include("ignored comment")
    expect(text).not_to include("attribute")
    expect(text).not_to include("inline code")
    expect(text).not_to include("https://example.com")
  end

  it "marks headings with their level and list items with list metadata" do
    doc = described_class.from_string(source)
    headings = doc.text_nodes.select { |n| n.format == :heading }
    expect(headings.map(&:text)).to eq(["Report Title", "Scope"])
    expect(headings.map { |n| n.metadata[:level] }).to eq([1, 2])

    ordered = doc.text_nodes.select { |n| n.metadata[:list] == :ordered }
    expect(ordered.map(&:text)).to eq(["First step", "Second step"])
    expect(ordered.map { |n| n.metadata[:number] }).to eq([1, 2])

    unordered = doc.text_nodes.select { |n| n.metadata[:list] == :unordered }
    expect(unordered.map(&:text)).to eq(["Bullet one", "Bullet two"])
  end

  it "keeps every prose node text an exact slice of the source" do
    doc = described_class.from_string(source)
    doc.text_nodes.each do |node|
      range = node.source_range
      slice = source[range.start.offset...range.end.offset]
      expect(node.text).to eq(slice), "node #{node.text.inspect} does not match its source range"
    end
  end

  it "maps flattened prose offsets back to exact source offsets" do
    doc = described_class.from_string("Intro *bold* end.")
    prose = +""
    map = []
    doc.text_nodes.each do |node|
      next if node.format == :heading

      base = node.source_range.start.offset
      node.text.each_char.with_index do |char, index|
        prose << char
        map << (base + index)
      end
    end
    expect(prose).to eq("Intro bold end.")
    bold_at = prose.index("bold")
    expect("Intro *bold* end."[map[bold_at], 4]).to eq("bold")
  end

  it "handles an empty or markup-only source with one empty node" do
    doc = described_class.from_string("")
    expect(doc.text_nodes.length).to eq(1)
    expect(doc.flattened_text).to eq("")

    only_code = described_class.from_string("[source]\n----\ncode\n----\n")
    expect(only_code.flattened_text.strip).to eq("")
  end
end
