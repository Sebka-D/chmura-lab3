#!/usr/bin/env bash
# Lab 5 - próby z karty: konsument wstrzymany -> 202 + PENDING, wznowienie -> COMPLETED,
# powtórny POST -> 200 z wynikiem, odtworzenie tej samej wiadomości -> pominięty drugi zapis, kontrolowane 503.
# Uruchom po infra/deploy.sh:  bash scripts/lab5-proby.sh
# Wynik: dowody/lab5-dowod1-pending-completed.txt, dowody/lab5-dowod2-powtorzenia.txt
set -u
export MSYS_NO_PATHCONV=1 PYTHONUTF8=1 PYTHONIOENCODING=utf-8
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test
A="aws --endpoint-url http://localhost:4566 --region eu-central-1"
URL=$(cat build/api-url.txt); ESM=$(cat build/esm-uuid.txt); QUEUE_URL=$(cat build/queue-url.txt)
RID=$(python -c "import uuid;print(uuid.uuid4())"); RID2=$(python -c "import uuid;print(uuid.uuid4())")
OUT=dowody/lab5-dowod1-pending-completed.txt
: > dowody/lab5-dowod1-pending-completed.txt; : > dowody/lab5-dowod2-powtorzenia.txt

log() { echo "$*" | tee -a "$OUT"; }
cmd() { log "\$ $*"; "$@" 2>&1 | tr -d '\r' | tee -a "$OUT"; }
http() {  # http METODA ścieżka [treść]
  if [ -n "${3:-}" ]; then
    log "\$ curl -s -i -X $1 \$API$2 -d '$3'"
    curl -s -i -X "$1" "$URL$2" -H 'Content-Type: application/json' -d "$3"
  else
    log "\$ curl -s -i \$API$2"
    curl -s -i "$URL$2"
  fi | tr -d '\r' | grep -E '^HTTP/|^\{' | tee -a "$OUT"
}
status_of() { curl -s "$URL/requests/$1" | python -c "import json,sys; print(json.load(sys.stdin)['status'])"; }
esm_state() { $A lambda get-event-source-mapping --uuid $ESM --query State --output text | tr -d '\r'; }
wait_esm() {  # czeka, aż stan powiązania będzie widoczny
  for _ in $(seq 1 30); do s=$(esm_state); [ "$s" = "$1" ] && break; sleep 2; done
  log "stan powiązania $ESM: $(esm_state)"
}
logs_for() {  # logs_for grupa requestId
  $A logs filter-log-events --log-group-name "$1" --output json 2>/dev/null | python -c "
import json,sys,datetime as d
for e in json.load(sys.stdin)['events']:
    m=e['message'].strip()
    if '$2' in m: print(d.datetime.fromtimestamp(e['timestamp']/1000).strftime('%H:%M:%S'), '$1'.split('/')[-1], m)" | tee -a "$OUT"
}
completed_at() { $A dynamodb get-item --table-name chmura-sd-requests --key '{"requestId":{"S":"'$1'"}}' --consistent-read \
  --query 'Item.{status:status.S,decision:result.M.decision.S,completedAt:completedAt.N}' --output json | tr -d '\r' | tr -d '\n '; echo; }
BODY='{"requestId":"'$RID'","scenario":"normal","payload":{"sku":"SKU-A","quantity":2}}'

log "=== DOWÓD 1 - jedno ID: PENDING przy wstrzymanym konsumencie, COMPLETED po wznowieniu | $(date '+%Y-%m-%d %H:%M:%S') ==="
log "API=$URL"
log "requestId=$RID"
log ""
log ">>> 1. Wyłączenie powiązania SQS -> chmura-sd-worker"
cmd $A lambda update-event-source-mapping --uuid $ESM --no-enabled --query State --output text
wait_esm Disabled
log ""
log ">>> 2. Nowe zlecenie przy wstrzymanym konsumencie (oczekiwane 202)"
http POST /requests "$BODY"
log ""
log ">>> 3. Odczyt tego samego ID (oczekiwane PENDING)"
sleep 3
http GET /requests/$RID
log "\$ aws sqs get-queue-attributes ... ApproximateNumberOfMessages"
$A sqs get-queue-attributes --queue-url $QUEUE_URL --attribute-names ApproximateNumberOfMessages --query Attributes --output json | tr -d '\r' | tee -a "$OUT"
log ""
log ">>> 4. Wznowienie odbioru i odczyty co 3 s"
cmd $A lambda update-event-source-mapping --uuid $ESM --enabled --query State --output text
wait_esm Enabled
for i in $(seq 1 30); do
  s=$(status_of $RID); log "$(date +%H:%M:%S) odczyt $i: status=$s"
  [ "$s" = "COMPLETED" ] && break; sleep 3
done
http GET /requests/$RID
log ""
log ">>> 5. CloudWatch Logs dla requestId $RID (API + funkcja przetwarzająca)"
sleep 2
logs_for /aws/lambda/chmura-sd-api $RID
logs_for /aws/lambda/chmura-sd-worker $RID
log "=== KONIEC DOWODU 1 ==="

OUT=dowody/lab5-dowod2-powtorzenia.txt
log "=== DOWÓD 2 - powtórzenia: POST dla zakończonego, ponowne dostarczenie wiadomości, 409, kontrolowane 503 | $(date '+%Y-%m-%d %H:%M:%S') ==="
log "API=$URL"
log "requestId=$RID (zakończone w dowodzie 1)"
log ""
log ">>> A. Powtórny POST dla zakończonego zlecenia (oczekiwane 200 z wynikiem, bez nowej wiadomości)"
http POST /requests "$BODY"
log ""
log ">>> B. Odtworzenie TEJ SAMEJ wiadomości w kolejce (aws sqs send-message, ten sam requestId)"
log "stan przed: $(completed_at $RID)"
cmd $A sqs send-message --queue-url $QUEUE_URL --message-body '{"requestId":"'$RID'"}' --query MessageId --output text
sleep 8
log "stan po:    $(completed_at $RID)"
log "# wpisy funkcji przetwarzającej - drugie wykonanie kończy się SKIP_ALREADY_COMPLETED (bez drugiego DECISION_SAVED):"
logs_for /aws/lambda/chmura-sd-worker $RID
log ""
log ">>> C. To samo ID, zmienione dane (oczekiwane 409, wynik bez zmian)"
http POST /requests '{"requestId":"'$RID'","scenario":"normal","payload":{"sku":"SKU-A","quantity":9}}'
log "stan: $(completed_at $RID)"
log ""
log ">>> D. Kontrolowane 503: Lambda API dostaje adres nieistniejącej kolejki (symulacja braku potwierdzenia SQS)"
BODY2='{"requestId":"'$RID2'","scenario":"normal","payload":{"sku":"SKU-B","quantity":6}}'
log "requestId=$RID2"
$A lambda update-function-configuration --function-name chmura-sd-api --query LastModified --output text \
   --environment "Variables={TABLE_NAME=chmura-sd-requests,API_VERSION=1.0,QUEUE_URL=${QUEUE_URL}-nie-istnieje}" >/dev/null
$A lambda wait function-updated-v2 --function-name chmura-sd-api
http POST /requests "$BODY2"
http GET /requests/$RID2
log "# przywrócenie właściwej kolejki i ponowienie z tym samym ID i danymi (rekord PENDING już istnieje)"
$A lambda update-function-configuration --function-name chmura-sd-api --query LastModified --output text \
   --environment "Variables={TABLE_NAME=chmura-sd-requests,API_VERSION=1.0,QUEUE_URL=$QUEUE_URL}" >/dev/null
$A lambda wait function-updated-v2 --function-name chmura-sd-api
http POST /requests "$BODY2"
for i in $(seq 1 30); do s=$(status_of $RID2); [ "$s" = "COMPLETED" ] && break; sleep 3; done
http GET /requests/$RID2
logs_for /aws/lambda/chmura-sd-api $RID2
logs_for /aws/lambda/chmura-sd-worker $RID2
log ""
log ">>> E. Kontrolowane testy modułu przetwarzającego i API (python -m unittest)"
python -m unittest discover -s tests -v 2>&1 | grep -E ' \.\.\. |^Ran |^OK|^FAIL' | tee -a "$OUT"
log "=== KONIEC DOWODU 2 ==="
