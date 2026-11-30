#!/usr/bin/env bash
# Lab 4 (historyczne - od Lab 5 POST zwraca 202) - próby HTTP z karty + fragment logów CloudWatch. Wynik: dowody/lab4-proby-http.txt
# Uruchom po infra/deploy.sh:  bash scripts/lab4-proby.sh
set -u
export MSYS_NO_PATHCONV=1 PYTHONUTF8=1 PYTHONIOENCODING=utf-8
URL=${URL:-$(cat build/api-url.txt)}
RID=${RID:-$(python -c "import uuid;print(uuid.uuid4())")}
OTHER=$(python -c "import uuid;print(uuid.uuid4())")
OUT=dowody/lab4-proby-http.txt
: > "$OUT"
log() { echo "$*" | tee -a "$OUT"; }
req() {  # req "opis" METODA ścieżka [treść]
  log ">>> $1"
  if [ -n "${4:-}" ]; then
    log "\$ curl -s -i -X $2 $URL$3 -H 'Content-Type: application/json' -d '$4'"
    curl -s -i -X "$2" "$URL$3" -H 'Content-Type: application/json' -d "$4" | tr -d '\r' | grep -iE '^HTTP/|^content-type|^\{' | tee -a "$OUT"
  else
    log "\$ curl -s -i $URL$3"
    curl -s -i -X "$2" "$URL$3" | tr -d '\r' | grep -iE '^HTTP/|^content-type|^\{' | tee -a "$OUT"
  fi
  log ""
}
BODY='{"requestId":"'$RID'","scenario":"normal","payload":{"sku":"SKU-A","quantity":2}}'
log "=== Lab 4 - HTTP API + DynamoDB | $(date '+%Y-%m-%d %H:%M:%S') | API: $URL | requestId: $RID ==="
log ""
req "1. Poprawny POST (oczekiwane 201, stan DRAFT)" POST /requests "$BODY"
req "1b. GET pod zwróconym statusUrl (oczekiwane 200: to samo ID, DRAFT, apiVersion)" GET /requests/$RID
req "2. Drugi POST z tymi samymi danymi, inna kolejność kluczy (oczekiwane 200, jeden szkic)" POST /requests \
    '{"payload":{"quantity":2,"sku":"SKU-A"},"scenario":"normal","requestId":"'$RID'"}'
req "3. POST ze zmienionymi danymi i tym samym ID (oczekiwane 409)" POST /requests \
    '{"requestId":"'$RID'","scenario":"normal","payload":{"sku":"SKU-A","quantity":5}}'
req "3b. GET - szkic bez zmian" GET /requests/$RID
req "4a. POST z błędem składni JSON (oczekiwane 400)" POST /requests '{"requestId": "'$OTHER'", "scenario": '
req "4b. POST z wartością spoza kontraktu: quantity 0 (oczekiwane 400)" POST /requests \
    '{"requestId":"'$OTHER'","scenario":"normal","payload":{"sku":"SKU-A","quantity":0}}'
req "4c. GET - dane z 4a/4b nie zostały zapisane (oczekiwane 404)" GET /requests/$OTHER
req "5. GET dla innego, poprawnego UUID (oczekiwane 404)" GET /requests/$(python -c "import uuid;print(uuid.uuid4())")

log "=== Rekordy w DynamoDB dla $RID (jeden szkic, quantity=2) ==="
AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test aws --endpoint-url http://localhost:4566 --region eu-central-1 dynamodb query \
  --table-name chmura-sd-requests --key-condition-expression 'requestId = :r' \
  --expression-attribute-values '{":r":{"S":"'$RID'"}}' --query '{Count:Count,Item:Items[0]}' --output json | tr -d '\r' | tee -a "$OUT"
log ""
log "=== CloudWatch Logs /aws/lambda/chmura-sd-api - wpisy dla requestId $RID ==="
sleep 3
AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test aws --endpoint-url http://localhost:4566 --region eu-central-1 logs filter-log-events   --log-group-name /aws/lambda/chmura-sd-api --output json   | python -c "import json,sys,datetime as d
for e in json.load(sys.stdin)['events']:
    m=e['message'].strip()
    if '$RID' in m: print(d.datetime.fromtimestamp(e['timestamp']/1000).strftime('%H:%M:%S'), e['logStreamName'][-12:], m)" | tee -a "$OUT"
log "=== KONIEC ==="
