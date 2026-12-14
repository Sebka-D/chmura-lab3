# Lab 6 – analiza wyników próbki

Wygenerowano: 2026-12-14 20:41:54  |  API: `AWS HTTP API, eu-central-1`  |  próbka: `s3://chmura-sd-zlecenia/student-sd/input/zamowienia.csv`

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
| O01 | standard | normal | SKU-A | 1 | `ab2a1506-1eff-47df-9e52-776bedce5c8d` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O02 | standard | normal | SKU-A | 3 | `98492f07-39ce-4bc3-9464-01f90f628bc2` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O03 | standard | normal | SKU-B | 2 | `39bf8a50-871e-49e3-ae48-f6ceffe90e03` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O04 | standard | normal | SKU-B | 3 | `3d8082d8-15fb-4905-a79c-d8d64f8a4dc0` | 202 | COMPLETED | REJECTED | OUT_OF_STOCK |
| O05 | limit | normal | SKU-A | 5 | `df433e70-f15b-4802-8e01-a7e4e8ae7106` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O06 | limit | normal | SKU-A | 6 | `0ef3ffd1-d6fb-443c-8c11-a414f8fe043f` | 202 | COMPLETED | REJECTED | OUT_OF_STOCK |
| O07 | limit | normal | SKU-B | 4 | `3b477356-7f93-45ba-a63a-5bf18b212702` | 202 | COMPLETED | REJECTED | OUT_OF_STOCK |
| O08 | limit | normal | SKU-X | 1 | `5f0a260d-13dd-43fb-87f7-51cc92f41406` | 202 | COMPLETED | REJECTED | UNKNOWN_SKU |
| O09 | retry | transient_once | SKU-A | 1 | `d8543b62-0d77-4456-9e4b-70888f7fe1a2` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O10 | retry | transient_once | SKU-A | 4 | `2393a905-92d4-4f8f-a1fb-e51d66493455` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O11 | retry | transient_once | SKU-B | 1 | `ca4a4261-2bcf-48d3-a04d-e7f40fcafaa9` | 202 | COMPLETED | APPROVED | IN_STOCK |
| O12 | retry | transient_once | SKU-B | 2 | `80a216f7-bfc8-4df3-8ee5-4a19b0942fe3` | 202 | COMPLETED | APPROVED | IN_STOCK |

## Ręczne sprawdzenie jednego przypadku z grupy limit

O07: `SKU-B`, quantity = 4. Dostępność SKU-B w migawce = 2. 4 > 2, więc reguła daje **REJECTED / OUT_OF_STOCK**. Wynik z API: **REJECTED / OUT_OF_STOCK** (zgodny).

## Wniosek

Odstaje grupa **limit** (75% odrzuceń wobec 25% w standard i 0% w retry). Jej wiersze celowo leżą na granicy lub ponad dostępnością: O05 (SKU-A, 5) to dokładnie limit, więc APPROVED; O06 (SKU-A, 6) i O07 (SKU-B, 4) przekraczają dostępność 5 i 2 → OUT_OF_STOCK; O08 ma nieznany kod SKU-X → UNKNOWN_SKU. O wyniku decydują więc `sku` (który limit, czy produkt istnieje) i `quantity` (względem limitu). W grupie standard odrzucony jest tylko O04 (SKU-B, 3 > 2). Grupa retry ma 0% odrzuceń mimo awarii przejściowej w pierwszej próbie każdego zlecenia: `scenario` wpływa na liczbę prób, ale nie na decyzję, bo po ponowieniu stosowane są zwykłe reguły (ilości 1–4 dla SKU-A i 1–2 dla SKU-B mieszczą się w limitach).

Zgodność z tabelą referencyjną: **pełna**.
