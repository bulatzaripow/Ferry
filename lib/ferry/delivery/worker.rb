require "logger"
require "sqlite3"

require_relative "../clients/api_error"

module Ferry
  class Worker
    GAP = 0.5               # Seconds between delivery rounds
    MAX_IDLE = 60           # Maximum idle time in seconds
    GIVE_UP_AFTER = 4       # Prior failures before dropping a permanently rejected message

    def initialize(store:, courier:, logger: Logger.new($stdout), clock: -> { Time.now.to_i }, notify: ->(_text) {})
      @notify = notify
      @store = store
      @courier = courier
      @logger = logger
      @clock = clock
      @wakeup = Thread::Queue.new
    end

    def start
      @thread = Thread.new do
        Thread.current.abort_on_exception = true
        run
        raise "Delivery worker exited unexpectedly"
      end
    end

    def stop = @thread&.kill

    def alive? = !!@thread&.alive?

    def wake = @wakeup << :wake

    def tick
      rows = @store.due(@clock.call)
      rows.each { attempt(_1) }
      rows.size
    end

    private

    def run
      loop do
        if tick.positive?
          sleep GAP
        else
          @wakeup.pop(timeout: idle_timeout)
          @wakeup.clear
        end
      rescue SQLite3::BusyException => e
        @logger.error("worker: #{e.class}: #{e.message}")
        sleep 5
      end
    end

    def idle_timeout
      next_at = @store.next_due_at
      next_at ? (next_at - @clock.call).clamp(1, MAX_IDLE) : MAX_IDLE
    end

    def attempt(row)
      rows = @store.group(row)
      @courier.deliver(row, rows)
      rows.each { @store.delete(_1["id"]) }
      @logger.info("#{row["direction"]}: delivered #{rows.map { _1["source_id"] }.join(", ")}")
    rescue StandardError => e
      retry_later(row, e)
    end

    def retry_later(row, error)
      return give_up(row, error) if hopeless?(row, error)

      recreate_topic = topic_gone?(error) && row["attempts"] < 3
      @store.clear_topic(row["chat_id"]) if recreate_topic

      delay = recreate_topic ? 0 : backoff(row, error)
      @store.record_failure(row["id"], error.message, @clock.call + delay)
      @logger.public_send(log_level(error),
                          "#{row["direction"]}: #{row["source_id"]} not delivered, retry in #{delay}s (#{error.class}: #{error.message})")
    end

    def hopeless?(row, error) = error.is_a?(ApiError) && error.permanent? && row["attempts"] >= GIVE_UP_AFTER

    def give_up(row, error)
      @store.group(row).each { @store.delete(_1["id"]) }
      @logger.error("#{row["direction"]}: #{row["source_id"]} dropped (#{error.message})")

      route = row["direction"] == "max_to_tg" ? "from Max to Telegram" : "from Telegram to Max"
      @notify.call("A message #{route} could not be delivered and was skipped: #{error.message[0, 300]}")
    rescue ApiError => e
      @logger.error("worker: notice not sent: #{e.message}")
    end

    def backoff(row, error)
      (error.retry_after if error.is_a?(ApiError)) || 2**row["attempts"].clamp(0, 8)
    end

    def topic_gone?(error) = error.is_a?(ApiError) && error.topic_gone?

    def log_level(error) = error.is_a?(ApiError) && error.retryable? ? :warn : :error
  end
end
