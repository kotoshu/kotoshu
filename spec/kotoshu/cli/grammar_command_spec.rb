# frozen_string_literal: true

require "kotoshu"

RSpec.describe Kotoshu::Cli::GrammarCommand do
  it "raises ResourceUnavailable when the grammar model is missing" do
    command = described_class.new([], { language: "en", model_dir: "/nonexistent/kotoshu-grammar" })
    expect { command.correct("He go.") }
      .to raise_error(Kotoshu::Cli::Errors::ResourceUnavailable, /no grammar model for en/)
  end

  it "raises ResourceUnavailable for a language without a grammar repository" do
    command = described_class.new([], {})
    expect { command.fetch("xx") }
      .to raise_error(Kotoshu::Cli::Errors::ResourceUnavailable, /no grammar model repository/)
  end

  it "receives its options through the top-level CLI and keeps the error exit code" do
    args = ["grammar", "correct", "--model-dir", "/nonexistent/kotoshu-grammar", "He go."]
    expect { Kotoshu::Cli::Cli.start(args) }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(3) }
  end
end
