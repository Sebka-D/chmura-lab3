"""Pobiera token OIDC zadania GitHub Actions i porównuje aud/sub z warunkami infra/github-trust.json.

Nie zastępuje przyjęcia roli w AWS (tam podpis i warunki sprawdza STS). Pokazuje, że warunki zaufania
pasują do prawdziwego tokena tego repozytorium i gałęzi. Sam token nie jest wypisywany.
"""
import base64
import json
import os
import sys
import urllib.request
from pathlib import Path

trust = json.loads((Path(__file__).resolve().parents[1] / "infra" / "github-trust.json").read_text(encoding="utf-8"))
expected = {k.split(":", 1)[1]: v for k, v in trust["Statement"][0]["Condition"]["StringEquals"].items()}

req = urllib.request.Request(os.environ["ACTIONS_ID_TOKEN_REQUEST_URL"] + "&audience=sts.amazonaws.com",
                             headers={"Authorization": "Bearer " + os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"]})
with urllib.request.urlopen(req, timeout=20) as r:
    payload = json.load(r)["value"].split(".")[1]
claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))

bad = 0
for name, want in expected.items():
    ok = claims.get(name) == want
    bad += not ok
    print(f"{name}: token={claims.get(name)!r} zaufanie={want!r} -> {'OK' if ok else 'NIEZGODNE'}")
sys.exit(1 if bad else 0)
