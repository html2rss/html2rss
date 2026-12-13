# frozen_string_literal: true

module Html2rss
  module MCP
    module Server
      ##
      # The mcp gem's protocol server with {ArgumentGate} mixed in at class level.
      #
      # Loaded by {Server.build} after +require 'mcp'+ (Zeitwerk ignores this file). A class, not
      # +server.extend+: the SDK dispatches +resources/read+ by comparing its stored handler with
      # +method(:read_resource)+, which a singleton class breaks.
      class ProtocolServer < ::MCP::Server
        include ArgumentGate
      end
    end
  end
end
