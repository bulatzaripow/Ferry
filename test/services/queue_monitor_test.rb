require_relative "../test_helper"
require "ferry"

class QueueMonitorTest < Minitest::Test
  def setup
    @db = Ferry::DB.connect(":memory:")
    @store = Ferry::Store.new(@db)
    @notices = []
    @monitor = Ferry::QueueMonitor.new(store: @store, notify: ->(text) { @notices << text }, logger: Logger.new(nil))
    @store.enqueue(max_chat_id: 1, direction: "tg_to_max", items: [["1", {}], ["2", {}]])
  end

  def teardown = @db.close

  def test_one_alert_and_one_recovery_while_other_chats_continue
    row = @store.due(0).first
    @store.record_failure(row["id"], "403 Forbidden", 900)
    @monitor.check(0)
    @monitor.check(599)
    assert_empty @notices

    @store.enqueue(max_chat_id: 2, direction: "tg_to_max", items: [["3", {}]])
    @monitor.check(600)
    @monitor.check(630)
    assert_equal 1, @notices.size
    assert_includes @notices.first, "Telegram → MAX"
    assert_includes @notices.first, "403 Forbidden"
    assert_includes @notices.first, "queues: 2"

    @store.delete(row["id"])
    @monitor.check(660)
    @monitor.check(690)
    assert_equal 2, @notices.size
    assert_includes @notices.last, "no longer stalled"
  end

  def test_notification_failure_is_retried
    monitor = Ferry::QueueMonitor.new(store: @store, logger: Logger.new(nil), notify: lambda { |text|
      @notices << text
      raise "offline" if @notices.size == 1
    })
    [0, 600, 630, 660].each { monitor.check(_1) }
    assert_equal 2, @notices.size
  end
end
