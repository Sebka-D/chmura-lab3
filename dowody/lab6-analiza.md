# Lab 6 – analiza wyników próbki

Wygenerowano: 2026-12-11 15:53:54  |  API: `http://myb31kiz7w.execute-api.localhost.localstack.cloud:4566/dev`  |  próbka: `s3://chmura-sd-zlecenia/student-sd/input/zamowienia.csv`

## Tabela liczebności

| Grupa | Wysłane | Zakończone | Odrzucone biznesowo | Odsetek | Przyczyny odrzuceń | Referencja | Zgodne |
| --- | --- | --- | --- | --- | --- | --- | --- |
| standard | 4 | 4 | 1 | **25%** | OUT_OF_STOCK ×1 | 4 / 1 / 25% | tak |
| limit | 4 | 4 | 3 | **75%** | OUT_OF_STOCK ×2, UNKNOWN_SKU ×1 | 4 / 3 / 75% | tak |
| retry | 4 | 4 | 0 | **0%** | – | 4 / 0 / 0% | tak |

Odsetek = odrzucone (REJECTED) / zakończone (COMPLETED) w grupie, każdy requestId liczony raz, grupowanie po kolumnie `group` z CSV. Awaria przejściowa nie jest odrzuceniem: zlecenie wraca do kolejki i kończy się zwykłą decyzją.

## Wiersze

| caseId | group | scenario | sku | quantity | requestId | POST | status | decision | reason |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| O01 | standard | normal | SKU-A | 1 | `73d8829d-8340-487c-bac7-24fef8f8ad0d` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O02 | standard | normal | SKU-A | 3 | `7c62d2ff-abae-4ff8-8e6f-f6b206842572` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O03 | standard | normal | SKU-B | 2 | `4d4e7f40-3001-4864-b34f-5a8b2f38eb13` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O04 | standard | normal | SKU-B | 3 | `fe9ed910-6dd6-49bf-a6fa-c60b5ec044fc` | 202 | COMPLETED | REJECTED | OUT_OF_STOCK |
| O05 | limit | normal | SKU-A | 5 | `ea894488-b6d7-44a0-9b9b-4c2420e0548f` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O06 | limit | normal | SKU-A | 6 | `f451c8fe-d90f-47b6-854b-b0142a015713` | 202 | COMPLETED | REJECTED | OUT_OF_STOCK |
| O07 | limit | normal | SKU-B | 4 | `be4ee507-f596-4eb5-ad53-a3d08dcc112b` | 202 | COMPLETED | REJECTED | OUT_OF_STOCK |
| O08 | limit | normal | SKU-X | 1 | `b45bb37f-79cb-436c-a75a-0568ca583c4d` | 202 | COMPLETED | REJECTED | UNKNOWN_SKU |
| O09 | retry | transient_once | SKU-A | 1 | `fd10064e-6718-429c-ae43-c9bdc87e9dc8` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O10 | retry | transient_once | SKU-A | 4 | `9398dcae-9e3f-4333-b7f2-035f3967547f` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O11 | retry | transient_once | SKU-B | 1 | `e7607f50-dad0-4856-807c-0e7bd7c74ab8` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O12 | retry | transient_once | SKU-B | 2 | `e23a31e5-2acb-445d-ad41-765bee8a776a` | 202 | COMPLETED | APPROVED | IN_STOCK |

## Ręczne sprawdzenie jednego przypadku z grupy limit

O07: `SKU-B`, quantity = 4. Dostępność SKU-B w migawce = 2. 4 > 2, więc reguła daje **REJECTED / OUT_OF_STOCK**. Wynik z API: **REJECTED / OUT_OF_STOCK** (zgodny).

## Wniosek

Odstaje grupa **limit** (75% odrzuceń wobec 25% w standard i 0% w retry). Jej wiersze celowo leżą na granicy lub ponad dostępnością: O05 (SKU-A, 5) to dokładnie limit, więc APPROVED; O06 (SKU-A, 6) i O07 (SKU-B, 4) przekraczają dostępność 5 i 2 → OUT_OF_STOCK; O08 ma nieznany kod SKU-X → UNKNOWN_SKU. O wyniku decydują więc `sku` (który limit, czy produkt istnieje) i `quantity` (względem limitu). W grupie standard odrzucony jest tylko O04 (SKU-B, 3 > 2). Grupa retry ma 0% odrzuceń mimo awarii przejściowej w pierwszej próbie każdego zlecenia: `scenario` wpływa na liczbę prób, ale nie na decyzję, bo po ponowieniu stosowane są zwykłe reguły (ilości 1–4 dla SKU-A i 1–2 dla SKU-B mieszczą się w limitach).

Zgodność z tabelą referencyjną: **pełna**.
