require "logger"
require_relative "lib/ferry"

config = Ferry::Config.from_env
$stdout.sync = true
logger = Logger.new($stdout, level: config.log_level, progname: "ferry")

db = Ferry::DB.connect(config.db_path)
store = Ferry::Store.new(db)
logger.info("Database opened: #{File.expand_path(config.db_path)}")
logger.info("Database schema version: #{db.get_first_value('PRAGMA user_version')}")
logger.info("Pending messages: #{store.pending_count}")

telegram = Ferry::Telegram.new(config.tg_token, config.tg_group_id)
max = Ferry::Max.new(config.max_token, certs_dir: config.certs_dir)
notify = ->(text) { telegram.send_private(chat_id: config.tg_owner_id, text:) }

courier = Ferry::Courier.new(store:, telegram:, max:, logger:)
worker = Ferry::Worker.new(store:, courier:, logger:, notify:)
relay = Ferry::Relay.new(store:, worker:, owner_id: config.tg_owner_id, group_id: config.tg_group_id, logger:)
worker.start
Ferry::QueueMonitor.new(store:, notify:, logger:).start
logger.info("Delivery worker and queue monitor started")

if config.public_url
  Ferry::Watchdog.new(telegram:, max:, config:, logger:).start
  logger.info("Webhook watchdog started")
else
  logger.warn("PUBLIC_URL is not set: webhook watchdog is off")
end

if config.backup_enabled
  Ferry::Backup.new(store:, telegram:, logger:, owner_id: config.tg_owner_id, hour: config.backup_hour,
                    period: config.backup_period, marker_path: File.join(File.dirname(config.db_path), "last_backup")).start
  logger.info("Backups enabled: #{config.backup_period}")
else
  logger.info("Backups disabled")
end

Ferry::App.set :config, config
Ferry::App.set :store, store
Ferry::App.set :relay, relay
Ferry::App.set :worker, worker
run Ferry::App
