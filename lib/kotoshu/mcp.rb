# frozen_string_literal: true

module Kotoshu
  # Model Context Protocol (MCP) server over stdio: exposes Kotoshu's
  # local spelling, suggestion, neural grammar correction and language
  # detection as MCP tools and resources for agents and editors.
  #
  # Entry point: {Kotoshu::Mcp::Server#run} — the `kotoshu-mcp`
  # executable, or `kotoshu mcp`. Everything runs against the local
  # gem cache; no tool downloads a model or sends text anywhere.
  module Mcp
    autoload :Engine, "kotoshu/mcp/engine"
    autoload :Tools, "kotoshu/mcp/tools"
    autoload :Server, "kotoshu/mcp/server"
  end
end
