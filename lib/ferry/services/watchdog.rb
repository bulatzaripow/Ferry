require "logger"

require_relative "../clients/telegram"

module Ferry
  class Watchdog
    INTERVAL = 300

    def initialize(telegram:, max:, config:, logger: Logger.new($stdout), interval: INTERVAL, clock: -> { Time.now.to_i })
      @telegram = telegram
      @max = max
      @config = config
      @logger = logger
      @interval = interval
      @clock = clock
    end

    def start
      @thread = Thread.new do
        loop do
          check
          sleep @interval
        end
      end
    end

    def stop = @thread&.kill

    def check
      guard("telegram") { check_telegram }
      guard("max") { check_max }
    end

    private

    def check_telegram
      url = "#{@config.public_url}/telegram"
      info = @telegram.webhook_info

      if info["url"] != url
        @logger.warn("watchdog: telegram webhook is #{info["url"].to_s.empty? ? "missing" : "#{info["url"]}"}, setting #{url}")
        @telegram.set_webhook(url: url, secret: @config.tg_webhook_secret, drop_pending: false)
      elsif wrong_updates?(info)
        @logger.warn("watchdog: telegram webhook has outdated update types, setting #{url}")
        @telegram.set_webhook(url: url, secret: @config.tg_webhook_secret, drop_pending: false)
      elsif info["last_error_message"] && info["last_error_date"].to_i > @clock.call - 2 * @interval
        @logger.warn("watchdog: telegram can't deliver updates: #{info["last_error_message"]}")
      end
    end

    def wrong_updates?(info)
      info["allowed_updates"] && info["allowed_updates"] != Telegram::ALLOWED_UPDATES
    end

    def check_max
      url = "#{@config.public_url}/max"
      return if @max.subscriptions.any? { _1["url"] == url }

      @logger.warn("watchdog: max subscription is missing, subscribing #{url}")
      @max.subscribe(url: url, secret: @config.max_webhook_secret)
    end

    def guard(name)
      yield
    rescue StandardError => e
      @logger.error("watchdog: #{name}: #{e.class}: #{e.message}")
    end
  end
end
