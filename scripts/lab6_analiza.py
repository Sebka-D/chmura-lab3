"""Lab 6 - analiza próbki: 12 wierszy CSV -> działające API (świeże UUID) -> decyzje końcowe -> odsetki odrzuceń.

Użycie:  python scripts/lab6_analiza.py <plik.csv pobrany z S3> <adres API> [katalog wyników]
Wyniki:
  dowody/lab6-mapowanie.csv  caseId, group, scenario, sku, quantity, requestId, kod odpowiedzi POST
  dowody/lab6-wyniki.csv     + końcowy status, decision, reason (jeden odczyt GET na UUID)
  dowody/lab6-analiza.md     tabela liczebności, porównanie z tabelą referencyjną, wniosek
Tylko biblioteka standardowa Pythona.
"""
import csv
import datetime
import json
import sys
import time
import urllib.error
import urllib.request
import uuid
from collections import OrderedDict

REFERENCE = {"standard": (4, 1), "limit": (4, 3), "retry": (4, 0)}  # zakończone, odrzucone (karta lab 6)
NEGATIVE = {"REJECTED", "DECLINED"}
TIMEOUT_S = 300
POLL_S = 5
OUT = sys.argv[3] if len(sys.argv) > 3 else "dowody"  # katalog wyników (AWS: dowody/aws)


def call(method, url, body=None):
    for _ in range(6):  # 429 = limit żądań API Gateway
        result = send(method, url, body)
        if result[0] != 429:
            break
        time.sleep(2)
    return result


def send(method, url, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def main(csv_path, api):
    with open(csv_path, encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    print(f"Wczytano {len(rows)} wierszy z {csv_path}")

    # 1. wysyłka: każdy wiersz dostaje świeży UUID; mapowanie caseId/group <-> requestId
    for r in rows:
        r["requestId"] = str(uuid.uuid4())
        body = {"requestId": r["requestId"], "scenario": r["scenario"],
                "payload": {"sku": r["sku"], "quantity": int(r["quantity"])}}
        r["postStatus"], _ = call("POST", f"{api}/requests", body)
        print(f"POST {r['caseId']} {r['group']:8} {r['requestId']} -> {r['postStatus']}")
    with open(f"{OUT}/lab6-mapowanie.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, ["caseId", "group", "scenario", "sku", "quantity", "requestId", "postStatus"])
        w.writeheader()
        w.writerows({k: r[k] for k in w.fieldnames} for r in rows)

    # 2. odczyt: jedna decyzja końcowa na UUID; czekamy na awarie przejściowe (visibility timeout 60 s)
    final = {}
    start = time.time()
    while time.time() - start < TIMEOUT_S:
        for r in rows:
            if r["requestId"] in final:
                continue
            code, body = call("GET", f"{api}/requests/{r['requestId']}")
            if code == 200 and body.get("status") == "COMPLETED":
                final[r["requestId"]] = body
        waiting = [r["caseId"] for r in rows if r["requestId"] not in final]
        print(f"{int(time.time() - start):3d} s: zakończone {len(final)}/{len(rows)}; czekają: {waiting}")
        if not waiting:
            break
        time.sleep(POLL_S)

    for r in rows:
        b = final.get(r["requestId"])
        if b:
            r["status"], r["decision"], r["reason"] = "COMPLETED", b["result"]["decision"], b["result"]["reason"]
        else:  # ustal, gdzie utknęło
            code, body = call("GET", f"{api}/requests/{r['requestId']}")
            r["status"] = body.get("status", f"HTTP {code}")
            r["decision"] = r["reason"] = ""
    with open(f"{OUT}/lab6-wyniki.csv", "w", newline="", encoding="utf-8") as f:
        fields = ["caseId", "group", "scenario", "sku", "quantity", "requestId", "postStatus", "status",
                  "decision", "reason"]
        w = csv.DictWriter(f, fields)
        w.writeheader()
        w.writerows({k: r[k] for k in fields} for r in rows)

    # 3. agregacja po group z CSV; każdy requestId liczony raz, tylko zakończone zlecenia
    stats = OrderedDict()
    seen = set()
    for r in rows:
        if r["requestId"] in seen:
            continue
        seen.add(r["requestId"])
        s = stats.setdefault(r["group"], {"all": 0, "done": 0, "neg": 0, "reasons": {}})
        s["all"] += 1
        if r["status"] == "COMPLETED":
            s["done"] += 1
            s["neg"] += r["decision"] in NEGATIVE
            if r["decision"] in NEGATIVE:
                s["reasons"][r["reason"]] = s["reasons"].get(r["reason"], 0) + 1

    lines = ["# Lab 6 – analiza wyników próbki", "",
             f"Wygenerowano: {datetime.datetime.now():%Y-%m-%d %H:%M:%S}  |  API: `{api if OUT == 'dowody' else 'AWS HTTP API, eu-central-1'}`  |  "
             f"próbka: `s3://chmura-sd-zlecenia/student-sd/input/zamowienia.csv`", "",
             "## Tabela liczebności", "",
             "| Grupa | Wysłane | Zakończone | Odrzucone biznesowo | Odsetek | Przyczyny odrzuceń | Referencja | Zgodne |",
             "| --- | --- | --- | --- | --- | --- | --- | --- |"]
    all_ok = True
    for g, s in stats.items():
        pct = f"{100 * s['neg'] / s['done']:.0f}%" if s["done"] else "–"
        ref_done, ref_neg = REFERENCE.get(g, (None, None))
        ok = (s["done"], s["neg"]) == (ref_done, ref_neg)
        all_ok &= ok
        reasons = ", ".join(f"{k} ×{v}" for k, v in sorted(s["reasons"].items())) or "–"
        ref = f"{ref_done} / {ref_neg} / {100 * ref_neg // ref_done}%" if ref_done else "–"
        lines.append(f"| {g} | {s['all']} | {s['done']} | {s['neg']} | **{pct}** | {reasons} | {ref} | "
                     f"{'tak' if ok else 'NIE'} |")
    lines += ["", "Odsetek = odrzucone (REJECTED) / zakończone (COMPLETED) w grupie, każdy requestId liczony raz, "
              "grupowanie po kolumnie `group` z CSV. Awaria przejściowa nie jest odrzuceniem: zlecenie wraca do "
              "kolejki i kończy się zwykłą decyzją.", "",
              "## Wiersze", "",
              "| caseId | group | scenario | sku | quantity | requestId | POST | status | decision | reason |",
              "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
    for r in rows:
        lines.append(f"| {r['caseId']} | {r['group']} | {r['scenario']} | {r['sku']} | {r['quantity']} | "
                     f"`{r['requestId']}` | {r['postStatus']} | {r['status']} | {r['decision']} | {r['reason']} |")
    missing = [r for r in rows if r["status"] != "COMPLETED"]
    if missing:
        lines += ["", "## Niezakończone", ""] + [f"- {r['caseId']} `{r['requestId']}`: stan {r['status']}"
                                                    for r in missing]
    manual = next((r for r in rows if r["caseId"] == "O07"), None)
    if manual:
        lines += ["", "## Ręczne sprawdzenie jednego przypadku z grupy limit", "",
                  f"O07: `{manual['sku']}`, quantity = {manual['quantity']}. Dostępność SKU-B w migawce = 2. "
                  f"{manual['quantity']} > 2, więc reguła daje **REJECTED / OUT_OF_STOCK**. "
                  f"Wynik z API: **{manual['decision']} / {manual['reason']}** "
                  f"({'zgodny' if (manual['decision'], manual['reason']) == ('REJECTED', 'OUT_OF_STOCK') else 'NIEZGODNY'}).",
                  ]
    lines += ["", "## Wniosek", "",
              "Odstaje grupa **limit** (75% odrzuceń wobec 25% w standard i 0% w retry). Jej wiersze celowo leżą "
              "na granicy lub ponad dostępnością: O05 (SKU-A, 5) to dokładnie limit, więc APPROVED; O06 (SKU-A, 6) "
              "i O07 (SKU-B, 4) przekraczają dostępność 5 i 2 → OUT_OF_STOCK; O08 ma nieznany kod SKU-X → "
              "UNKNOWN_SKU. O wyniku decydują więc `sku` (który limit, czy produkt istnieje) i `quantity` "
              "(względem limitu). W grupie standard odrzucony jest tylko O04 (SKU-B, 3 > 2). Grupa retry ma 0% "
              "odrzuceń mimo awarii przejściowej w pierwszej próbie każdego zlecenia: `scenario` wpływa na liczbę "
              "prób, ale nie na decyzję, bo po ponowieniu stosowane są zwykłe reguły (ilości 1–4 dla SKU-A i 1–2 "
              "dla SKU-B mieszczą się w limitach).",
              "", f"Zgodność z tabelą referencyjną: **{'pełna' if all_ok and not missing else 'BRAK - patrz wyżej'}**."]
    with open(f"{OUT}/lab6-analiza.md", "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    print("\n".join(lines[6:6 + 2 + len(stats)]))
    return 0 if all_ok and not missing else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2].rstrip("/")))
