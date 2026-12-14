"""Testy jednostkowe Lambdy API i Lambdy przetwarzającej (bez AWS): atrapy DynamoDB i SQS.
Uruchom:  python -m unittest discover -s tests -v
"""
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
import handler  # noqa: E402
import worker  # noqa: E402

RID = "8b4efb83-a38e-45ba-9604-f2ab89f833e4"


class ConditionalCheckFailed(Exception):
    response = {"Error": {"Code": "ConditionalCheckFailedException"}}


class FakeTable:
    """Atrapa tabeli: put z attribute_not_exists, update z warunkiem '#s = :from', licznik zapisów update."""

    def __init__(self):
        self.items = {}
        self.updates = 0

    def put_item(self, Item, ConditionExpression=None):
        if ConditionExpression and Item["requestId"] in self.items:
            raise ConditionalCheckFailed()
        self.items[Item["requestId"]] = json.loads(json.dumps(Item))

    def get_item(self, Key, ConsistentRead=False):
        item = self.items.get(Key["requestId"])
        return {"Item": json.loads(json.dumps(item))} if item else {}

    def update_item(self, Key, UpdateExpression, ConditionExpression, ExpressionAttributeNames,
                    ExpressionAttributeValues):
        item = self.items[Key["requestId"]]
        names, values = ExpressionAttributeNames, ExpressionAttributeValues
        assert ConditionExpression in ("#s = :from", "#s = :from AND attribute_not_exists(transientInjectedAt)")
        if item[names["#s"]] != values[":from"]:
            raise ConditionalCheckFailed()
        if "attribute_not_exists(transientInjectedAt)" in ConditionExpression and "transientInjectedAt" in item:
            raise ConditionalCheckFailed()
        for part in UpdateExpression.removeprefix("SET ").split(","):
            attr, val = (x.strip() for x in part.split("="))
            item[names.get(attr, attr)] = json.loads(json.dumps(values[val]))
        self.updates += 1


class FakeSqs:
    def __init__(self):
        self.sent = []
        self.fail = False

    def send_message(self, QueueUrl, MessageBody):
        if self.fail:
            raise TimeoutError("symulowany brak potwierdzenia SQS")
        self.sent.append(json.loads(MessageBody))
        return {"MessageId": f"m-{len(self.sent)}"}


def post(body):
    raw = body if isinstance(body, str) else json.dumps(body)
    return handler.lambda_handler({"routeKey": "POST /requests", "body": raw,
                                   "headers": {"host": "api.test"}}, None)


def get(rid):
    return handler.lambda_handler({"routeKey": "GET /requests/{id}", "pathParameters": {"id": rid}}, None)


def order(**kw):
    body = {"requestId": RID, "scenario": "normal", "payload": {"sku": "SKU-A", "quantity": 2}}
    body.update(kw)
    return body


def sqs_record(rid, message_id="msg-1", receive_count="1"):
    return {"messageId": message_id, "body": json.dumps({"requestId": rid}),
            "attributes": {"ApproximateReceiveCount": receive_count}}


class Base(unittest.TestCase):
    def setUp(self):
        self.table, self.sqs = FakeTable(), FakeSqs()
        handler._table, handler._sqs = self.table, self.sqs

    def body(self, r):
        return json.loads(r["body"])


class ApiTest(Base):
    def test_new_post_saves_pending_sends_message_and_returns_202(self):
        r = post(order())
        self.assertEqual(r["statusCode"], 202)
        self.assertEqual(self.body(r)["statusUrl"], f"https://api.test/requests/{RID}")
        self.assertEqual(self.sqs.sent, [{"requestId": RID}])  # ten sam requestId w komunikacie
        self.assertEqual(self.body(get(RID)),
                         {"requestId": RID, "status": "PENDING", "apiVersion": handler.API_VERSION})

    def test_send_failure_gives_503_keeps_pending_and_retry_with_same_id_works(self):
        self.sqs.fail = True
        r = post(order())
        self.assertEqual(r["statusCode"], 503)
        self.assertEqual(self.table.items[RID]["status"], "PENDING")  # zapis został
        self.sqs.fail = False
        r = post(order())  # bezpieczne ponowienie: rekord PENDING już istnieje
        self.assertEqual(r["statusCode"], 202)
        self.assertEqual(self.sqs.sent, [{"requestId": RID}])

    def test_existing_draft_moves_to_pending(self):
        self.table.items[RID] = {**order(), "status": "DRAFT", "apiVersion": "1.0"}
        self.assertEqual(post(order())["statusCode"], 202)
        self.assertEqual(self.table.items[RID]["status"], "PENDING")
        self.assertEqual(self.sqs.sent, [{"requestId": RID}])

    def test_post_for_completed_returns_200_with_result_and_sends_nothing(self):
        post(order())
        worker.lambda_handler({"Records": [sqs_record(RID)]}, None)
        sent_before = len(self.sqs.sent)
        r = post(order(payload={"quantity": 2, "sku": "SKU-A"}))  # inna kolejność kluczy
        self.assertEqual(r["statusCode"], 200)
        self.assertEqual(self.body(r)["result"], {"decision": "APPROVED", "reason": "IN_STOCK"})
        self.assertEqual(len(self.sqs.sent), sent_before)

    def test_changed_data_gives_409_and_keeps_original(self):
        post(order())
        r = post(order(payload={"sku": "SKU-A", "quantity": 3}))
        self.assertEqual(r["statusCode"], 409)
        self.assertEqual(self.table.items[RID]["payload"]["quantity"], 2)

    def test_changed_data_after_completed_gives_409(self):
        post(order())
        worker.lambda_handler({"Records": [sqs_record(RID)]}, None)
        self.assertEqual(post(order(scenario="transient_once"))["statusCode"], 409)
        self.assertEqual(self.table.items[RID]["status"], "COMPLETED")

    def test_invalid_input_gives_400_and_nothing_saved(self):
        cases = ['{"requestId": ', order(requestId="abc"), order(scenario="fast"),
                 order(payload={"sku": "SKU-A", "quantity": 0}), order(payload={"sku": "", "quantity": 1}),
                 order(payload={"sku": "SKU-A", "quantity": True}),
                 order(payload={"sku": "SKU-A", "quantity": 1.5}), order(extra=1)]
        for body in cases:
            with self.subTest(body=body):
                self.assertEqual(post(body)["statusCode"], 400)
        self.assertEqual(self.table.items, {})
        self.assertEqual(self.sqs.sent, [])

    def test_unstorable_or_unhashable_values_give_400_not_500(self):
        bad = [{**order(), "scenario": []}, {**order(), "scenario": {}},
               {**order(), "payload": {"sku": "SKU-A", "quantity": 10**38}},
               {**order(), "payload": {"sku": "\ud800", "quantity": 1}}]
        for body in bad:
            ev = {"routeKey": "POST /requests", "body": json.dumps(body), "headers": {"host": "api.test"}}
            with self.subTest(body=ascii(body)):
                self.assertEqual(handler.lambda_handler(ev, None)["statusCode"], 400)

    def test_base64_body_from_api_gateway_is_decoded(self):
        import base64
        raw = base64.b64encode(json.dumps(order()).encode()).decode()
        ev = {"routeKey": "POST /requests", "body": raw, "isBase64Encoded": True, "headers": {"host": "api.test"}}
        self.assertEqual(handler.lambda_handler(ev, None)["statusCode"], 202)
        self.assertEqual(handler.lambda_handler({**ev, "body": "%%%"}, None)["statusCode"], 400)

    def test_unknown_uuid_gives_404_and_non_uuid_400(self):
        self.assertEqual(get("f8a1766e-02f3-4c22-a181-246c6263c983")["statusCode"], 404)
        self.assertEqual(get("nie-uuid")["statusCode"], 400)

    def test_rest_api_v1_event_is_routed(self):
        ev = {"httpMethod": "POST", "resource": "/requests", "body": json.dumps(order()),
              "headers": {"Host": "x.local"}, "requestContext": {"stage": "dev"}}
        r = handler.lambda_handler(ev, None)
        self.assertEqual(r["statusCode"], 202)
        self.assertEqual(self.body(r)["statusUrl"], f"https://x.local/dev/requests/{RID}")


class WorkerTest(Base):
    def test_pending_becomes_completed_and_get_shows_result(self):
        post(order())
        out = worker.lambda_handler({"Records": [sqs_record(RID)]}, None)
        self.assertEqual(out, {"batchItemFailures": []})
        g = self.body(get(RID))
        self.assertEqual(g["status"], "COMPLETED")
        self.assertEqual(g["result"], {"decision": "APPROVED", "reason": "IN_STOCK"})

    def test_redelivery_keeps_result_and_skips_second_final_write(self):
        post(order())
        worker.lambda_handler({"Records": [sqs_record(RID, receive_count="1")]}, None)
        first = json.loads(json.dumps(self.table.items[RID]))
        self.assertEqual(worker.process(sqs_record(RID, receive_count="2")), "skipped")
        self.assertEqual(self.table.updates, 1)  # drugi zapis końcowy pominięty
        self.assertEqual(self.table.items[RID], first)  # wynik i completedAt bez zmian

    def test_concurrent_delivery_only_one_write_wins(self):
        post(order())
        # symulacja: drugi konsument odczytał PENDING, zanim pierwszy zapisał wynik
        stale = self.table.get_item(Key={"requestId": RID})
        worker.process(sqs_record(RID))
        self.table.get_item = lambda Key, ConsistentRead=False: stale
        self.assertEqual(worker.process(sqs_record(RID, "msg-2")), "skipped")
        self.assertEqual(self.table.updates, 1)

    def test_batch_failure_reports_only_broken_record(self):
        post(order())
        other = "f8a1766e-02f3-4c22-a181-246c6263c983"  # brak rekordu -> błąd tego jednego komunikatu
        out = worker.lambda_handler({"Records": [sqs_record(RID, "ok-1"), sqs_record(other, "bad-2")]}, None)
        self.assertEqual(out, {"batchItemFailures": [{"itemIdentifier": "bad-2"}]})
        self.assertEqual(self.table.items[RID]["status"], "COMPLETED")

    def test_worker_uses_decision_module(self):
        post(order(payload={"sku": "SKU-B", "quantity": 3}))
        worker.lambda_handler({"Records": [sqs_record(RID)]}, None)
        self.assertEqual(self.table.items[RID]["result"], {"decision": "REJECTED", "reason": "OUT_OF_STOCK"})


class TransientOnceTest(Base):
    def test_first_attempt_fails_second_applies_rules(self):
        post(order(scenario="transient_once", payload={"sku": "SKU-A", "quantity": 4}))
        out1 = worker.lambda_handler({"Records": [sqs_record(RID, "m1", "1")]}, None)
        self.assertEqual(out1, {"batchItemFailures": [{"itemIdentifier": "m1"}]})  # wiadomość wraca do kolejki
        self.assertEqual(self.body(get(RID))["status"], "PENDING")  # awaria przejściowa to NIE odrzucenie
        out2 = worker.lambda_handler({"Records": [sqs_record(RID, "m1", "2")]}, None)
        self.assertEqual(out2, {"batchItemFailures": []})
        g = self.body(get(RID))
        self.assertEqual((g["status"], g["result"]), ("COMPLETED", {"decision": "APPROVED", "reason": "IN_STOCK"}))

    def test_signal_is_in_table_not_in_process_memory(self):
        # druga próba w "nowym środowisku": świeży moduł nie ma żadnej pamięci poprzedniej próby
        import importlib
        post(order(scenario="transient_once"))
        worker.lambda_handler({"Records": [sqs_record(RID)]}, None)
        importlib.reload(worker)
        handler._table = self.table
        worker.lambda_handler({"Records": [sqs_record(RID, receive_count="2")]}, None)
        self.assertEqual(self.table.items[RID]["status"], "COMPLETED")

    def test_api_retry_with_new_message_does_not_fail_again(self):
        # ponowienie przez API wysyła NOWĄ wiadomość (receiveCount znów 1) - znacznik w tabeli i tak działa
        post(order(scenario="transient_once"))
        worker.lambda_handler({"Records": [sqs_record(RID, "m1", "1")]}, None)
        out = worker.lambda_handler({"Records": [sqs_record(RID, "m2", "1")]}, None)
        self.assertEqual(out, {"batchItemFailures": []})
        self.assertEqual(self.table.items[RID]["status"], "COMPLETED")

    def test_normal_scenario_never_fails(self):
        post(order())
        self.assertEqual(worker.lambda_handler({"Records": [sqs_record(RID)]}, None), {"batchItemFailures": []})


if __name__ == "__main__":
    unittest.main()
