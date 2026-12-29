require "logger"

module Ferry
  class QueueMonitor
    INTERVAL = 30  # Seconds between checks
    LIMIT = 600    # Seconds without progress

    def initialize(store:, notify:, logger: Logger.new($stdout))
      @store = store
      @notify = notify
      @logger = logger
      @since = {}
      @alerted = {}
    end

    def start
      Thread.new do
        loop do
          begin
            check
          rescue StandardError => e
            @logger.error("queue monitor: #{e.class}: #{e.message}")
          end
          sleep INTERVAL
        end
      end
    end

    def check(now = Process.clock_gettime(Process::CLOCK_MONOTONIC))
      heads = @store.queue_heads
      @since = heads.to_h { |row| [row["id"], @since.fetch(row["id"], now)] }
      stalled = heads.select { |row| now - @since.fetch(row["id"]) >= LIMIT }
      { "tg_to_max" => "Telegram → MAX", "max_to_tg" => "MAX → Telegram" }.each do |direction, route|
        blocked = stalled.select { _1["direction"] == direction }
        if blocked.any? && !@alerted[direction]
          error = blocked.first["last_error"]&.slice(0, 300)
          message = "Ferry: #{route} stalled for at least 10 minutes. Pending in stalled queues: #{blocked.sum { _1["pending"] }}."
          message += " Last error: #{error}" if error
          @alerted[direction] = notify(message)
        elsif blocked.empty? && @alerted[direction]
          @alerted.delete(direction) if notify("Ferry: #{route} queues are no longer stalled.")
        end
      end
    end

    private

    def notify(message)
      @logger.warn(message)
      @notify.call(message)
      true
    rescue StandardError => e
      @logger.error("queue notification failed: #{e.class}: #{e.message}")
      false
    end
  end
end
