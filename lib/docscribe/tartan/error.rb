# frozen_string_literal: true

module Docscribe
  module Tartan
    class Error < StandardError; end
    class TransportError < Error; end
    class DaemonUnavailable < TransportError; end
    class UnavailableError < Error; end
    class TimeoutError < TransportError; end

    # Raised when the daemon answers with a JSON-RPC error object.
    class RpcError < Error
      attr_reader :code

      def initialize(message, code: nil)
        super(message)
        @code = code
      end
    end
  end
end
