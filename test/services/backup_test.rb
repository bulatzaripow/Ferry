require_relative "../test_helper"
require "logger"
require "stringio"
require "ferry/persistence/db"
require "ferry/persistence/store"
require "ferry/clients/api_error"
require "ferry/services/backup"

class BackupTest < Minitest::Test
  class Telegram
    attr_reader :sent, :notices
    attr_accessor :error

    def initialize = @sent = []

    def send_private(chat_id:, text:)
      (@notices ||= []) << [chat_id, text]
    end

    def send_document(chat_id:, io:, filename:)
      raise error if error

      @sent << { chat_id: chat_id, filename: filename, bytes: io.read }
    end
  end

  def setup
    @dir = Dir.mktmpdir
    @db = Ferry::DB.connect(File.join(@dir, "ferry.db"))
    @store = Ferry::Store.new(@db)
    @telegram = Telegram.new
    @log = StringIO.new
    @now = Time.utc(2026, 12, 8, 5)
  end

  def teardown
    @db.close
    FileUtils.remove_entry(@dir)
  end

  def test_sends_a_compressed_copy_of_the_database_to_the_owner
    archive("hello", @now.to_i)

    backup.check

    sent = @telegram.sent.fetch(0)
    assert_equal [42, "ferry-2026-12-08.db.gz"], sent.values_at(:chat_id, :filename)
    assert_equal ["hello"], messages_in(sent[:bytes])
  end

  def test_copy_has_no_expired_messages
    archive("expired", @now.to_i - Ferry::Store::MESSAGE_TTL - 1)

    backup.check

    assert_empty messages_in(@telegram.sent.fetch(0)[:bytes])
  end

  def test_sends_once_a_day_even_after_a_restart
    backup.check
    backup.check

    assert_equal 1, @telegram.sent.size

    @now += 24 * 3600
    backup.check

    assert_equal 2, @telegram.sent.size
  end

  def test_waits_for_the_configured_hour
    backup(hour: 6).check

    assert_empty @telegram.sent

    @now += 3600
    backup(hour: 6).check

    assert_equal 1, @telegram.sent.size
  end

  def test_sends_as_often_as_chosen
    {
      "hour"   => [Time.utc(2026, 12, 8, 6, 59), Time.utc(2026, 12, 8, 7)],
      "6hours" => [Time.utc(2026, 12, 8, 11, 59), Time.utc(2026, 12, 8, 12)],
      "week"   => [Time.utc(2026, 12, 14, 23), Time.utc(2026, 12, 15)],
      "month"  => [Time.utc(2027, 1, 7, 23), Time.utc(2027, 1, 8)]
    }.each do |period, (early, due)|
      @db.execute("DELETE FROM settings WHERE name = 'last_backup'")
      @telegram.sent.clear
      @period = period

      [Time.utc(2026, 12, 8, 6, 30), early].each do |time|
        @now = time
        backup.check
      end

      assert_equal 1, @telegram.sent.size, period

      @now = due
      backup.check

      assert_equal 2, @telegram.sent.size, period
    end
  end

  def test_short_periods_do_not_wait_for_the_configured_hour
    @period = "hour"
    backup(hour: 23).check

    assert_equal "ferry-2026-12-08-0500.db.gz", @telegram.sent.fetch(0)[:filename]
  end

  def test_date_saved_by_the_previous_version_is_understood
    File.write(marker, "2026-12-08")
    backup.check

    assert_empty @telegram.sent

    @now += 86_400
    backup.check

    assert_equal 1, @telegram.sent.size
  end

  def test_prolonged_failure_warns_once
    @telegram.error = Ferry::ApiError.new("too large", code: 400)
    service = backup
    service.check
    assert_nil @telegram.notices
    @now += 3600
    2.times { service.check }
    assert_equal 1, @telegram.notices.size
    assert_equal 42, @telegram.notices.first.first
  end

  def test_failed_send_is_logged_and_retried
    @telegram.error = Ferry::ApiError.new("sendDocument: bot can't initiate conversation", code: 403)
    backup.check

    assert_match "can't initiate conversation", @log.string

    @telegram.error = nil
    backup.check

    assert_equal 1, @telegram.sent.size
  end

  private

  def backup(hour: 0)
    Ferry::Backup.new(store: @store, telegram: @telegram, owner_id: 42, marker_path: marker,
                      hour:, period: @period || "day", logger: Logger.new(@log), clock: -> { @now })
  end

  def marker = File.join(@dir, "last_backup")

  def archive(text, now)
    @store.archive(source: "max", chat_id: -77, message_id: text, author: "Ivan", text: text, payload: {}, now: now)
  end

  def messages_in(gzipped)
    path = File.join(@dir, "restored.db")
    File.binwrite(path, Zlib.gunzip(gzipped))
    db = SQLite3::Database.new(path)
    db.execute("SELECT text FROM messages").flatten
  ensure
    db&.close
  end
end
