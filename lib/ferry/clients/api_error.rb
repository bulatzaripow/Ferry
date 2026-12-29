require "json"
require "openssl"
require "timeout"

module Ferry
  class ApiError < StandardError
    TRANSIENT = [
      SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, JSON::ParserError
    ].freeze

    attr_reader :code, :retry_after

    def initialize(message, code: nil, retry_after: nil, transient: false)
      super(message)
      @code = code
      @retry_after = retry_after
      @transient = transient
    end

    def retryable? = @transient || code.nil? || code == 429 || code >= 500

    def permanent? = !retryable? && ![401, 403].include?(code)

    def topic_gone? = code == 400 && message.match?(/thread not found/i)
  end
end