"""Testy jednostkowe Lambdy API (bez AWS): atrapa tabeli DynamoDB z zapisem warunkowym.
Uruchom:  python -m unittest discover -s tests -v
"""
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
import handler  # noqa: E402

RID = "8b4efb83-a38e-45ba-9604-f2ab89f833e4"


class ConditionalCheckFailed(Exception):
    response = {"Error": {"Code": "ConditionalCheckFailedException"}}


class FakeTable:
    def __init__(self):
        self.items = {}

    def put_item(self, Item, ConditionExpression=None):
        if ConditionExpression and Item["requestId"] in self.items:
            raise ConditionalCheckFailed()
        self.items[Item["requestId"]] = json.loads(json.dumps(Item))

    def get_item(self, Key, ConsistentRead=False):
        item = self.items.get(Key["requestId"])
        return {"Item": item} if item else {}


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


class HandlerTest(unittest.TestCase):
    def setUp(self):
        self.table = FakeTable()
        handler._table = self.table

    def test_post_then_get_returns_draft(self):
        r = post(order())
        self.assertEqual(r["statusCode"], 201)
        self.assertEqual(json.loads(r["body"])["statusUrl"], f"https://api.test/requests/{RID}")
        g = json.loads(get(RID)["body"])
        self.assertEqual(g, {"requestId": RID, "status": "DRAFT", "apiVersion": handler.API_VERSION})

    def test_same_data_again_gives_200_and_one_draft(self):
        post(order())
        # inna kolejność kluczy w payload - to wciąż te same dane
        r = post(order(payload={"quantity": 2, "sku": "SKU-A"}))
        self.assertEqual(r["statusCode"], 200)
        self.assertEqual(len(self.table.items), 1)

    def test_changed_data_gives_409_and_keeps_original(self):
        post(order())
        r = post(order(payload={"sku": "SKU-A", "quantity": 3}))
        self.assertEqual(r["statusCode"], 409)
        self.assertEqual(self.table.items[RID]["payload"]["quantity"], 2)

    def test_invalid_input_gives_400_and_nothing_saved(self):
        cases = ['{"requestId": ', order(requestId="abc"), order(scenario="fast"),
                 order(payload={"sku": "SKU-A", "quantity": 0}), order(payload={"sku": "", "quantity": 1}),
                 order(payload={"sku": "SKU-A", "quantity": True}), order(payload={"sku": "SKU-A", "quantity": 1.5}),
                 order(extra=1)]
        for body in cases:
            with self.subTest(body=body):
                self.assertEqual(post(body)["statusCode"], 400)
        self.assertEqual(self.table.items, {})

    def test_unknown_uuid_gives_404(self):
        self.assertEqual(get("f8a1766e-02f3-4c22-a181-246c6263c983")["statusCode"], 404)

    def test_rest_api_v1_event_is_routed(self):
        ev = {"httpMethod": "POST", "resource": "/requests", "body": json.dumps(order()),
              "headers": {"Host": "x.local"}, "requestContext": {"stage": "dev"}}
        r = handler.lambda_handler(ev, None)
        self.assertEqual(r["statusCode"], 201)
        self.assertEqual(json.loads(r["body"])["statusUrl"], f"https://x.local/dev/requests/{RID}")
        ev = {"httpMethod": "GET", "resource": "/requests/{id}", "pathParameters": {"id": RID}}
        self.assertEqual(handler.lambda_handler(ev, None)["statusCode"], 200)

    def test_get_with_non_uuid_gives_400(self):
        self.assertEqual(get("nie-uuid")["statusCode"], 400)


if __name__ == "__main__":
    unittest.main()
