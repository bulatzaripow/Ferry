# Ferry

Bridges Max and Telegram in both directions.

## Run on a server

You need a server with Docker, a domain pointing to it, and open ports 80 and 443.

1. **Telegram:** create a group, enable topics (forum mode), add your bot and make it an admin with the "Manage topics" right.
2. **Max:** create a bot and add it to the Max groups you want to forward.
3. **Configure:**
   ```
   cp .env.example .env
   ```
   Fill in `.env`: both bot tokens, the Telegram group id (starts with `-100`), your Telegram user id, `DOMAIN`, `PUBLIC_URL` and two webhook secrets (5-256 chars: letters, digits, `_`, `-`).
4. **Get the Max certificate** (Max API uses the Russian Trusted CA):
   ```
   curl -o certs/russian_trusted_root_ca.pem https://gu-st.ru/content/lending/russian_trusted_root_ca_pem.crt
   ```
   If you still get TLS errors, also put the issuing certificate from https://www.gosuslugi.ru/crt into `certs/`.
5. **Start:** Make sure `./data` and any existing `ferry.db` are writable by the container user `ferry`. Compose mounts this directory at `/app/data`.
   ```
   docker compose up -d --build
   curl https://YOUR_DOMAIN/health
   ```
6. **Subscribe the webhooks** (once; repeat if the server was down for more than 8 hours, Max drops the subscription):
   ```
   docker compose run --rm ferry bin/subscribe
   ```
   Registration preserves pending Telegram updates. Only use `bin/subscribe --drop-pending` to explicitly discard them.

The app also checks both subscriptions every 5 minutes and registers them again if they are missing (without dropping anything). It logs `watchdog: ...` lines when it repairs something or when Telegram reports delivery errors.

Logs: `docker compose logs -f ferry`.

## Message archive

Every message received from Max and from the bridged Telegram group is saved in the `messages` table for 30 days, including the ones that are not forwarded. Files themselves are not stored, only the references that came with the message.

## Health check

Run `curl -f https://YOUR_DOMAIN/health`. HTTP 503 means the delivery worker stopped or SQLite cannot read the queue. Docker marks failed checks unhealthy. An unexpected worker crash terminates the process so Compose can restart it.

Every 30 seconds Ferry checks the first pending item for each chat and direction. After 10 minutes without progress it alerts the owner once per affected direction and sends a recovery notice when the blockage clears. Monitoring timers reset on restart. If Telegram is unreachable, check the logs.

A message that Telegram or Max rejects for good (not a network, rate limit or access problem) is skipped after 5 attempts, so that it does not block the ones behind it. The bot tells you in the private chat; the text stays in the message archive.

## Backups

Open the bot in Telegram and press **Start** once to allow private notices and backups. Configure backups in `.env` and recreate the container with `docker compose up -d ferry`.

- `BACKUP_ENABLED=true` enables backups by default. Set it to `false` before upgrading if you previously disabled backups in the menu. Old menu choices are ignored.
- `BACKUP_PERIOD=day` accepts `hour`, `6hours`, `day`, `week` or `month`.
- `BACKUP_HOUR=0` sets the earliest UTC hour (0–23) for daily and longer periods.

Ferry checks every 10 minutes and attempts to notify the owner after an hour of failed backups. The last successful backup time stays in SQLite.

The copy contains your messages and is not encrypted. Telegram accepts files from bots up to 50 MB.

To restore, put the downloaded file next to `docker-compose.yml` and run (with its real date):

```
gunzip ferry-2026-01-01.db.gz
docker compose stop ferry
docker compose run --rm -v "$PWD:/restore:ro" ferry sh -c 'cp /restore/ferry-2026-01-01.db /app/data/ferry.db && rm -f /app/data/ferry.db-wal /app/data/ferry.db-shm'
docker compose start ferry
```

## Develop

```
bundle install
bundle exec rake test
```

## Limitations

- Repeated webhooks are ignored while the message ID remains in the 30-day archive. A crash between remote delivery and queue deletion can still cause duplicates.
- Files from Telegram are limited to 20 MB; files from Max to 10 MB for photos and 50 MB for everything else (Bot API limits). A bigger file is not forwarded, and only the sender gets a warning.
- Max video circles cannot be forwarded. Ferry groups up to 10 compatible attachments per Telegram album and waits 5 seconds to collect Telegram album items for Max. Late items may arrive separately.
