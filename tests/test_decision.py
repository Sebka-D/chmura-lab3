"""Testy modułu decyzji - same dane wejściowe, bez AWS i bez atrap.
Uruchom:  python -m unittest discover -s tests -v
"""
import csv
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "app"))
from decision import decide  # noqa: E402


def d(sku, quantity):
    return decide({"sku": sku, "quantity": quantity})


class LimitTest(unittest.TestCase):
    def test_at_limit_is_approved(self):  # granica włącznie
        self.assertEqual(d("SKU-A", 5), {"decision": "APPROVED", "reason": "IN_STOCK"})
        self.assertEqual(d("SKU-B", 2), {"decision": "APPROVED", "reason": "IN_STOCK"})

    def test_over_limit_is_rejected(self):
        self.assertEqual(d("SKU-A", 6), {"decision": "REJECTED", "reason": "OUT_OF_STOCK"})
        self.assertEqual(d("SKU-B", 3), {"decision": "REJECTED", "reason": "OUT_OF_STOCK"})

    def test_below_limit_is_approved(self):
        self.assertEqual(d("SKU-A", 1)["decision"], "APPROVED")

    def test_unknown_product_is_rejected(self):
        self.assertEqual(d("SKU-X", 1), {"decision": "REJECTED", "reason": "UNKNOWN_SKU"})
        self.assertEqual(d("sku-a", 1)["reason"], "UNKNOWN_SKU")  # kod rozróżnia wielkość liter

    def test_same_snapshot_for_every_order(self):
        # kolejne zlecenia nie zmniejszają dostępności
        self.assertEqual([d("SKU-B", 2)["decision"] for _ in range(3)], ["APPROVED"] * 3)


class SampleReferenceTest(unittest.TestCase):
    """Cała próbka z dane/zamowienia.csv daje tabelę referencyjną z karty (bez awarii przejściowych)."""

    def test_reference_rejection_counts(self):
        with open(ROOT / "dane" / "zamowienia.csv", encoding="utf-8") as f:
            rows = list(csv.DictReader(f))
        self.assertEqual(len(rows), 12)
        rejected = {}
        for r in rows:
            res = decide({"sku": r["sku"], "quantity": int(r["quantity"])})
            rejected[r["group"]] = rejected.get(r["group"], 0) + (res["decision"] == "REJECTED")
        self.assertEqual(rejected, {"standard": 1, "limit": 3, "retry": 0})


if __name__ == "__main__":
    unittest.main()
