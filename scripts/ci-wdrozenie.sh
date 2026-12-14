#!/usr/bin/env bash
# Lab 7 - wdrożenie nowego kodu do ISTNIEJĄCEJ Lambdy API i odczyt tego samego zlecenia przed i po.
# Użycie:  bash scripts/ci-wdrozenie.sh <katalog z poprzednią wersją repo> <katalog na artefakty>
set -euo pipefail
BASE=$1; OUT=$(mkdir -p "$2" && cd "$2" && pwd)
export ENDPOINT=${ENDPOINT:-http://localhost:4566} AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_PAGER="" MSYS_NO_PATHCONV=1
A="aws --endpoint-url $ENDPOINT --region eu-central-1"; FN=chmura-sd-api
EXPECTED=$(cd app && python -c "from version import API_VERSION; print(API_VERSION)")

echo "== Środowisko z poprzednią wersją kodu"
mkdir -p "$BASE/build"; (cd "$BASE" && bash infra/deploy.sh)
API=$(tr -d '\r' < "$BASE/build/api-url.txt")
ID=$(python -c "import uuid; print(uuid.uuid4())" | tr -d '\r')
curl -sSf -X POST "$API/requests" -H 'Content-Type: application/json' \
  -d '{"requestId":"'"$ID"'","scenario":"normal","payload":{"sku":"SKU-B","quantity":3}}'; echo
for _ in $(seq 1 30); do BEFORE=$(curl -sS "$API/requests/$ID"); [[ $BEFORE == *COMPLETED* ]] && break; sleep 2; done
[[ $BEFORE == *COMPLETED* ]] || { echo "Zlecenie nie zostało zakończone: $BEFORE"; exit 1; }

echo "== Aktualizacja kodu funkcji $FN"
python -c "import sys, zipfile; z = zipfile.ZipFile('function.zip', 'w'); [z.write('app/' + f, f) for f in sys.argv[1:]]; z.close()" \
  handler.py worker.py decision.py version.py
$A lambda update-function-code --function-name $FN --zip-file fileb://function.zip --query CodeSha256 --output text
$A lambda wait function-updated-v2 --function-name $FN
mv function.zip "$OUT/function.zip"
for _ in $(seq 1 10); do AFTER=$(curl -sS "$API/requests/$ID"); [[ $AFTER == *"\"apiVersion\": \"$EXPECTED\""* ]] && break; sleep 2; done

{ echo "commit: ${GITHUB_SHA:-lokalnie}"; echo "GET $API/requests/$ID"; echo "PRZED: $BEFORE"; echo "PO:    $AFTER"; } | tee "$OUT/http-przed-po.txt"
python - "$BEFORE" "$AFTER" "$EXPECTED" <<'PY'
import json, sys
before, after, expected = json.loads(sys.argv[1]), json.loads(sys.argv[2]), sys.argv[3]
assert after["apiVersion"] == expected, f"API nie zwraca wersji {expected}"
assert (after["status"], after["result"]) == (before["status"], before["result"]), "wynik zlecenia się zmienił"
print(f"apiVersion: {before['apiVersion']} -> {after['apiVersion']}, wynik zachowany")
PY
