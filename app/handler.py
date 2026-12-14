"""Lambda API - projekt zleceń (wariant: zamówienia).

Trasy (API Gateway HTTP API - payload 2.0; lokalnie REST API - payload 1.0, obsługiwane oba):
  POST /requests       -> walidacja kontraktu, zapis PENDING w DynamoDB, wysyłka {"requestId"} do SQS -> 202
  GET  /requests/{id}  -> odczyt stanu po requestId (odczyt silnie spójny), dla COMPLETED także result
"""
import base64
import json
import os
import time
import uuid

from version import API_VERSION

TABLE_NAME = os.environ.get("TABLE_NAME", "chmura-sd-requests")
QUEUE_URL = os.environ.get("QUEUE_URL", "")
SCENARIOS = {"normal", "transient_once"}
TOP_FIELDS = {"requestId", "scenario", "payload"}
PAYLOAD_FIELDS = {"sku", "quantity"}
MAX_QUANTITY = 10**38 - 1  # DynamoDB przechowuje liczby z dokładnością do 38 cyfr

_table = None
_sqs = None


def get_table():
    """Tabela tworzona leniwie, żeby testy mogły podstawić własną atrapę."""
    global _table
    if _table is None:
        import boto3  # dostępne w środowisku Lambda
        _table = boto3.resource("dynamodb").Table(TABLE_NAME)
    return _table


def get_sqs():
    global _sqs
    if _sqs is None:
        import boto3
        _sqs = boto3.client("sqs")
    return _sqs


def is_conditional_failure(exc):
    """botocore ClientError rozpoznawany po kodzie - bez importu botocore (testy bez zależności)."""
    code = (getattr(exc, "response", None) or {}).get("Error", {}).get("Code")
    return code == "ConditionalCheckFailedException"


class ValidationError(Exception):
    pass


def log(request_id, stage, result, **extra):
    # Jedna linia JSON na zdarzenie - łatwo wyszukać w CloudWatch po requestId.
    print(json.dumps({"requestId": request_id, "stage": stage, "result": result, **extra}))


def response(status, body):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, ensure_ascii=False),
    }


def error(status, code, message):
    return response(status, {"error": code, "message": message})


def is_uuid(value):
    if not isinstance(value, str):
        return False
    try:
        return str(uuid.UUID(value)) == value.lower() and len(value) == 36
    except ValueError:
        return False


def is_positive_int(value):
    return isinstance(value, int) and not isinstance(value, bool) and value > 0


def validate(body):
    if not isinstance(body, dict):
        raise ValidationError("Treść żądania musi być obiektem JSON.")
    unknown = set(body) - TOP_FIELDS
    if unknown:
        raise ValidationError(f"Nieznane pola: {sorted(unknown)}.")
    missing = TOP_FIELDS - set(body)
    if missing:
        raise ValidationError(f"Brak wymaganych pól: {sorted(missing)}.")
    if not is_uuid(body["requestId"]):
        raise ValidationError("requestId musi być UUID w postaci tekstowej.")
    if not isinstance(body["scenario"], str) or body["scenario"] not in SCENARIOS:
        raise ValidationError("scenario musi mieć wartość 'normal' lub 'transient_once'.")
    payload = body["payload"]
    if not isinstance(payload, dict):
        raise ValidationError("payload musi być obiektem.")
    unknown = set(payload) - PAYLOAD_FIELDS
    if unknown:
        raise ValidationError(f"Nieznane pola w payload: {sorted(unknown)}.")
    sku = payload.get("sku")
    if not isinstance(sku, str) or not sku.strip():
        raise ValidationError("payload.sku musi być niepustym tekstem.")
    try:
        sku.encode("utf-8")
    except UnicodeEncodeError:  # np. samotny surogat "\\ud800" - DynamoDB go nie zapisze
        raise ValidationError("payload.sku zawiera niepoprawne znaki Unicode.") from None
    if not is_positive_int(payload.get("quantity")):
        raise ValidationError("payload.quantity musi być dodatnią liczbą całkowitą.")
    if payload["quantity"] > MAX_QUANTITY:
        raise ValidationError("payload.quantity może mieć najwyżej 38 cyfr.")
    return body["requestId"].lower(), body["scenario"], {"sku": sku, "quantity": payload["quantity"]}


def route_key(event):
    """HTTP API (2.0) podaje routeKey; REST API (1.0) - httpMethod + resource."""
    if event.get("routeKey"):
        return event["routeKey"]
    return f"{event.get('httpMethod', '')} {event.get('resource', '')}"


def status_url(event, request_id):
    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    host = headers.get("host") or (event.get("requestContext") or {}).get("domainName")
    path = f"/requests/{request_id}"
    if not host:
        return path
    proto = headers.get("x-forwarded-proto", "https").lower()
    stage = (event.get("requestContext") or {}).get("stage", "$default")
    prefix = "" if stage == "$default" else f"/{stage}"
    return f"{proto}://{host}{prefix}{path}"


def plain(value):
    """DynamoDB zwraca liczby jako Decimal - zamiana na int do porównań i JSON."""
    if isinstance(value, dict):
        return {k: plain(v) for k, v in value.items()}
    if isinstance(value, list):
        return [plain(v) for v in value]
    if hasattr(value, "as_integer_ratio") and not isinstance(value, (int, float)):
        return int(value) if value == int(value) else float(value)
    return value


def create_request(event):
    try:
        raw = event.get("body") or ""
        if event.get("isBase64Encoded"):  # API Gateway koduje treść, gdy Content-Type nie jest tekstem/JSON-em
            raw = base64.b64decode(raw)
        body = json.loads(raw)
    except (ValueError, TypeError):  # także błędny base64 i UTF-8
        log(None, "POST", "REJECTED_INVALID_JSON")
        return error(400, "INVALID_JSON", "Treść żądania nie jest poprawnym JSON-em.")
    try:
        request_id, scenario, payload = validate(body)
    except ValidationError as exc:
        rid = body.get("requestId") if isinstance(body, dict) else None
        log(rid if isinstance(rid, str) else None, "POST", "REJECTED_VALIDATION", reason=str(exc))
        return error(400, "VALIDATION_ERROR", str(exc))

    table = get_table()
    url = status_url(event, request_id)
    item = {
        "requestId": request_id,
        "status": "PENDING",
        "scenario": scenario,
        "payload": payload,
        "apiVersion": API_VERSION,
        "createdAt": int(time.time()),
    }
    try:
        # Zapis warunkowy: tylko pod wolnym kluczem - dwa równoczesne POST nie nadpiszą się nawzajem.
        table.put_item(Item=item, ConditionExpression="attribute_not_exists(requestId)")
        log(request_id, "POST", "PENDING_SAVED")
        return enqueue(request_id, url)
    except Exception as exc:
        if not is_conditional_failure(exc):
            raise

    existing = plain(table.get_item(Key={"requestId": request_id}, ConsistentRead=True)["Item"])
    # Porównanie wartości (słowników), więc kolejność kluczy JSON nie ma znaczenia.
    if existing["scenario"] != scenario or existing["payload"] != payload:
        log(request_id, "POST", "CONFLICT_DIFFERENT_DATA")
        return error(409, "CONFLICT", "Zlecenie o tym requestId istnieje z innymi danymi.")
    if existing["status"] == "COMPLETED":
        log(request_id, "POST", "DUPLICATE_ALREADY_COMPLETED")
        return response(200, {"requestId": request_id, "status": "COMPLETED", "statusUrl": url,
                              "result": existing.get("result")})
    if existing["status"] == "DRAFT":
        # Szkic z lab. 4: przejście DRAFT -> PENDING tylko jeśli nadal jest szkicem.
        try:
            table.update_item(Key={"requestId": request_id}, UpdateExpression="SET #s = :to",
                              ConditionExpression="#s = :from", ExpressionAttributeNames={"#s": "status"},
                              ExpressionAttributeValues={":from": "DRAFT", ":to": "PENDING"})
            log(request_id, "POST", "DRAFT_TO_PENDING")
        except Exception as exc:
            if not is_conditional_failure(exc):
                raise
    # PENDING (np. ponowienie po 503): wysyłamy komunikat ponownie - konsument jest idempotentny.
    log(request_id, "POST", "RETRY_SEND_FOR_EXISTING")
    return enqueue(request_id, url)


def enqueue(request_id, url):
    """202 tylko po potwierdzeniu SQS (MessageId). Brak potwierdzenia -> 503, rekord PENDING zostaje."""
    try:
        sent = get_sqs().send_message(QueueUrl=QUEUE_URL, MessageBody=json.dumps({"requestId": request_id}))
        if not sent.get("MessageId"):
            raise RuntimeError("SQS nie zwróciło MessageId")
    except Exception as exc:  # timeout, brak kolejki, brak uprawnień...
        log(request_id, "POST", "SEND_FAILED", error=type(exc).__name__)
        return error(503, "QUEUE_UNAVAILABLE",
                     "Nie potwierdzono przyjęcia do kolejki. Ponów żądanie z tym samym requestId i danymi.")
    log(request_id, "POST", "ACCEPTED", messageId=sent["MessageId"])
    return response(202, {"requestId": request_id, "status": "PENDING", "statusUrl": url})


def get_request(event):
    request_id = ((event.get("pathParameters") or {}).get("id") or "")
    if not is_uuid(request_id):
        log(None, "GET", "REJECTED_VALIDATION")
        return error(400, "VALIDATION_ERROR", "Identyfikator musi być UUID.")
    request_id = request_id.lower()
    # ConsistentRead=True: GET zaraz po POST widzi zapisany szkic.
    item = get_table().get_item(Key={"requestId": request_id}, ConsistentRead=True).get("Item")
    if item is None:
        log(request_id, "GET", "NOT_FOUND")
        return error(404, "NOT_FOUND", "Nie znaleziono zlecenia o podanym requestId.")
    item = plain(item)
    body = {"requestId": request_id, "status": item["status"], "apiVersion": API_VERSION}
    if item["status"] == "COMPLETED" and "result" in item:
        body["result"] = item["result"]
    log(request_id, "GET", "FOUND", status=item["status"])
    return response(200, body)


def lambda_handler(event, context):
    route = route_key(event)
    if route == "POST /requests":
        return create_request(event)
    if route == "GET /requests/{id}":
        return get_request(event)
    return error(404, "ROUTE_NOT_FOUND", f"Nieobsługiwana trasa: {route}")
