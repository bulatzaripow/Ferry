require "date"
require "logger"
require "time"
require "tmpdir"
require "zlib"

module Ferry
  class Backup
    INTERVAL = 600      # Seconds between backup checks and retries
    ALERT_AFTER = 3600  # Seconds of failed backup attempts

    def initialize(store:, telegram:, owner_id:, marker_path:, hour:, period:, logger: Logger.new($stdout),
                   interval: INTERVAL, clock: -> { Time.now })
      @store = store
      @telegram = telegram
      @owner_id = owner_id
      @marker_path = marker_path
      @hour = hour
      @period = period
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
      now = @clock.call.utc
      return unless due?(@period, now, last_sent)

      stamp = %w[hour 6hours].include?(@period) ? "%Y-%m-%d-%H%M" : "%Y-%m-%d"
      send_copy(now, "ferry-#{now.strftime(stamp)}.db.gz")
      @store.last_backup = now.iso8601
      @failed_since = @alerted = nil
      @logger.info("backup: sent")
    rescue StandardError => e
      @logger.error("backup: #{e.class}: #{e.message}")
      warn_owner(now) if now
    end

    private

    def warn_owner(now)
      @failed_since ||= now
      return if @alerted || now - @failed_since < ALERT_AFTER

      @telegram.send_private(chat_id: @owner_id, text: "Ferry: backups have failed for at least an hour. Check the server logs.")
      @alerted = true
    rescue StandardError => e
      @logger.error("backup notification failed: #{e.class}: #{e.message}")
    end

    def due?(period, now, last)
      case period
      when "hour"   then !last || now.strftime("%F %H") > last.strftime("%F %H")
      when "6hours" then !last || ([now.to_date, now.hour / 6] <=> [last.to_date, last.hour / 6]).positive?
      else
        now.hour >= @hour && (!last || now.to_date >= next_date(period, last.to_date))
      end
    end

    def next_date(period, date)
      case period
      when "week"  then date + 7
      when "month" then date.next_month
      else date + 1
      end
    end

    def last_sent
      value = @store.last_backup || (File.read(@marker_path).strip if File.exist?(@marker_path))
      return unless value

      value.include?("T") ? Time.iso8601(value).utc : Time.iso8601("#{value}T00:00:00Z")
    end

    def send_copy(now, filename)
      Dir.mktmpdir("ferry-backup") do |dir|
        copy = File.join(dir, "ferry.db")
        @store.snapshot(copy, now.to_i)

        archive = File.join(dir, filename)
        Zlib::GzipWriter.open(archive) { IO.copy_stream(copy, _1) }

        File.open(archive, "rb") { @telegram.send_document(chat_id: @owner_id, io: _1, filename: filename) }
      end
    end
  end
end
