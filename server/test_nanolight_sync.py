"""The sync server over real HTTP: signing in, approving, syncing with
conditional writes, revoking. `python3 server/test_nanolight_sync.py`."""
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import nanolight_sync as ns  # noqa: E402

PASSWORD = "correct horse battery"


class Client:
    def __init__(self, base):
        self.base = base
        self.key = None

    def call(self, method, path, body=None, form=None):
        data, headers = None, {}
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        if form is not None:
            data = urllib.parse.urlencode(form).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        if self.key:
            headers["Authorization"] = f"Bearer {self.key}"
        req = urllib.request.Request(self.base + path, data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                raw = r.read()
                status = r.status
        except urllib.error.HTTPError as e:
            raw = e.read()
            status = e.code
        try:
            return status, json.loads(raw)
        except ValueError:
            return status, raw.decode()

    def sign_in(self, approve=True, password=PASSWORD):
        status, start = self.call("POST", "/v1/device/start", {"device_label": "Test Mac"})
        assert status == 200, start
        code = urllib.parse.parse_qs(urllib.parse.urlsplit(start["verification_uri_complete"]).query)["code"][0]
        status, page = self.call("GET", f"/approve?code={code}")
        assert status == 200 and "Test Mac" in page and code in page, page
        self.call("POST", "/approve", form={"code": code, "password": password, "action": "approve" if approve else "deny"})
        status, poll = self.call("POST", "/v1/device/poll", {"device_code": start["device_code"]})
        if poll.get("status") == "ok":
            self.key = poll["api_key"]
        return start, poll


class ServerTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.httpd = ns.make_server(self.dir.name, PASSWORD, "127.0.0.1", 0, None, "Home Server")
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self.base = f"http://127.0.0.1:{self.httpd.server_address[1]}"

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.dir.cleanup()

    def test_sign_in_is_approved_with_the_password(self):
        c = Client(self.base)
        status, poll = c.call("POST", "/v1/device/poll", {"device_code": "x" * 64})
        self.assertEqual(poll["status"], "expired")
        start, poll = c.sign_in()
        # What Nanolight checks: a 64-character code, a link on this server.
        self.assertEqual(len(start["device_code"]), 64)
        self.assertTrue(start["verification_uri_complete"].startswith(self.base + "/approve?code="))
        self.assertEqual(poll["status"], "ok")
        self.assertEqual(poll["name"], "Home Server")
        self.assertTrue(poll["api_key"].startswith("nls_"))
        # Told once: asking again finds nothing.
        _, again = c.call("POST", "/v1/device/poll", {"device_code": start["device_code"]})
        self.assertEqual(again["status"], "expired")
        # The key itself is never stored, only its hash.
        with open(os.path.join(self.dir.name, "state.json")) as f:
            self.assertNotIn(poll["api_key"], f.read())

    def test_pending_until_approved_and_wrong_password_refused(self):
        c = Client(self.base)
        _, start = c.call("POST", "/v1/device/start", {"device_label": "Test Mac"})
        _, poll = c.call("POST", "/v1/device/poll", {"device_code": start["device_code"]})
        self.assertEqual(poll["status"], "pending")
        code = start["verification_uri_complete"].split("code=")[1]
        status, page = c.call("POST", "/approve", form={"code": code, "password": "wrong password", "action": "approve"})
        self.assertEqual(status, 403)
        _, poll = c.call("POST", "/v1/device/poll", {"device_code": start["device_code"]})
        self.assertEqual(poll["status"], "pending")

    def test_deny(self):
        _, poll = Client(self.base).sign_in(approve=False)
        self.assertEqual(poll["status"], "denied")

    def test_sync_needs_a_key(self):
        status, _ = Client(self.base).call("GET", "/v1/sync/nanolight")
        self.assertEqual(status, 401)
        c = Client(self.base)
        c.key = "nls_made_up"
        status, _ = c.call("GET", "/v1/sync/nanolight")
        self.assertEqual(status, 401)

    def test_records_and_conditional_writes(self):
        a = Client(self.base)
        a.sign_in()
        b = Client(self.base)
        b.sign_in()
        _, page = a.call("GET", "/v1/sync/nanolight")
        self.assertEqual(page, {"records": []})
        # The first write is from version 0.
        status, out = a.call("POST", "/v1/sync/nanolight", {"records": [{"id": "settings", "body": "{\"v\":1}", "base_version": 0}]})
        self.assertEqual(status, 200)
        self.assertEqual(out["records"], [{"id": "settings", "version": 1}])
        # B writes from what it last saw (0, nothing): refused, with what is there.
        status, out = b.call("POST", "/v1/sync/nanolight", {"records": [{"id": "settings", "body": "{\"v\":1,\"b\":1}", "base_version": 0}]})
        self.assertEqual(status, 409)
        self.assertEqual(out["records"][0]["version"], 1)
        self.assertEqual(out["records"][0]["body"], "{\"v\":1}")
        # From version 1, it goes in.
        status, out = b.call("POST", "/v1/sync/nanolight", {"records": [{"id": "settings", "body": "{\"v\":1,\"b\":1}", "base_version": 1}]})
        self.assertEqual((status, out["records"][0]["version"]), (200, 2))
        _, page = a.call("GET", "/v1/sync/nanolight")
        self.assertEqual(page["records"][0]["body"], "{\"v\":1,\"b\":1}")
        self.assertEqual(page["records"][0]["version"], 2)
        # Collections are separate; bad ids and bodies are refused.
        _, other = a.call("GET", "/v1/sync/other")
        self.assertEqual(other["records"], [])
        status, _ = a.call("POST", "/v1/sync/nanolight", {"records": [{"id": "../x", "body": "1"}]})
        self.assertEqual(status, 400)
        status, _ = a.call("POST", "/v1/sync/nanolight", {"records": [{"id": "settings", "body": 5}]})
        self.assertEqual(status, 400)
        status, _ = a.call("GET", "/v1/sync/NOT..valid")
        self.assertEqual(status, 404)

    def test_state_survives_a_restart(self):
        a = Client(self.base)
        a.sign_in()
        a.call("POST", "/v1/sync/nanolight", {"records": [{"id": "settings", "body": "kept", "base_version": 0}]})
        self.httpd.shutdown()
        self.httpd.server_close()
        self.httpd = ns.make_server(self.dir.name, PASSWORD, "127.0.0.1", 0, None, "Home Server")
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        a.base = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        status, page = a.call("GET", "/v1/sync/nanolight")
        self.assertEqual(status, 200)
        self.assertEqual(page["records"][0]["body"], "kept")

    def test_revoke_from_the_app_and_from_the_command_line(self):
        a = Client(self.base)
        a.sign_in()
        status, _ = a.call("POST", "/v1/keys/revoke")
        self.assertEqual(status, 200)
        status, _ = a.call("GET", "/v1/sync/nanolight")
        self.assertEqual(status, 401)
        # Revoked from the command line while the server runs.
        b = Client(self.base)
        b.sign_in()
        self.assertEqual(b.call("GET", "/v1/sync/nanolight")[0], 200)
        script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "nanolight_sync.py")
        out = subprocess.run([sys.executable, "-I", script, "--data", self.dir.name, "devices"], capture_output=True, text=True, check=True).stdout
        self.assertIn("Test Mac", out)
        subprocess.run([sys.executable, "-I", script, "--data", self.dir.name, "revoke", "all"], capture_output=True, check=True)
        self.assertEqual(b.call("GET", "/v1/sync/nanolight")[0], 401)


if __name__ == "__main__":
    unittest.main()
