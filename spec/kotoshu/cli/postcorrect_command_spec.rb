# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "tmpdir"
require "yeptris"

RSpec.describe Kotoshu::Cli::PostcorrectCommand do
  around do |ex|
    Dir.mktmpdir do |dir|
      @dict_path = File.join(dir, "words.txt")
      File.write(@dict_path, "modern\nover\nhello\nsimple\nthe\nquick\ndéjà\n")
      @input_path = File.join(dir, "input.txt")
      ex.run
    end
  end

  def run_cli(*args)
    stdout = $stdout
    captured = StringIO.new
    $stdout = captured
    Kotoshu::Cli::Cli.start(["postcorrect", *args])
    captured.string
  ensure
    $stdout = stdout
  end

  def base_args(*extra)
    ["--source", "ocr", "--language", "en", "--dictionary", @dict_path, *extra]
  end

  it "prints the corrected text by default" do
    output = run_cli(*base_args("rnodern 0ver he1lo"))
    expect(output.strip).to eq("modern over hello")
  end

  it "reads input from --file" do
    File.write(@input_path, "rnodern 0ver")
    output = run_cli(*base_args("--file", @input_path))
    expect(output.strip).to eq("modern over")
  end

  it "emits JSON with per-token edits and exact offsets" do
    output = run_cli(*base_args("--format", "json", "rnodern 0ver"))
    payload = Yeptris::JSON.load(output)
    expect(payload["source"]).to eq("ocr")
    expect(payload["language"]).to eq("en")
    expect(payload["input"]).to eq("rnodern 0ver")
    expect(payload["corrected"]).to eq("modern over")
    expect(payload["changed"]).to be(true)
    expect(payload["editCount"]).to eq(2)
    expect(payload["realWordCorrections"]).to be(false)
    expect(payload["limits"].join(" ")).to include("no punctuation restoration")
    edit = payload["edits"].first
    expect(edit).to include(
      "start" => 0, "end" => 7, "byteStart" => 0, "byteEnd" => 7,
      "line" => 1, "column" => 1, "before" => "rnodern", "after" => "modern",
      "kind" => "ocr_confusion", "rule" => "ocr:rn->m", "confidence" => 0.86,
      "distance" => 1
    )
    expect(edit["alternatives"]).to eq([{ "text" => "modern", "confidence" => 0.86 }])
    second = payload["edits"].last
    expect([second["start"], second["end"]]).to eq([8, 12])
  end

  it "emits correct character and byte offsets for multi-byte text" do
    output = run_cli(*base_args("--format", "json", "très rnodern"))
    payload = Yeptris::JSON.load(output)
    expect(payload["corrected"]).to eq("très modern")
    edit = payload["edits"].first
    expect([edit["start"], edit["end"]]).to eq([5, 12])
    expect([edit["byteStart"], edit["byteEnd"]]).to eq([6, 13])
  end

  it "emits SARIF 2.1.0 with rule ids, regions and fixes" do
    File.write(@input_path, "rnodern\n0ver")
    output = run_cli(*base_args("--format", "sarif", "--file", @input_path))
    document = Yeptris::JSON.load(output)
    expect(document["version"]).to eq("2.1.0")
    run = document["runs"].first
    expect(run["properties"]).to include(
      "source" => "ocr", "language" => "en", "realWordCorrections" => false
    )
    expect(run["properties"]["limits"].join(" ")).to include("real-word corrections are disabled")
    expect(run["tool"]["driver"]["rules"].map { |r| r["id"] }).to include("kotoshu/postcorrect-ocr-confusion")
    results = run["results"]
    expect(results.length).to eq(2)
    first = results.first
    expect(first["ruleId"]).to eq("kotoshu/postcorrect-ocr-confusion")
    region = first["locations"].first["physicalLocation"]["region"]
    expect(region).to include("startLine" => 1, "startColumn" => 1, "charOffset" => 0, "charLength" => 7)
    replacement = first["fixes"].first["artifactChanges"].first["replacements"].first
    expect(replacement["insertedContent"]["text"]).to eq("modern")
    expect(replacement["deletedRegion"]).to include("charOffset" => 0, "charLength" => 7)
    second = results.last
    expect(second["locations"].first["physicalLocation"]["region"]).to include("startLine" => 2, "startColumn" => 1)
    expect(second["properties"]["rule"]).to eq("ocr:0->o")
  end

  it "restores diacritics for a listed language" do
    output = run_cli("--source", "ocr", "--language", "fr", "--dictionary", @dict_path, "deja")
    expect(output.strip).to eq("déjà")
  end

  it "fails with exit status 2 when --source is missing" do
    expect { run_cli("--dictionary", @dict_path, "rnodern") }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(2) }
  end

  it "fails with exit status 2 when --source is not asr or ocr" do
    expect { run_cli("--source", "fax", "--dictionary", @dict_path, "rnodern") }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(2) }
  end

  it "fails with exit status 2 when the dictionary file does not exist" do
    expect { run_cli("--source", "ocr", "--language", "en", "--dictionary", "/nonexistent/words.txt", "rnodern") }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(2) }
  end
end
