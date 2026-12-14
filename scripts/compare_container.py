"""Porównuje decyzje działającego kontenera z modułem decision.py dla całej próbki CSV.
Użycie:  python scripts/compare_container.py http://localhost:8080
"""
import csv
import json
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "app"))
from decision import decide  # noqa: E402
from version import API_VERSION  # noqa: E402

bad = 0
with open(ROOT / "dane" / "zamowienia.csv", encoding="utf-8") as f:
    for row in csv.DictReader(f):
        payload = {"sku": row["sku"], "quantity": int(row["quantity"])}
        req = urllib.request.Request(sys.argv[1] + "/decide", data=json.dumps(payload).encode())
        with urllib.request.urlopen(req, timeout=10) as r:
            got = json.load(r)
        ok = {k: got[k] for k in ("decision", "reason")} == decide(payload) and got["version"] == API_VERSION
        bad += not ok
        print(row["caseId"], payload, got, "OK" if ok else "RÓŻNICA")
sys.exit(1 if bad else 0)
