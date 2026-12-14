"""Testy interfejsu HTTP kontenera: ta sama decyzja co moduł reguł + identyfikator wersji."""
import csv
import json
import sys
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "app"))
import http_app  # noqa: E402
from decision import decide  # noqa: E402
from version import API_VERSION  # noqa: E402


class QuietHandler(http_app.Handler):
    def log_message(self, *args):
        pass


class HttpAppTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), QuietHandler)
        cls.base = f"http://127.0.0.1:{cls.server.server_port}"
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def call(self, path, raw=None):
        try:
            with urllib.request.urlopen(urllib.request.Request(self.base + path, data=raw), timeout=5) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            with e:
                return e.code, json.loads(e.read())

    def test_same_decision_as_module_for_whole_sample(self):
        with open(ROOT / "dane" / "zamowienia.csv", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                payload = {"sku": row["sku"], "quantity": int(row["quantity"])}
                with self.subTest(caseId=row["caseId"]):
                    status, body = self.call("/decide", json.dumps(payload).encode())
                    self.assertEqual(status, 200)
                    self.assertEqual({k: body[k] for k in ("decision", "reason")}, decide(payload))
                    self.assertEqual(body["version"], API_VERSION)

    def test_health_returns_version(self):
        status, body = self.call("/health")
        self.assertEqual((status, body["status"], body["version"]), (200, "ok", API_VERSION))

    def test_invalid_input_gives_400(self):
        for raw in (b"{", b"[]", b'{"sku":"SKU-A"}', b'{"sku":"SKU-A","quantity":0}', b'{"sku":"SKU-A","quantity":true}'):
            with self.subTest(raw=raw):
                self.assertEqual(self.call("/decide", raw)[0], 400)

    def test_unknown_path_gives_404(self):
        self.assertEqual(self.call("/nie-ma")[0], 404)


if __name__ == "__main__":
    unittest.main()
