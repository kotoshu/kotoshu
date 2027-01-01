# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "open3"
require "stringio"
require "tmpdir"
require "yeptris"

# The MCP stdio server: JSON-RPC 2.0 over newline-delimited messages.
# The dictionary fixture (hello, world, help, held, helo, heap) makes the
# real Engine answer check_text and suggest_word without the network;
# grammar_correct's success path runs through a Struct engine because
# the grammar models are large artifacts fetched separately.
RSpec.describe Kotoshu::Mcp::Server do
  around do |example|
    Dir.mktmpdir do |dir|
      spelling = File.join(dir, "cache", "languages", "en", "spelling")
      fixture = File.expand_path("../../fixtures/dictionaries/hunspell", __dir__)
      FileUtils.mkdir_p(spelling)
      FileUtils.cp(File.join(fixture, "test.aff"), File.join(spelling, "index.aff"))
      FileUtils.cp(File.join(fixture, "test.dic"), File.join(spelling, "index.dic"))
      File.write(File.join(spelling, "metadata.json"), Yeptris::JSON.dump(
                                                         {
                                                           "language" => "en", "type" => "spelling",
                                                           "version" => "2026-01-01T00:00:00Z",
                                                           "cached_at" => Time.now.utc.iso8601, "source" => "fixture"
                                                         }
                                                       ))

      prior = %w[KOTOSHU_CACHE_PATH XDG_CONFIG_HOME XDG_DATA_HOME].to_h do |key|
        [key, ENV.fetch(key, nil)]
      end
      ENV["KOTOSHU_CACHE_PATH"] = File.join(dir, "cache")
      ENV["XDG_CONFIG_HOME"] = File.join(dir, "config")
      ENV["XDG_DATA_HOME"] = File.join(dir, "local")
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker

      example.run
    ensure
      prior&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker
    end
  end

  let(:engine) { Kotoshu::Mcp::Engine.new }
  let(:grammar_engine) do
    Struct.new(:answer) do
      def grammar_correct(text:, language: "en", rounds: 4, min_confidence: nil)
        answer
      end
    end.new(
      { "text" => "He go to school.", "corrected" => "He goes to school.",
        "edits" => [{ "start_offset" => 3, "end_offset" => 4, "before" => "go",
                      "after" => "goes", "label" => "$REPLACE_goes", "confidence" => 0.99 }] }
    )
  end

  def request(id, method, params = nil)
    message = { "jsonrpc" => "2.0", "id" => id, "method" => method }
    message["params"] = params if params
    message
  end

  def notification(method, params = nil)
    message = { "jsonrpc" => "2.0", "method" => method }
    message["params"] = params if params
    message
  end

  def exchange(messages, engine: self.engine)
    input = StringIO.new(messages.map { |m| m.is_a?(String) ? m : JSON.generate(m) }.join("\n") + "\n")
    output = StringIO.new
    described_class.new(input: input, output: output, engine: engine).run
    output.string.lines.map { |line| JSON.parse(line) }
  end

  def tool_call(name, arguments, engine: self.engine)
    responses = exchange([request(1, "tools/call", { "name" => name, "arguments" => arguments })],
                         engine: engine)
    expect(responses.length).to eq(1)
    responses.first.fetch("result")
  end

  describe "lifecycle" do
    it "negotiates the protocol version, answers ping and skips notifications" do
      responses = exchange([
                             request(1, "initialize",
                                     { "protocolVersion" => "2025-03-26", "capabilities" => {},
                                       "clientInfo" => { "name" => "spec", "version" => "0" } }),
                             notification("notifications/initialized"),
                             request(2, "ping")
                           ])

      expect(responses.length).to eq(2)
      init = responses[0].fetch("result")
      expect(init["protocolVersion"]).to eq("2025-03-26")
      expect(init["serverInfo"]).to eq({ "name" => "kotoshu", "version" => Kotoshu::VERSION })
      expect(init["capabilities"].keys).to contain_exactly("tools", "resources")
      expect(responses[1]).to eq({ "jsonrpc" => "2.0", "id" => 2, "result" => {} })
    end

    it "falls back to its own protocol version for an unknown request version" do
      responses = exchange([request(1, "initialize", { "protocolVersion" => "1999-01-01" })])
      expect(responses.first.dig("result", "protocolVersion")).to eq(described_class::PROTOCOL_VERSION)
    end

    it "answers a parse error, an invalid request and an unknown method with JSON-RPC errors" do
      responses = exchange(["not json", "[1, 2]", request(3, "does/not/exist")])

      expect(responses[0]["error"]["code"]).to eq(-32700)
      expect(responses[1]["error"]["code"]).to eq(-32600)
      expect(responses[2]["error"]["code"]).to eq(-32601)
      expect(responses[2]["id"]).to eq(3)
    end
  end

  describe "tools" do
    it "lists the four tools with schemas and read-only annotations" do
      responses = exchange([request(1, "tools/list")])
      tools = responses.first.dig("result", "tools")

      expect(tools.map { |t| t["name"] }).to eq(%w[check_text suggest_word grammar_correct detect_language])
      tools.each do |tool|
        expect(tool["inputSchema"]["type"]).to eq("object")
        expect(tool["annotations"]["readOnlyHint"]).to be(true)
        expect(tool["annotations"]["openWorldHint"]).to be(false)
      end
    end

    it "checks text through the real dictionary and returns errors with suggestions" do
      result = tool_call("check_text", { "text" => "Hello wrold", "language" => "en" })
      payload = result.fetch("structuredContent")

      expect(result["isError"]).to be(false)
      expect(payload["language"]).to eq("en")
      expect(payload["success"]).to be(false)
      expect(payload["errorCount"]).to eq(1)
      expect(payload["errors"].first["word"]).to eq("wrold")
      expect(payload["errors"].first["position"]).to eq(6)
      expect(payload["errors"].first["suggestions"].map { |s| s["word"] }).to include("world")
      expect(JSON.parse(result["content"].first["text"])).to eq(payload)
    end

    it "returns ranked suggestions for one word" do
      result = tool_call("suggest_word", { "word" => "wrold", "max" => 3 })
      payload = result.fetch("structuredContent")

      expect(payload["word"]).to eq("wrold")
      expect(payload["suggestions"].length).to be <= 3
      expect(payload["suggestions"].first["word"]).to eq("world")
    end

    it "corrects grammar through the engine and returns the edits" do
      result = tool_call("grammar_correct", { "text" => "He go to school." }, engine: grammar_engine)
      payload = result.fetch("structuredContent")

      expect(result["isError"]).to be(false)
      expect(payload["corrected"]).to eq("He goes to school.")
      expect(payload["edits"].first["before"]).to eq("go")
    end

    it "turns a missing grammar model into an isError result with the fetch hint" do
      result = tool_call("grammar_correct", { "text" => "He go to school." })

      expect(result["isError"]).to be(true)
      expect(result["content"].first["text"]).to include("kotoshu grammar fetch en")
    end

    it "detects the language of a text" do
      result = tool_call("detect_language", { "text" => "Hello world, this is an English sentence." })
      payload = result.fetch("structuredContent")

      expect(payload["language"]).to eq("en")
      expect(payload["score"]).to be_a(Numeric)
    end

    it "rejects invalid arguments as a tool error, not a protocol error" do
      result = tool_call("check_text", {})
      expect(result["isError"]).to be(true)
      expect(result["content"].first["text"]).to include("missing required argument: text")

      result = tool_call("suggest_word", { "word" => "wrold", "max" => 0 })
      expect(result["isError"]).to be(true)
      expect(result["content"].first["text"]).to include("between 1 and 20")
    end

    it "returns Invalid params for an unknown tool name" do
      responses = exchange([request(1, "tools/call", { "name" => "nope", "arguments" => {} })])
      expect(responses.first["error"]["code"]).to eq(-32602)
    end
  end

  describe "resources" do
    it "lists the resources and reads kotoshu://languages" do
      responses = exchange([request(1, "resources/list")])
      expect(responses.first.dig("result", "resources").map { |r| r["uri"] })
        .to eq(%w[kotoshu://languages kotoshu://grammar/cache])

      responses = exchange([request(2, "resources/read", { "uri" => "kotoshu://languages" })])
      contents = responses.first.dig("result", "contents")
      payload = JSON.parse(contents.first["text"])
      expect(contents.first["uri"]).to eq("kotoshu://languages")
      expect(payload["supported"]).to include("en")
      expect(payload["grammarModels"]).to include("en", "de")
    end

    it "reads the local grammar cache inventory" do
      responses = exchange([request(1, "resources/read", { "uri" => "kotoshu://grammar/cache" })])
      payload = JSON.parse(responses.first.dig("result", "contents").first["text"])

      expect(payload["cacheDir"]).to end_with("/grammar")
      expect(payload["models"]).to be_an(Array)
    end

    it "returns a resource-not-found error for an unknown URI" do
      responses = exchange([request(1, "resources/read", { "uri" => "kotoshu://nope" })])
      expect(responses.first["error"]["code"]).to eq(-32002)
    end
  end

  describe "executable" do
    it "answers ping over a real stdio pipe through exe/kotoshu-mcp" do
      exe = File.expand_path("../../../exe/kotoshu-mcp", __dir__)
      line = JSON.generate(request(1, "ping")) + "\n"
      stdout, _stderr, status = Open3.capture3(Gem.ruby, "-Ilib", exe, stdin_data: line, chdir: File.expand_path("../../..", __dir__))

      expect(status.exitstatus).to eq(0)
      expect(JSON.parse(stdout.lines.first)).to eq({ "jsonrpc" => "2.0", "id" => 1, "result" => {} })
    end
  end
end
