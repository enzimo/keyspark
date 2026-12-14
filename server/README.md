# Keyspark's sync server

A small server of your own that keeps Keyspark's settings record for your
computers: the key that opens it, whether Google suggestions are on, and how
often you open each app. It's one Python file with no dependencies
(Python 3.9 or later) and keeps its state in one JSON file.

## Run it

```sh
export KEYSPARK_SYNC_PASSWORD='a long passphrase you will type to approve computers'
python3 server/keyspark_sync.py serve \
  --data ~/.keyspark-sync \
  --host 0.0.0.0 --port 8787 \
  --public-url https://sync.example.com
```

- `--public-url` is the address your computers use to reach the server. Approval links point there, and Keyspark only opens approval links on the server you typed.
- `--password-file FILE` can be used instead of the environment variable (`NANOLIGHT_SYNC_PASSWORD` is also accepted as a fallback).
- `--name "Home Server"` sets what Keyspark shows after "Synced with".

Then, in Keyspark's Settings, type the address under **Sync Across Macs** and choose **Connect**. Your browser opens the server's approval page. Check that it shows the same code as Keyspark, enter the password, and choose **Approve**. Each computer gets a key of its own.

## HTTPS

The keys travel in an `Authorization` header, so use HTTPS anywhere but your own machine:

- **Caddy** in front of the server: `sync.example.com { reverse_proxy 127.0.0.1:8787 }`. Run the server with `--host 127.0.0.1`.
- **Tailscale**: `tailscale serve --bg 8787` gives the server an `https://<machine>.<tailnet>.ts.net` address. Use that as `--public-url`.

On the Mac, Keyspark allows plain `http://` only to local addresses: `localhost`, IP addresses and `.local` names. A plain-HTTP address on any other host fails to connect.

## Manage computers

```sh
python3 server/keyspark_sync.py --data ~/.keyspark-sync devices      # who is signed in
python3 server/keyspark_sync.py --data ~/.keyspark-sync revoke <id>  # sign one out (or: revoke all)
```

A revoked computer is told it was signed out the next time it syncs. Revoking works while the server is running.

## Keep it running

An example systemd unit (`/etc/systemd/system/keyspark-sync.service`):

```ini
[Unit]
Description=Keyspark sync server
After=network-online.target

[Service]
User=keyspark
ExecStart=/usr/bin/python3 /opt/keyspark/server/keyspark_sync.py --data /var/lib/keyspark-sync serve --host 127.0.0.1 --port 8787 --public-url https://sync.example.com --password-file /etc/keyspark-sync/password
Restart=on-failure

[Install]
WantedBy=multi-user.target
```

Back up `state.json` in the data folder to keep the settings. It holds the record and hashes of the computers' keys, never the keys themselves.

## What it speaks

| Request | What it does |
| --- | --- |
| `POST /v1/device/start` | Starts a sign-in: a device code, a code to compare, and the approval link |
| `GET /approve?code=…`, `POST /approve` | The approval page, where the password lets the computer in |
| `POST /v1/device/poll` | `pending`, `ok` with the computer's key, `denied` or `expired` |
| `POST /v1/keys/revoke` | Forgets the calling computer's key |
| `GET /v1/sync/<collection>` | The records, each with its `version` |
| `POST /v1/sync/<collection>` | Writes records. A record sent with `base_version` is written only if the stored version still matches; otherwise the server answers `409` with what it holds |
| `GET /healthz` | `{"ok": true}` |

Limits: 1 MB per request, 100 records per collection, 256 KB per record. Pending sign-ins live in memory and expire after 10 minutes. Each wrong password in the last 10 minutes slows the next attempt by a second, up to 30 seconds.

Tests: `python3 server/test_keyspark_sync.py` runs every request above over real HTTP.
