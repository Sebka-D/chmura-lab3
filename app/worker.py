"""Lambda przetwarzająca - odbiera komunikaty {"requestId"} z SQS (event source mapping).

Podział odpowiedzialności:
  * decision.py - czysta reguła biznesowa (payload -> decision/reason), bez AWS,
  * ten plik    - odczyt komunikatu, stan w DynamoDB, scenariusz transient_once, zapis wyniku, logi.

Idempotencja:
  * przed decyzją odczyt stanu (ConsistentRead) - COMPLETED oznacza wykonaną pracę -> pomijamy,
  * zapis decyzji warunkowy (#s = PENDING) - przy równoległym dostarczeniu tylko jeden zapis wygrywa.

Scenariusz transient_once: pierwsza próba kończy się kontrolowanym błędem przejściowym.
Kolejne wywołanie może trafić do INNEGO środowiska wykonawczego Lambdy, więc pamięć procesu
nie nadaje się do rozróżnienia prób. Sygnałem jest atrybut transientInjectedAt w rekordzie DynamoDB,
ustawiany atomowo (warunek attribute_not_exists) - tylko pierwsza próba dla danego requestId go ustawi.
Wiadomość wraca do kolejki przez batchItemFailures i po visibility timeout trafia do kolejnej próby.
"""
import json
import time

import decision
import handler  # wspólne: tabela, log, plain, is_uuid, is_conditional_failure


class TransientError(Exception):
    """Kontrolowana awaria przejściowa - próba przerwana, wiadomość do ponowienia."""


def inject_transient_once(table, request_id):
    """True, jeśli to pierwsza próba (znacznik właśnie ustawiony) - wtedy przerywamy próbę."""
    try:
        table.update_item(
            Key={"requestId": request_id},
            UpdateExpression="SET transientInjectedAt = :t",
            ConditionExpression="#s = :from AND attribute_not_exists(transientInjectedAt)",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={":from": "PENDING", ":t": int(time.time())},
        )
        return True
    except Exception as exc:
        if not handler.is_conditional_failure(exc):
            raise
        return False  # znacznik już jest: to kolejna próba -> zwykłe reguły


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

    if item["scenario"] == "transient_once" and inject_transient_once(table, request_id):
        handler.log(request_id, "WORKER", "TRANSIENT_FAILURE_INJECTED", receiveCount=receive_count)
        raise TransientError("kontrolowana awaria przejściowa (pierwsza próba)")

    result = decision.decide(item["payload"])
    try:
        table.update_item(
            Key={"requestId": request_id},
            UpdateExpression="SET #s = :to, #r = :result, completedAt = :t, decidedBy = :v",
            ConditionExpression="#s = :from",
            ExpressionAttributeNames={"#s": "status", "#r": "result"},
            ExpressionAttributeValues={":from": "PENDING", ":to": "COMPLETED", ":result": result,
                                       ":t": int(time.time()), ":v": decision.STOCK_SNAPSHOT_ID},
        )
    except Exception as exc:
        if not handler.is_conditional_failure(exc):
            raise
        handler.log(request_id, "WORKER", "SKIP_CONCURRENT_COMPLETED")
        return "skipped"
    handler.log(request_id, "WORKER", "DECISION_SAVED", receiveCount=receive_count, **result)
    return "completed"


def lambda_handler(event, context):
    """Błąd jednego rekordu nie przerywa partii: trafia do batchItemFailures, reszta jest usuwana z kolejki."""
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
            handler.log(rid, "WORKER", "PROCESSING_FAILED", error=type(exc).__name__,
                        messageId=record.get("messageId"))
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}
