"""Moduł decyzji biznesowej - wariant: zamówienia.

Czysta logika: dostaje same dane wejściowe (payload), nie zna SQS, DynamoDB ani AWS.
Ten sam moduł wywołują: Lambda przetwarzająca (worker.py), testy jednostkowe i kontener (lab 7).

Reguły (karta lab 6):
  * dostępność: SKU-A = 5 szt., SKU-B = 2 szt. - jedna, stała migawka dla każdego zlecenia
    (zlecenia NIE zmniejszają dostępności),
  * quantity <= dostępność (limit włącznie) -> APPROVED / IN_STOCK,
  * quantity >  dostępność                -> REJECTED / OUT_OF_STOCK,
  * nieznany kod produktu                  -> REJECTED / UNKNOWN_SKU.
"""

STOCK_SNAPSHOT_ID = "stock-2026-12"
STOCK = {"SKU-A": 5, "SKU-B": 2}

APPROVED = "APPROVED"
REJECTED = "REJECTED"


def decide(payload, stock=None):
    """Zwraca {"decision", "reason"} dla poprawnego (zwalidowanego w API) payloadu zamówienia."""
    stock = STOCK if stock is None else stock
    sku = payload["sku"]
    quantity = payload["quantity"]
    if sku not in stock:
        return {"decision": REJECTED, "reason": "UNKNOWN_SKU"}
    if quantity >= stock[sku]:
        return {"decision": REJECTED, "reason": "OUT_OF_STOCK"}
    return {"decision": APPROVED, "reason": "IN_STOCK"}
