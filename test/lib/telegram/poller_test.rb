# frozen_string_literal: true

require "test_helper"

module Telegram
  class PollerTest < ActiveSupport::TestCase

    test "run_once passes updates to handler and advances offset" do
      client = FakeClient.new(
        [{ "update_id" => 41, "message" => { "text" => "/start", "chat" => { "id" => 123 } } }]
      )
      handler = FakeHandler.new
      poller = TestPoller.new(client: client, handler: handler, logger: Logger.new(nil), error_backoff: 0)

      poller.run_once
      poller.run_once

      assert_equal [nil, 42], client.offsets
      assert_equal [41], handler.update_ids
    end

    test "run_once swallows telegram client errors and backs off" do
      client = Class.new do
        def get_updates(**)
          raise Telegram::Error, "boom"
        end
      end.new
      handler = FakeHandler.new
      poller = TestPoller.new(client: client, handler: handler, logger: Logger.new(nil), error_backoff: 0)

      poller.run_once

      assert_empty handler.update_ids
      assert_equal [0], poller.sleep_calls
    end

    test "run_once survives network errors and keeps polling" do
      client = Class.new do
        attr_reader :calls

        def initialize
          @calls = 0
        end

        def get_updates(**)
          @calls += 1
          raise Telegram::NetworkError, "Errno::ECONNRESET: Connection reset by peer" if @calls == 1

          [{ "update_id" => 7 }]
        end
      end.new
      handler = FakeHandler.new
      poller = TestPoller.new(client: client, handler: handler, logger: Logger.new(nil), error_backoff: 5)

      poller.run_once
      poller.run_once

      assert_equal [5], poller.sleep_calls
      assert_equal [7], handler.update_ids
    end

    test "run_once grows the backoff on repeated failures, capped, and resets after success" do
      responses = Array.new(6) { Telegram::NetworkError.new("down") } + [[], Telegram::NetworkError.new("down")]
      client = Class.new do
        def initialize(responses)
          @responses = responses
        end

        def get_updates(**)
          response = @responses.shift
          raise response if response.is_a?(Exception)

          response
        end
      end.new(responses)
      poller = TestPoller.new(client: client, handler: FakeHandler.new, logger: Logger.new(nil), error_backoff: 5)

      8.times { poller.run_once }

      assert_equal [5, 10, 20, 40, 60, 60, 5], poller.sleep_calls
    end

    class FakeClient

      attr_reader :offsets

      def initialize(first_response)
        @responses = [first_response, []]
        @offsets = []
      end

      def get_updates(offset:, **)
        @offsets << offset
        @responses.shift || []
      end

    end

    class FakeHandler

      attr_reader :update_ids

      def initialize
        @update_ids = []
      end

      def call(update)
        @update_ids << update.fetch("update_id")
      end

    end

    class TestPoller < Poller

      attr_reader :sleep_calls

      def initialize(**)
        super
        @sleep_calls = []
      end

      private

      def sleep(seconds)
        @sleep_calls << seconds
      end

    end

  end
end
