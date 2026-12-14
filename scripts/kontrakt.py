"""Sprawdza działające API ze wspólnym kontraktem projektu. Użycie: python scripts/kontrakt.py <adres API>

503 (awaria SQS) i stan DRAFT sprawdzają testy jednostkowe, bo wymagają popsucia kolejki lub starego rekordu.
"""
import json
import sys
import time
import urllib.error
import urllib.request
import uuid

API = sys.argv[1].strip().rstrip("/")
failed = 0


def call(method, url, data=None):
    for _ in range(6):  # 429 = limit żądań API Gateway, nie odpowiedź aplikacji
        result = send(method, url, data)
        if result[0] != 429:
            break
        time.sleep(2)
    return result


def send(method, url, data=None):
    req = urllib.request.Request(url, data=data.encode() if data is not None else None, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        text = e.read().decode(errors="replace")
        try:
            return e.code, json.loads(text)
        except ValueError:
            return e.code, {"raw": text[:120]}


def check(name, got, want, ok=True):
    global failed
    good = got == want and bool(ok)
    failed += not good
    print(f"{'OK  ' if good else 'BŁĄD'} {name}: {got} (oczekiwane {want})")


def order(rid=None, scenario="normal", **payload):
    return {"requestId": rid or str(uuid.uuid4()), "scenario": scenario, "payload": payload or {"sku": "SKU-A", "quantity": 2}}


def wait(url, seconds):
    end = time.time() + seconds
    while time.time() < end:
        _, b = call("GET", url)
        if b.get("status") == "COMPLETED":
            break
        time.sleep(2)
    return b


o = order()
s, b = call("POST", API + "/requests", json.dumps(o))
check("POST nowe ID", s, 202, b.get("requestId") == o["requestId"] and b.get("statusUrl"))
done = wait(b["statusUrl"], 60)
check("GET statusUrl -> COMPLETED", done.get("status"), "COMPLETED",
      set(done) == {"requestId", "status", "apiVersion", "result"} and set(done["result"]) == {"decision", "reason"})
s, b = call("POST", API + "/requests", json.dumps(dict(reversed(list(o.items())))))
check("POST zakończone ID, inna kolejność kluczy", s, 200, b.get("result") == done.get("result"))
s, _ = call("POST", API + "/requests", json.dumps(order(o["requestId"], sku="SKU-A", quantity=3)))
check("POST znane ID, inny payload", s, 409)
s, _ = call("POST", API + "/requests", json.dumps({**o, "scenario": "transient_once"}))
check("POST znane ID, inny scenario", s, 409)
check("wynik po konfliktach bez zmian", call("GET", f"{API}/requests/{o['requestId']}")[1], done)
check("GET nieznany UUID", call("GET", f"{API}/requests/{uuid.uuid4()}")[0], 404)

bad = {"zły JSON": '{"requestId": ', "puste body": "", "lista": "[]", "brak scenario": {k: v for k, v in order().items() if k != "scenario"},
       "scenario nieznany": order(scenario="x"), "scenario lista": order(scenario=[]), "scenario obiekt": order(scenario={}),
       "zły UUID": order("abc"), "requestId liczba": order(7), "payload tekst": {**order(), "payload": "x"},
       "quantity 0": order(sku="A", quantity=0), "quantity 1.5": order(sku="A", quantity=1.5),
       "quantity true": order(sku="A", quantity=True), "quantity tekst": order(sku="A", quantity="2"),
       "quantity 10^40": order(sku="A", quantity=10**40), "sku pusty": order(sku=" ", quantity=1),
       "sku niepoprawny Unicode": order(sku="\ud800", quantity=1), "brak sku": order(quantity=1)}
for name, body in bad.items():
    s, b = call("POST", API + "/requests", body if isinstance(body, str) else json.dumps(body))
    check("POST " + name, s, 400, b.get("message"))

for name, payload, want in (("ponad dostępność", {"sku": "SKU-B", "quantity": 3}, {"decision": "REJECTED", "reason": "OUT_OF_STOCK"}),
                            ("nieznany produkt", {"sku": "SKU-X", "quantity": 1}, {"decision": "REJECTED", "reason": "UNKNOWN_SKU"})):
    s, b = call("POST", API + "/requests", json.dumps(order(**payload)))
    check("decyzja: " + name, wait(b["statusUrl"], 60).get("result"), want)
s, b = call("POST", API + "/requests", json.dumps(order(scenario="transient_once")))
check("transient_once kończy się po ponowieniu", wait(b["statusUrl"], 150).get("status"), "COMPLETED")
print(f"\nNiezgodności: {failed}")
sys.exit(1 if failed else 0)
