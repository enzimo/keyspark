#!/usr/bin/env python3
"""Keyspark's sync server: a small private server of your own that keeps
Keyspark's settings record and lets each of your computers sign in to it.

Python 3.9 or later, the standard library alone. One file, one JSON state
file. Run it where your computers can reach it (your network, a VPS, a
Tailscale node), preferably behind HTTPS:

    KEYSPARK_SYNC_PASSWORD='a long passphrase' \\
        python3 keyspark_sync.py serve --data ~/.keyspark-sync \\
        --host 0.0.0.0 --port 8787 --public-url https://sync.example.com

In Keyspark's Settings, type the server's address and choose Connect. Your
browser opens this server's approval page, where the password above lets
that computer in. See server/README.md.

Endpoints (what Keyspark's src/account.zig speaks):

    POST /v1/device/start   {"device_label"}  -> device_code, approval link
    POST /v1/device/poll    {"device_code"}   -> pending | ok + api_key | expired | denied
    GET  /approve?code=...                    -> the approval page (HTML)
    POST /approve                             -> password checked, device let in
    POST /v1/keys/revoke    (Bearer)          -> this computer's key forgotten
    GET  /v1/sync/<coll>    (Bearer)          -> {"records": [{id, body, version}]}
    POST /v1/sync/<coll>    (Bearer)          -> conditional on base_version, else 409
    GET  /healthz                             -> ok
"""
from __future__ import annotations

import argparse
import hashlib
import hmac
import html
import json
import os
import re
import secrets
import sys
import tempfile
import threading
import time
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

MAX_BODY = 1 << 20  # 1 MB per request
MAX_RECORDS = 100  # per collection
MAX_RECORD_BYTES = 256 * 1024
DEVICE_TTL = 600  # seconds to approve a sign-in
POLL_INTERVAL = 3
MAX_PENDING = 50
COLLECTION_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
RECORD_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,128}$")
USER_CODE_ALPHABET = "BCDFGHJKLMNPQRSTVWXZ23456789"


def now() -> int:
    return int(time.time())


def digest(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


class Store:
    """The server's state, kept in one JSON file, written atomically.

    keys:     sha256(api_key) -> {id, label, created, last_seen}
    records:  collection -> id -> {body, version, updated_at, deleted}
    Pending sign-ins stay in memory: a restart only asks for them again.
    """

    def __init__(self, path: str):
        self.path = path
        self.lock = threading.Lock()
        self.state = {"keys": {}, "records": {}}
        self.seen: int | None = None  # the file's mtime when last read or written
        self.refresh()

    def _mtime(self) -> int | None:
        try:
            return os.stat(self.path).st_mtime_ns
        except FileNotFoundError:
            return None

    def refresh(self) -> None:
        """Reads the file again if something else changed it (`revoke`
        from the command line while the server runs). Call with the lock."""
        m = self._mtime()
        if m is None or m == self.seen:
            return
        with open(self.path, "r", encoding="utf-8") as f:
            loaded = json.load(f)
        if not isinstance(loaded, dict):
            raise ValueError(f"{self.path}: not a Keyspark sync state file")
        self.state["keys"] = dict(loaded.get("keys") or {})
        self.state["records"] = dict(loaded.get("records") or {})
        self.seen = m

    def save(self) -> None:
        """Written to a temporary file, flushed, then renamed over the old
        one: a crash leaves the old state or the new, never half of one."""
        folder = os.path.dirname(self.path) or "."
        fd, tmp = tempfile.mkstemp(prefix=".state-", dir=folder)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(self.state, f, separators=(",", ":"))
                f.flush()
                os.fsync(f.fileno())
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.path)
            self.seen = self._mtime()
        except BaseException:
            try:
                os.unlink(tmp)
            except FileNotFoundError:
                pass
            raise


class Server:
    def __init__(self, store: Store, password: str, public_url: str, name: str):
        self.store = store
        self.password = password
        self.public_url = public_url.rstrip("/")
        self.name = name
        self.pending: dict[str, dict] = {}  # device_code -> {...}
        self.failures: list[float] = []  # wrong passwords, for slowing guesses

    # ----- sign-in (the device flow) -----

    def start(self, label: str) -> dict:
        with self.store.lock:
            self._expire()
            if len(self.pending) >= MAX_PENDING:
                raise ApiError(HTTPStatus.TOO_MANY_REQUESTS, "too many sign-ins waiting")
            device_code = secrets.token_hex(32)  # 64 characters
            user_code = "".join(secrets.choice(USER_CODE_ALPHABET) for _ in range(8))
            user_code = f"{user_code[:4]}-{user_code[4:]}"
            self.pending[device_code] = {
                "user_code": user_code,
                "label": label[:64] or "Keyspark",
                "expires": now() + DEVICE_TTL,
                "status": "pending",
                "api_key": None,
            }
        return {
            "device_code": device_code,
            "user_code": user_code,
            "verification_uri_complete": f"{self.public_url}/approve?code={user_code}",
            "interval": POLL_INTERVAL,
            "expires_in": DEVICE_TTL,
        }

    def poll(self, device_code: str) -> dict:
        with self.store.lock:
            self._expire()
            p = self.pending.get(device_code)
            if p is None:
                return {"status": "expired"}
            if p["status"] == "pending":
                return {"status": "pending"}
            # Approved or denied: told once, then forgotten.
            del self.pending[device_code]
            if p["status"] == "denied":
                return {"status": "denied"}
            return {"status": "ok", "api_key": p["api_key"], "name": self.name}

    def find_pending(self, user_code: str) -> tuple[str, dict] | None:
        user_code = user_code.strip().upper()
        with self.store.lock:
            self._expire()
            for code, p in self.pending.items():
                if p["status"] == "pending" and hmac.compare_digest(p["user_code"], user_code):
                    return code, dict(p)
        return None

    def decide(self, user_code: str, password: str, approve: bool) -> str:
        """The approval page's answer: 'approved', 'denied', 'wrong' or 'gone'."""
        self._slow_down()
        found = self.find_pending(user_code)
        if found is None:
            return "gone"
        if not hmac.compare_digest(password.encode(), self.password.encode()):
            with self.store.lock:
                self.failures.append(time.monotonic())
            return "wrong"
        device_code, p = found
        with self.store.lock:
            live = self.pending.get(device_code)
            if live is None or live["status"] != "pending":
                return "gone"
            if not approve:
                live["status"] = "denied"
                return "denied"
            api_key = "nls_" + secrets.token_urlsafe(32)
            self.store.refresh()
            self.store.state["keys"][digest(api_key)] = {
                "id": secrets.token_hex(4),
                "label": p["label"],
                "created": now(),
                "last_seen": now(),
            }
            self.store.save()
            live["status"] = "approved"
            live["api_key"] = api_key
        return "approved"

    def _slow_down(self) -> None:
        """Each wrong password in the last 10 minutes adds a second's wait
        (up to 30) to the next try: guessing a decent passphrase is hopeless."""
        cutoff = time.monotonic() - 600
        with self.store.lock:
            self.failures = [t for t in self.failures if t > cutoff]
            wait = min(len(self.failures), 30)
        if wait:
            time.sleep(wait)

    def _expire(self) -> None:
        t = now()
        for code in [c for c, p in self.pending.items() if p["expires"] < t]:
            del self.pending[code]

    # ----- keys -----

    def authenticate(self, header: str | None) -> str:
        if not header or not header.startswith("Bearer "):
            raise ApiError(HTTPStatus.UNAUTHORIZED, "sign in first")
        h = digest(header[len("Bearer "):].strip())
        with self.store.lock:
            self.store.refresh()
            key = self.store.state["keys"].get(h)
            if key is None:
                raise ApiError(HTTPStatus.UNAUTHORIZED, "this key was revoked")
            # last_seen is kept to the hour: no write on every request.
            if now() - key.get("last_seen", 0) > 3600:
                key["last_seen"] = now()
                self.store.save()
        return h

    def revoke(self, h: str) -> None:
        with self.store.lock:
            self.store.refresh()
            if self.store.state["keys"].pop(h, None) is not None:
                self.store.save()

    # ----- records -----

    def records(self, collection: str) -> dict:
        with self.store.lock:
            coll = self.store.state["records"].get(collection, {})
            return {
                "records": [
                    {
                        "id": rid,
                        "body": r["body"],
                        "version": r["version"],
                        "updated_at": r["updated_at"],
                        "deleted": r.get("deleted", False),
                    }
                    for rid, r in sorted(coll.items())
                ]
            }

    def put(self, collection: str, payload: object) -> tuple[HTTPStatus, dict]:
        if not isinstance(payload, dict) or not isinstance(payload.get("records"), list):
            raise ApiError(HTTPStatus.BAD_REQUEST, "expected {\"records\": [...]}")
        incoming = payload["records"]
        if not 1 <= len(incoming) <= MAX_RECORDS:
            raise ApiError(HTTPStatus.BAD_REQUEST, f"1 to {MAX_RECORDS} records at a time")
        clean = []
        for r in incoming:
            if not isinstance(r, dict) or not isinstance(r.get("id"), str) or not RECORD_ID_RE.match(r["id"]):
                raise ApiError(HTTPStatus.BAD_REQUEST, "each record needs an id of letters, digits, . _ -")
            deleted = bool(r.get("deleted", False))
            body = r.get("body")
            if not deleted and not isinstance(body, str):
                raise ApiError(HTTPStatus.BAD_REQUEST, f"record {r['id']}: body must be a string")
            if body is not None and len(body.encode()) > MAX_RECORD_BYTES:
                raise ApiError(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, f"record {r['id']} is too large")
            base = r.get("base_version")
            if base is not None and (not isinstance(base, int) or isinstance(base, bool) or base < 0):
                raise ApiError(HTTPStatus.BAD_REQUEST, f"record {r['id']}: base_version must be a whole number")
            clean.append((r["id"], body if not deleted else None, deleted, base))
        with self.store.lock:
            self.store.refresh()
            coll = self.store.state["records"].setdefault(collection, {})
            # All or nothing: every base_version is checked before any write.
            # A record that isn't there yet is at version 0.
            stale = [
                rid for rid, _, _, base in clean
                if base is not None and coll.get(rid, {}).get("version", 0) != base
            ]
            if stale:
                current = [
                    {"id": rid, "body": coll[rid]["body"], "version": coll[rid]["version"], "deleted": coll[rid].get("deleted", False)}
                    for rid in stale if rid in coll
                ]
                return HTTPStatus.CONFLICT, {"error": "conflict", "records": current}
            new_ids = {rid for rid, *_ in clean} - coll.keys()
            if len(coll) + len(new_ids) > MAX_RECORDS:
                raise ApiError(HTTPStatus.INSUFFICIENT_STORAGE, f"at most {MAX_RECORDS} records per collection")
            out = []
            for rid, body, deleted, _ in clean:
                version = coll.get(rid, {}).get("version", 0) + 1
                coll[rid] = {"body": body, "version": version, "updated_at": now(), "deleted": deleted}
                out.append({"id": rid, "version": version})
            self.store.save()
        return HTTPStatus.OK, {"records": out}


class ApiError(Exception):
    def __init__(self, status: HTTPStatus, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


PAGE = """<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title}</title><style>
body{{font:15px/1.45 -apple-system,system-ui,sans-serif;max-width:30rem;margin:12vh auto;padding:0 1.2rem;color:#222}}
h1{{font-size:1.35rem}} code{{font-size:1.2rem;letter-spacing:.08em}}
input{{font:inherit;padding:.5rem;width:100%;box-sizing:border-box;margin:.4rem 0 1rem}}
button{{font:inherit;padding:.5rem 1rem;margin-right:.5rem}}
.note{{color:#666;font-size:.9rem}}
@media (prefers-color-scheme:dark){{body{{background:#1c1c1e;color:#eee}}.note{{color:#aaa}}}}
</style></head><body>{body}</body></html>"""


def page(title: str, body: str) -> bytes:
    return PAGE.format(title=html.escape(title), body=body).encode()


class Handler(BaseHTTPRequestHandler):
    server_version = "KeysparkSync/1"
    sync: Server  # set on the class by make_server

    # Quiet, one line per request, never a query string (it holds codes).
    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write("%s %s\n" % (self.log_date_time_string(), fmt % args))

    def log_request(self, code="-", size="-") -> None:
        path = urlsplit(self.path).path
        self.log_message('"%s %s" %s', self.command, path, str(code))

    # ----- plumbing -----

    def _body(self) -> bytes:
        length = int(self.headers.get("Content-Length") or 0)
        if length > MAX_BODY:
            raise ApiError(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, "request too large")
        return self.rfile.read(length) if length > 0 else b""

    def _json_body(self) -> object:
        raw = self._body()
        try:
            return json.loads(raw or b"{}")
        except ValueError:
            raise ApiError(HTTPStatus.BAD_REQUEST, "not JSON")

    def _send(self, status: int, body: bytes, kind: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        if kind.startswith("text/html"):
            self.send_header("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'")
            self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        self.wfile.write(body)

    def _json(self, status: int, obj: object) -> None:
        self._send(status, json.dumps(obj).encode(), "application/json")

    def _route(self, method: str) -> None:
        url = urlsplit(self.path)
        try:
            self._dispatch(method, url.path, parse_qs(url.query))
        except ApiError as e:
            self._json(e.status, {"error": e.message})
        except Exception as e:  # noqa: BLE001 - a bad request must not take the server down
            self.log_message("error: %r", e)
            self._json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": "server error"})

    def do_GET(self) -> None:  # noqa: N802
        self._route("GET")

    def do_POST(self) -> None:  # noqa: N802
        self._route("POST")

    # ----- routes -----

    def _dispatch(self, method: str, path: str, query: dict) -> None:
        s = self.sync
        if path == "/healthz" and method == "GET":
            return self._json(HTTPStatus.OK, {"ok": True, "name": s.name})
        if path == "/v1/device/start" and method == "POST":
            body = self._json_body()
            label = body.get("device_label", "") if isinstance(body, dict) else ""
            return self._json(HTTPStatus.OK, s.start(label if isinstance(label, str) else ""))
        if path == "/v1/device/poll" and method == "POST":
            body = self._json_body()
            code = body.get("device_code") if isinstance(body, dict) else None
            if not isinstance(code, str):
                raise ApiError(HTTPStatus.BAD_REQUEST, "device_code missing")
            return self._json(HTTPStatus.OK, s.poll(code))
        if path == "/approve" and method == "GET":
            return self._approve_page((query.get("code") or [""])[0])
        if path == "/approve" and method == "POST":
            return self._approve_post()
        if path == "/v1/keys/revoke" and method == "POST":
            s.revoke(s.authenticate(self.headers.get("Authorization")))
            return self._json(HTTPStatus.OK, {"ok": True})
        m = re.fullmatch(r"/v1/sync/([^/]+)", path)
        if m:
            collection = m.group(1)
            if not COLLECTION_RE.match(collection):
                raise ApiError(HTTPStatus.NOT_FOUND, "no such collection")
            s.authenticate(self.headers.get("Authorization"))
            if method == "GET":
                return self._json(HTTPStatus.OK, s.records(collection))
            if method == "POST":
                status, out = s.put(collection, self._json_body())
                return self._json(status, out)
        raise ApiError(HTTPStatus.NOT_FOUND, "not found")

    def _approve_page(self, code: str) -> None:
        found = self.sync.find_pending(code)
        if found is None:
            body = "<h1>This sign-in has expired</h1><p>Choose Connect in Keyspark's Settings again.</p>"
            return self._send(HTTPStatus.NOT_FOUND, page("Keyspark Sync", body), "text/html; charset=utf-8")
        _, p = found
        body = (
            f"<h1>Let “{html.escape(p['label'])}” sync with {html.escape(self.sync.name)}?</h1>"
            f"<p>Check that Keyspark shows the same code: <code>{html.escape(p['user_code'])}</code></p>"
            '<form method="post" action="/approve">'
            f'<input type="hidden" name="code" value="{html.escape(p["user_code"])}">'
            '<label>Server password<input type="password" name="password" autocomplete="current-password" autofocus required></label>'
            '<button name="action" value="approve" type="submit">Approve</button>'
            '<button name="action" value="deny" type="submit" formnovalidate>Deny</button>'
            "</form>"
            '<p class="note">The computer gets a key of its own; it can sign out, or you can revoke it on the server.</p>'
        )
        self._send(HTTPStatus.OK, page("Keyspark Sync", body), "text/html; charset=utf-8")

    def _approve_post(self) -> None:
        form = parse_qs(self._body().decode("utf-8", "replace"))
        code = (form.get("code") or [""])[0]
        password = (form.get("password") or [""])[0]
        action = (form.get("action") or ["approve"])[0]
        result = self.sync.decide(code, password, action == "approve")
        if result == "wrong":
            return self._approve_page_wrong(code)
        text = {
            "approved": "<h1>Approved</h1><p>Keyspark is syncing. You can close this page.</p>",
            "denied": "<h1>Denied</h1><p>That computer was not let in.</p>",
            "gone": "<h1>This sign-in has expired</h1><p>Choose Connect in Keyspark's Settings again.</p>",
        }[result]
        status = HTTPStatus.OK if result in ("approved", "denied") else HTTPStatus.NOT_FOUND
        self._send(status, page("Keyspark Sync", text), "text/html; charset=utf-8")

    def _approve_page_wrong(self, code: str) -> None:
        body = (
            "<h1>Wrong password</h1>"
            f'<p><a href="/approve?code={html.escape(code)}">Try again</a></p>'
        )
        self._send(HTTPStatus.FORBIDDEN, page("Keyspark Sync", body), "text/html; charset=utf-8")


def make_server(data: str, password: str, host: str, port: int, public_url: str | None, name: str) -> ThreadingHTTPServer:
    os.makedirs(data, mode=0o700, exist_ok=True)
    store = Store(os.path.join(data, "state.json"))
    httpd = ThreadingHTTPServer((host, port), Handler)
    actual_port = httpd.server_address[1]
    url = public_url or f"http://{'127.0.0.1' if host in ('0.0.0.0', '') else host}:{actual_port}"
    handler = type("BoundHandler", (Handler,), {"sync": Server(store, password, url, name)})
    httpd.RequestHandlerClass = handler
    httpd.daemon_threads = True
    return httpd


def read_password(args: argparse.Namespace) -> str:
    if args.password_file:
        with open(args.password_file, "r", encoding="utf-8") as f:
            pw = f.read().strip()
    else:
        pw = os.environ.get("KEYSPARK_SYNC_PASSWORD") or os.environ.get("NANOLIGHT_SYNC_PASSWORD", "")
    if len(pw) < 8:
        sys.exit("Set a password of 8 characters or more: KEYSPARK_SYNC_PASSWORD, or --password-file.")
    return pw


def cmd_serve(args: argparse.Namespace) -> None:
    httpd = make_server(args.data, read_password(args), args.host, args.port, args.public_url, args.name)
    url = httpd.RequestHandlerClass.sync.public_url  # type: ignore[attr-defined]
    print(f"Keyspark sync server on {args.host}:{httpd.server_address[1]}; approval pages at {url}", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()


def cmd_devices(args: argparse.Namespace) -> None:
    store = Store(os.path.join(args.data, "state.json"))
    keys = store.state["keys"]
    if not keys:
        print("No computers are signed in.")
    for k in sorted(keys.values(), key=lambda k: k["created"]):
        seen = time.strftime("%Y-%m-%d %H:%M", time.localtime(k.get("last_seen", 0)))
        print(f"{k['id']}  {k['label']:<24}  last seen {seen}")


def cmd_revoke(args: argparse.Namespace) -> None:
    store = Store(os.path.join(args.data, "state.json"))
    with store.lock:
        keys = store.state["keys"]
        gone = [h for h, k in keys.items() if args.id == "all" or k["id"] == args.id]
        if not gone:
            sys.exit(f"No signed-in computer has the id {args.id}.")
        for h in gone:
            del keys[h]
        store.save()
    print(f"Revoked {len(gone)} key(s).")


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(description="Keyspark's private sync server")
    p.add_argument("--data", default=os.path.expanduser("~/.keyspark-sync"), help="folder for state.json (default ~/.keyspark-sync)")
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("serve", help="run the server")
    s.add_argument("--host", default="127.0.0.1", help="address to listen on (0.0.0.0 for every interface)")
    s.add_argument("--port", type=int, default=8787)
    s.add_argument("--public-url", help="the address computers reach it at, for approval links (e.g. https://sync.example.com)")
    s.add_argument("--name", default="Keyspark Sync", help="what Keyspark shows it as")
    s.add_argument("--password-file", help="file holding the approval password (else $KEYSPARK_SYNC_PASSWORD)")
    s.set_defaults(func=cmd_serve)
    d = sub.add_parser("devices", help="list the signed-in computers")
    d.set_defaults(func=cmd_devices)
    r = sub.add_parser("revoke", help="sign a computer out (an id from `devices`, or all)")
    r.add_argument("id")
    r.set_defaults(func=cmd_revoke)
    args = p.parse_args(argv)
    args.func(args)


if __name__ == "__main__":
    main()
