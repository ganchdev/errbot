# frozen_string_literal: true

require "test_helper"

module Telegram
  class ClientTest < ActiveSupport::TestCase

    [
      Errno::ECONNRESET.new("SSL_connect"),
      Errno::ECONNREFUSED.new,
      Errno::EHOSTUNREACH.new,
      Errno::ETIMEDOUT.new,
      Net::OpenTimeout.new,
      Net::ReadTimeout.new,
      OpenSSL::SSL::SSLError.new("handshake failure"),
      SocketError.new("getaddrinfo failed"),
      EOFError.new("end of file reached")
    ].each do |error|
      test "wraps #{error.class} in Telegram::NetworkError" do
        raised = assert_raises(Telegram::NetworkError) do
          with_failing_http(error) { build_client.get_updates }
        end

        assert_kind_of Telegram::Error, raised
        assert_includes raised.message, error.class.name
        assert_includes raised.message, "getUpdates"
      end
    end

    test "send_message also raises Telegram::NetworkError on network failure" do
      assert_raises(Telegram::NetworkError) do
        with_failing_http(Errno::ECONNRESET.new) { build_client.send_message(chat_id: 1, text: "hi") }
      end
    end

    test "does not swallow unrelated errors" do
      assert_raises(ArgumentError) do
        with_failing_http(ArgumentError.new("bug")) { build_client.get_updates }
      end
    end

    private

    def build_client
      Telegram::Client.new(bot_token: "test-token", logger: Logger.new(nil))
    end

    def with_failing_http(error, &block)
      http = Object.new
      http.define_singleton_method(:use_ssl=) { |_value| nil }
      http.define_singleton_method(:request) { |_request| raise error }

      Net::HTTP.stub(:new, http, &block)
    end

  end
end
