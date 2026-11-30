"""Lambda przetwarzająca - odbiera komunikaty {"requestId"} z SQS (event source mapping).

Idempotencja:
  * przed decyzją odczyt stanu (ConsistentRead) - COMPLETED oznacza wykonaną pracę -> pomijamy,
  * zapis decyzji warunkowy (#s = PENDING) - przy równoległym dostarczeniu tylko jeden zapis wygrywa,
    drugi dostaje ConditionalCheckFailed i NIE nadpisuje wyniku.
Błąd jednego rekordu w partii: zwracamy go w batchItemFailures (ReportBatchItemFailures),
pozostałe wiadomości są usuwane z kolejki; nieudana wraca po visibility timeout (po 3 razach -> DLQ).
"""
import json
import time

import handler  # wspólne: tabela, log, plain, is_uuid, is_conditional_failure

DECIDER_VERSION = "lab5-prosta"
MAX_QUANTITY = 5  # prosta, przewidywalna reguła; pełne reguły w lab. 6


def decide(payload):
    if payload["quantity"] <= MAX_QUANTITY:
        return {"decision": "APPROVED", "reason": "IN_STOCK"}
    return {"decision": "REJECTED", "reason": "QUANTITY_LIMIT_EXCEEDED"}


def process(record):
    body = json.loads(record["body"])
    request_id = body.get("requestId")
    if not handler.is_uuid(request_id):
        raise ValueError("Komunikat bez poprawnego requestId")
    receive_count = (record.get("attributes") or {}).get("ApproximateReceiveCount")
    handler.log(request_id, "WORKER", "PROCESSING_STARTED", receiveCount=receive_count)

    table = handler.get_table()
    item = table.get_item(Key={"requestId": request_id}, ConsistentRead=True).get("Item")
    if item is None:
        raise LookupError(f"Brak rekordu {request_id} w tabeli")
    item = handler.plain(item)
    if item["status"] == "COMPLETED":
        handler.log(request_id, "WORKER", "SKIP_ALREADY_COMPLETED", decision=item["result"]["decision"])
        return "skipped"
    if item["status"] != "PENDING":
        handler.log(request_id, "WORKER", "SKIP_NOT_PENDING", status=item["status"])
        return "skipped"

    result = decide(item["payload"])
    try:
        table.update_item(
            Key={"requestId": request_id},
            UpdateExpression="SET #s = :to, #r = :result, completedAt = :t, decidedBy = :v",
            ConditionExpression="#s = :from",
            ExpressionAttributeNames={"#s": "status", "#r": "result"},
            ExpressionAttributeValues={":from": "PENDING", ":to": "COMPLETED", ":result": result,
                                       ":t": int(time.time()), ":v": DECIDER_VERSION},
        )
    except Exception as exc:
        if not handler.is_conditional_failure(exc):
            raise
        handler.log(request_id, "WORKER", "SKIP_CONCURRENT_COMPLETED")
        return "skipped"
    handler.log(request_id, "WORKER", "DECISION_SAVED", **result)
    return "completed"


def lambda_handler(event, context):
    failures = []
    for record in event.get("Records", []):
        try:
            process(record)
        except Exception as exc:
            rid = None
            try:
                rid = json.loads(record.get("body") or "{}").get("requestId")
            except Exception:
                pass
            handler.log(rid, "WORKER", "PROCESSING_FAILED", error=type(exc).__name__, messageId=record.get("messageId"))
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}
