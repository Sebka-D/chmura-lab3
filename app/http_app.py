"""Prosty interfejs HTTP do modułu reguł (decision.py) - uruchamiany w kontenerze.

  POST /decide  {"sku": "SKU-A", "quantity": 2} -> {"decision", "reason", "version", "commit"}
  GET  /health                                  -> {"status": "ok", "version", "commit"}

Bez SQS, DynamoDB i poświadczeń AWS. Tylko biblioteka standardowa.
"""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from decision import decide
from version import API_VERSION

COMMIT = os.environ.get("GIT_SHA", "local")
MAX_BODY = 10_000


def identity():
    return {"version": API_VERSION, "commit": COMMIT}


def handle_decide(raw):
    """Zwraca (kod HTTP, treść) - bez gniazd, więc łatwe do sprawdzenia w teście."""
    try:
        payload = json.loads(raw)
    except ValueError:
        return 400, {"error": "INVALID_JSON"}
    if not isinstance(payload, dict) or set(payload) != {"sku", "quantity"}:
        return 400, {"error": "VALIDATION_ERROR", "message": "Wymagane dokładnie pola: sku, quantity."}
    sku, quantity = payload["sku"], payload["quantity"]
    if not isinstance(sku, str) or not sku.strip():
        return 400, {"error": "VALIDATION_ERROR", "message": "sku musi być niepustym tekstem."}
    if isinstance(quantity, bool) or not isinstance(quantity, int) or quantity <= 0:
        return 400, {"error": "VALIDATION_ERROR", "message": "quantity musi być dodatnią liczbą całkowitą."}
    return 200, {**decide(payload), **identity()}


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, body):
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/health":
            return self.reply(200, {"status": "ok", **identity()})
        self.reply(404, {"error": "NOT_FOUND"})

    def do_POST(self):
        if self.path != "/decide":
            return self.reply(404, {"error": "NOT_FOUND"})
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = -1
        if not 0 <= length <= MAX_BODY:
            self.close_connection = True
            return self.reply(400, {"error": "INVALID_LENGTH"})
        self.reply(*handle_decide(self.rfile.read(length)))


if __name__ == "__main__":
    port = int(os.environ.get("PORT", "8080"))
    print(json.dumps({"event": "START", "port": port, **identity()}), flush=True)
    ThreadingHTTPServer(("", port), Handler).serve_forever()
