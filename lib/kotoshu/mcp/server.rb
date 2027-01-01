# frozen_string_literal: true

require "json"

module Kotoshu
  module Mcp
    # Model Context Protocol server over stdio: newline-delimited
    # JSON-RPC 2.0 messages on +input+, one JSON response per request on
    # +output+. Notifications (messages without an id) get no response.
    # Diagnostics go to stderr; stdout carries the protocol only.
    #
    # Implements the MCP lifecycle (initialize), ping, tools/list,
    # tools/call, resources/list, resources/templates/list and
    # resources/read. See docs/mcp.md for the transport and tool contract.
    class Server
      # Protocol revision this server implements; a client asking for
      # one of {SUPPORTED_PROTOCOL_VERSIONS} gets its own revision back
      # in the initialize result.
      PROTOCOL_VERSION = "2025-06-18"
      SUPPORTED_PROTOCOL_VERSIONS = %w[2024-11-05 2025-03-26 2025-06-18].freeze

      # @param input [IO] readable stream (default $stdin)
      # @param output [IO] writable stream (default $stdout)
      # @param engine [Engine] tool implementation (injectable for specs)
      def initialize(input: $stdin, output: $stdout, engine: Engine.new)
        @input = input
        @output = output
        @engine = engine
      end

      # Serve until the input closes.
      def run
        @input.each_line do |line|
          line = line.strip
          next if line.empty?

          response = handle_line(line)
          write(response) if response
        end
        nil
      rescue Interrupt
        nil
      end

      # Parse and handle one protocol line.
      #
      # @param line [String]
      # @return [Hash, nil] the response, or nil for a notification
      def handle_line(line)
        message =
          begin
            JSON.parse(line)
          rescue JSON::ParserError
            nil
          end
        return error_response(nil, -32700, "Parse error") if message.nil?
        return error_response(nil, -32600, "Invalid Request") unless message.is_a?(Hash)

        handle_message(message)
      end

      private

      def handle_message(message)
        id = message["id"]
        method = message["method"]
        params = message["params"].is_a?(Hash) ? message["params"] : {}
        request = message.key?("id")

        case method
        when "initialize" then result_response(id, initialize_result(params))
        when "ping" then result_response(id, {})
        when "tools/list" then result_response(id, { "tools" => Tools::DEFINITIONS })
        when "tools/call" then tools_call(id, params)
        when "resources/list" then result_response(id, { "resources" => Tools::RESOURCES })
        when "resources/templates/list" then result_response(id, { "resourceTemplates" => [] })
        when "resources/read" then resources_read(id, params)
        else
          # Notifications are never answered; an unknown request gets
          # the JSON-RPC Method not found error.
          request ? error_response(id, -32601, "Method not found: #{method}") : nil
        end
      end

      def initialize_result(params)
        requested = params["protocolVersion"]
        version = SUPPORTED_PROTOCOL_VERSIONS.include?(requested) ? requested : PROTOCOL_VERSION
        {
          "protocolVersion" => version,
          "capabilities" => {
            "tools" => { "listChanged" => false },
            "resources" => { "subscribe" => false, "listChanged" => false }
          },
          "serverInfo" => { "name" => "kotoshu", "version" => Kotoshu::VERSION },
          "instructions" => "Kotoshu runs locally: spelling, suggestions, neural grammar correction and " \
                            "language detection read only the gem cache and never send text anywhere. " \
                            "Run `kotoshu setup <language>` and `kotoshu grammar fetch <language>` once " \
                            "to cache dictionaries and grammar models."
        }
      end

      def tools_call(id, params)
        name = params["name"]
        unless name.is_a?(String) && !name.empty?
          return error_response(id, -32602, "Invalid params: tool name is required")
        end

        result_response(id, Tools.call(name, params["arguments"], @engine))
      rescue Tools::UnknownTool => e
        error_response(id, -32602, e.message)
      end

      def resources_read(id, params)
        uri = params["uri"]
        unless uri.is_a?(String) && !uri.empty?
          return error_response(id, -32602, "Invalid params: uri is required")
        end

        result_response(id, Tools.read_resource(uri, @engine))
      rescue Tools::UnknownResource => e
        error_response(id, -32002, e.message)
      end

      def result_response(id, result)
        { "jsonrpc" => "2.0", "id" => id, "result" => result }
      end

      def error_response(id, code, message)
        { "jsonrpc" => "2.0", "id" => id, "error" => { "code" => code, "message" => message } }
      end

      def write(response)
        @output.puts(JSON.generate(response))
        @output.flush
      end
    end
  end
end
