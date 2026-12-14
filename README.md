# UWB Chmura – projekt: asynchroniczne przetwarzanie zleceń (wariant: zamówienia)

Karty: valdemarcz/UWB. Każde laboratorium rozbudowuje to repozytorium.

| Lab | Zakres | Sekcja |
| --- | --- | --- |
| 3 | IAM i prywatne dane w S3 | [Lab 3](#lab-3--iam-i-prywatne-dane-w-s3) |
| 4 | HTTP API i stan w DynamoDB | [Lab 4](#lab-4--http-api-i-stan-w-dynamodb) |
| 5 | SQS i Lambda przetwarzająca | [Lab 5](#lab-5--sqs-i-lambda-przetwarzająca) |
| 6 | Reguły biznesowe i analiza wyników | [Lab 6](#lab-6--reguły-biznesowe-i-analiza-wyników) |
| 7 | Docker i wdrożenie z GitHub Actions | [Lab 7](#lab-7--docker-i-wdrożenie-z-github-actions) |
| 8 | Kubernetes, rollback i odbiór | [Lab 8](#lab-8--kubernetes-rollback-i-odbiór) |

Opis projektu numeruje te etapy od 1 (etap 1 = Lab 3, etap 6 = Lab 8). Zgodność działającego API ze wspólnym kontraktem
sprawdza `python scripts/kontrakt.py <adres API>`.

# Lab 3 – IAM i prywatne dane w S3

## Ustalenia projektu

| Pozycja | Wartość |
| --- | --- |
| Wariant | **Zamówienia** (`sku`, `quantity` → `APPROVED` / `REJECTED`) |
| Region | `eu-central-1` (Frankfurt) |
| Środowisko | lokalnie, Docker Compose: **MinIO** (API S3 + STS, polityki IAM egzekwowane) – dowód; LocalStack – próba pomocnicza (patrz niżej). Przy przejściu na konto kursowe AWS zmienia się tylko endpoint/nazwa bucketu, polityka zostaje ta sama |
| Bucket | `chmura-sd-zlecenia` (własny bucket; do potwierdzenia z prowadzącym, czy zamiast tego prefiks w buckecie kursowym) |
| Oznaczanie zasobów | prefiks nazw `sd` (`chmura-sd-*`, `lab3-reader-sd`), prefiks kluczy `student-sd/`, tagi `projekt=chmura-uwb`, `wlasciciel=sd`, `lab=NN` |

## Klucze w S3

| Klucz | Znaczenie | Rola `lab3-reader-sd` |
| --- | --- | --- |
| `student-sd/input/zamowienia.csv` | próbka wejściowa (nagłówek + 12 rekordów), używana w kolejnych labach | **może czytać** |
| `kontrola/obiekt-kontrolny.csv` | wydzielony plik kontrolny poza zakresem odczytu | **brak dostępu → AccessDenied** |

Prefiksy różnią się pierwszym segmentem klucza: polityka roli zezwala na `s3:GetObject` tylko dla
`arn:aws:s3:::chmura-sd-zlecenia/student-sd/*`, więc `kontrola/...` nie pasuje do żadnego `Allow` (domyślna odmowa).

## Tożsamości

| Tożsamość | Do czego | Uprawnienia |
| --- | --- | --- |
| **deployer** – `deployer-sd` (administrator MinIO / konto główne LocalStack) | tworzy bucket, wgrywa oba pliki, tworzy tożsamość i politykę | pełne |
| **reader** – rola `lab3-reader-sd`: sesja STS (`AssumeRole`) użytkownika `reader-sd` z polityką `odczyt-student-sd` | **obie próby odczytu** | tylko `iam/reader-policy.json` |

Oba odczyty wykonuje **ta sama** tożsamość (reader), więc różnica wyniku wynika tylko z prefiksu klucza.

## Decyzja: odczyt czy listowanie

Przetwarzanie zna klucz pliku (`student-sd/input/zamowienia.csv`), więc do pobrania wystarcza `s3:GetObject`.
Listowanie (`s3:ListBucket`) to osobna operacja na buckecie. Dodałem je tylko dla wygody, z warunkiem
`s3:prefix = student-sd/*`, żeby rola nie widziała kluczy innych prefiksów.

## Bezpieczeństwo

- Block Public Access: w LocalStack wszystkie 4 opcje `true` (`get-public-access-block`); w MinIO (brak tego API) bucket ma dostęp anonimowy `private`, a niepodpisane żądanie GET zwraca `AccessDenied`.
- Brak polityki publicznej bucketu i publicznych ACL.
- Token LocalStack tylko w `.env` (w `.gitignore`); w repo jest `.env.example`.

## Dlaczego MinIO, a nie tylko LocalStack

Pierwsza próba była w LocalStack z `ENFORCE_IAM=1` (`scripts/lab3-localstack.sh`). Wynik:
`dowody/lab3-localstack-bez-egzekwowania-iam.txt`. Odczyt kontrolny **przeszedł**, bo darmowa licencja LocalStack
(Hobby) nie egzekwuje polityk IAM; według dokumentacji ta funkcja jest tylko w planach Base/Ultimate.
To pokazuje „typowy błąd” z karty: brak odmowy nie znaczy, że polityka działa.
Dlatego próbę odczytu wykonuję w MinIO, który ma zgodne API S3/STS i egzekwuje te same polityki w składni AWS
(ten sam plik `iam/reader-policy.json`).

## Uruchomienie

```bash
cp .env.example .env              # hasła MinIO (i token LocalStack)
docker compose up -d minio
bash scripts/lab3-minio.sh        # wynik: dowody/lab3-dowod.txt
docker compose down
```

## Wynik (dowód: `dowody/lab3-dowod.txt`, zrzut `dowody/lab3-oba-odczyty.png`)

Obie próby wykonane **tą samą tożsamością**: rola `lab3-reader-sd` (jedna sesja STS).

| Próba | Klucz | Prefiks | Wynik |
| --- | --- | --- | --- |
| Odczyt 1 | `student-sd/input/zamowienia.csv` | `student-sd/` – w zakresie polityki | **OK**, plik pobrany: nagłówek + 12 rekordów |
| Odczyt 2 | `kontrola/obiekt-kontrolny.csv` | `kontrola/` – poza zakresem | **AccessDenied** (obiekt istnieje – potwierdzone `head-object` jako deployer) |
| Listowanie | `--prefix student-sd/` | w zakresie | OK |
| Listowanie | `--prefix kontrola/` / bez prefiksu | poza zakresem | AccessDenied |
| Anonimowo | `student-sd/input/zamowienia.csv` | – | AccessDenied (bucket prywatny) |

## Na kolejne laboratoria

Repozytorium, region `eu-central-1`, prefiks `student-sd/`, plik `s3://chmura-sd-zlecenia/student-sd/input/zamowienia.csv`.
Do ustalenia z prowadzącym: konto kursowe AWS i ewentualny przydzielony prefiks w buckecie kursowym.

# Lab 4 – HTTP API i stan w DynamoDB

> Od Lab 5 nowy POST zwraca **202** i zapisuje `PENDING` (opis niżej). Wyniki poniżej dotyczą commita z Lab 4 (`7e4d3c5`).

## Zasoby (region `eu-central-1`, tagi `projekt=chmura-uwb`, `wlasciciel=sd`, `lab=04`)

| Zasób | Nazwa | Uwagi |
| --- | --- | --- |
| Tabela DynamoDB | `chmura-sd-requests` | klucz partycji `requestId` (S), on-demand |
| Rola wykonawcza | `chmura-sd-api-role` | `infra/api-role-policy.json`: tylko `dynamodb:PutItem`/`GetItem` na tej tabeli + zapis logów do `/aws/lambda/chmura-sd-api` |
| Lambda API | `chmura-sd-api` | `app/handler.py`, Python 3.12, zmienne `TABLE_NAME`, `API_VERSION` |
| API Gateway | `chmura-sd-http-api` | trasy `POST /requests`, `GET /requests/{id}`, integracja proxy do Lambdy |

**API Gateway lokalnie:** darmowa licencja LocalStack nie zawiera HTTP API (apigatewayv2), błąd:
*„the apigatewayv2 service is not included within your LocalStack license”*. Lokalnie wdrażam więc REST API
z integracją `AWS_PROXY` (te same dwie trasy, etap `dev`). Funkcja obsługuje oba formaty zdarzeń
(HTTP API payload 2.0: `routeKey`; REST API 1.0: `httpMethod` + `resource`). Na koncie AWS `infra/deploy.sh`
tworzy HTTP API (`ENDPOINT= ACCOUNT=<id> bash infra/deploy.sh`).

**Dostęp do tras:** `NONE` (publiczne), bo kurs nie ustalił jeszcze innego sposobu. Jeśli prowadzący wymaga
`AWS_IAM`, w `deploy.sh` zmienia się `--authorization-type`, a klient podpisuje żądania SigV4.

## Kontrakt – decyzje

| Element | Decyzja |
| --- | --- |
| `apiVersion` | tekst, np. `"1.1"`; od Lab 7 stała w `app/version.py` (wcześniej zmienna środowiskowa) |
| Walidacja POST | poprawny JSON-obiekt; dokładnie pola `requestId`, `scenario`, `payload`; `requestId` = UUID tekstowy; `scenario` ∈ {`normal`, `transient_once`}; `payload` = dokładnie `sku` (niepusty tekst) i `quantity` (int > 0, najwyżej 38 cyfr, bez `true`/`1.5`) |
| Kody błędów | `INVALID_JSON`, `VALIDATION_ERROR` (400), `NOT_FOUND` (404), `CONFLICT` (409), od Lab 5 `QUEUE_UNAVAILABLE` (503) |
| Kody `reason` | `IN_STOCK` (APPROVED), `OUT_OF_STOCK`, `UNKNOWN_SKU` (REJECTED); w lab. 5 tymczasowo `QUANTITY_LIMIT_EXCEEDED` |
| Pierwszy POST | `put_item` z warunkiem `attribute_not_exists(requestId)` → **201**, stan `DRAFT`, `statusUrl` |
| Powtórny POST, te same dane | warunek nie przechodzi → odczyt rekordu → porównanie wartości (`dict`, kolejność kluczy bez znaczenia) → **200**, jeden szkic |
| Powtórny POST, inne dane | **409**, rekord bez zmian |
| Równoczesne POST z tym samym ID | zapis warunkowy jest atomowy: wygrywa jeden, drugi trafia w ścieżkę 200/409, nic się nie nadpisuje |
| GET | `get_item(ConsistentRead=True)`: odczyt silnie spójny, więc GET zaraz po POST widzi szkic → **200** `{requestId, status, apiVersion}`; brak → **404**; ID nie-UUID → 400 |
| Logi | jedna linia JSON: `{"requestId", "stage", "result"}`, np. `DRAFT_CREATED`, `DUPLICATE_SAME_DATA`, `CONFLICT_DIFFERENT_DATA`, `REJECTED_VALIDATION`, `NOT_FOUND` |

## Uruchomienie

```bash
docker compose up -d localstack
python -m unittest discover -s tests -v     # 7 testów jednostkowych (bez AWS)
bash infra/deploy.sh                          # adres API -> build/api-url.txt
bash scripts/lab4-proby.sh                    # próby z karty -> dowody/lab4-proby-http.txt
```

Wywołanie ręczne (przykład w `requests/przyklad-post.json`, nadaj nowy UUID):

```bash
API=$(cat build/api-url.txt); RID=$(python -c "import uuid;print(uuid.uuid4())")
curl -i -X POST $API/requests -H 'Content-Type: application/json'      -d '{"requestId":"'$RID'","scenario":"normal","payload":{"sku":"SKU-A","quantity":2}}'
curl -i $API/requests/$RID
```

## Wynik (dowód: `dowody/lab4-proby-http.txt`, zrzut `dowody/lab4-proby-http.png`)

| Próba | Oczekiwane | Wynik |
| --- | --- | --- |
| Poprawny POST, potem GET pod `statusUrl` | 201, potem 200 (to samo ID, `DRAFT`, `apiVersion`) | **201 → 200** `{"status":"DRAFT","apiVersion":"1.0"}` |
| Drugi POST, te same dane (inna kolejność kluczy) | 200, jeden szkic | **200**; DynamoDB `Count: 1` |
| POST, zmienione dane, to samo ID | 409, szkic bez zmian | **409**; GET nadal `quantity=2` |
| POST z błędem składni JSON / `quantity: 0` | 400, nic nie zapisane | **400 / 400**; GET tego ID → 404 |
| GET dla innego poprawnego UUID | 404 | **404** |
| CloudWatch Logs | wpis z requestId i wynikiem | `{"requestId": "...", "stage": "POST", "result": "DRAFT_CREATED"}` |

**Test, który wykrywa błąd:** `test_changed_data_gives_409_and_keeps_original` wykryje usunięcie warunku
`attribute_not_exists` (zwykły `put_item` nadpisałby szkic i zwrócił 201 zamiast 409).
`test_same_data_again_gives_200_and_one_draft` wykryje porównywanie surowego tekstu JSON zamiast wartości.

## Na kolejny etap

Adres API: `build/api-url.txt` (lokalnie zmienia się po restarcie LocalStacka, wtedy `bash infra/deploy.sh`),
trasy `POST /requests` i `GET /requests/{id}`, funkcja `chmura-sd-api`, tabela `chmura-sd-requests`,
przykładowe żądanie `requests/przyklad-post.json`.

# Lab 5 – SQS i Lambda przetwarzająca

## Przepływ

```
klient --POST--> API GW --> Lambda chmura-sd-api --PutItem PENDING--> DynamoDB chmura-sd-requests
                                        |  SendMessage {"requestId"}            ^
                                        v                                       | GetItem / UpdateItem (warunek #s = PENDING)
                              SQS chmura-sd-orders --event source mapping--> Lambda chmura-sd-worker
                                        | 3 nieudane odbiory
                                        v
                              SQS chmura-sd-orders-dlq
klient --GET /requests/{id}--> PENDING ... COMPLETED + result
```

## Zasoby (region `eu-central-1`, tag `lab=05`)

| Zasób | Nazwa | Konfiguracja |
| --- | --- | --- |
| Kolejka standardowa | `chmura-sd-orders` | visibility timeout **60 s**, retencja 4 dni, redrive → DLQ po `maxReceiveCount=3` |
| Kolejka błędów | `chmura-sd-orders-dlq` | komunikaty, których nie udało się przetworzyć 3 razy |
| Lambda przetwarzająca | `chmura-sd-worker` | `app/worker.py`, timeout **10 s** |
| Powiązanie | event source mapping kolejka → worker | partia 5, `ReportBatchItemFailures` |
| Rola API | `chmura-sd-api-role` | + `sqs:SendMessage` na `chmura-sd-orders`, + `dynamodb:UpdateItem` |
| Rola przetwarzająca | `chmura-sd-worker-role` | `sqs:ReceiveMessage/DeleteMessage/GetQueueAttributes/ChangeMessageVisibility` tylko na własnej kolejce, `dynamodb:GetItem/UpdateItem` na tabeli, logi do `/aws/lambda/chmura-sd-worker` (`infra/worker-role-policy.json`) |

**Czas działania a czas ukrycia:** timeout funkcji 10 s, visibility timeout 60 s (AWS zaleca co najmniej 6× timeout funkcji).
Wiadomość nie pojawi się ponownie, dopóki trwa jej obsługa. Gdyby visibility był krótszy od czasu obsługi,
SQS oddałby ją drugiemu wywołaniu w trakcie pracy pierwszego.

## Minimalna zawartość komunikatu

```json
{"requestId": "8b4efb83-a38e-45ba-9604-f2ab89f833e4"}
```

Tylko identyfikator. Funkcja przetwarzająca czyta dane zlecenia (`scenario`, `payload`) z DynamoDB odczytem silnie spójnym,
więc tabela jest jedynym źródłem prawdy. Ten sam `requestId` jest w API, w komunikacie, w kluczu tabeli i w każdym logu.

## POST od Lab 5

| Sytuacja | Zachowanie |
| --- | --- |
| Nowe ID | `PutItem` `PENDING` (warunek `attribute_not_exists`) → `SendMessage` → **202** po otrzymaniu `MessageId` |
| Wysyłka do SQS nie potwierdzona (wyjątek, brak `MessageId`) | **503** `QUEUE_UNAVAILABLE`; rekord `PENDING` zostaje |
| Ponowienie, rekord `PENDING` (np. po 503) | te same dane → ponowna wysyłka → **202** (konsument jest idempotentny, więc dodatkowa wiadomość niczego nie psuje) |
| Ponowienie, rekord `DRAFT` (z lab. 4) | `UpdateItem` `DRAFT → PENDING` (warunek `#s = DRAFT`) → wysyłka → **202** |
| Ponowienie, rekord `COMPLETED` | **200** z `result`, bez nowej wiadomości |
| To samo ID, inne dane | **409**, rekord bez zmian (w każdym stanie) |

Stany: `DRAFT → PENDING → COMPLETED` albo `PENDING → COMPLETED`. Nie ma przejścia wstecz:
każda zmiana stanu to `UpdateItem` z warunkiem na stan poprzedni.

## Funkcja przetwarzająca: idempotencja i partie

1. Odczyt rekordu (`ConsistentRead`). `COMPLETED` → log `SKIP_ALREADY_COMPLETED`, koniec. Tak następne wywołanie rozpoznaje zakończoną pracę.
2. Decyzja (prosta reguła na lab. 5): `quantity <= 5` → `APPROVED / IN_STOCK`, w przeciwnym razie `REJECTED / QUANTITY_LIMIT_EXCEEDED`.
3. Zapis `COMPLETED` + `result` z warunkiem `#s = PENDING`. Dwa równoległe wywołania: wygrywa jedno, drugie dostaje
   `ConditionalCheckFailed` → log `SKIP_CONCURRENT_COMPLETED`, wynik nie jest nadpisywany.
4. **Błąd jednego rekordu w partii:** funkcja łapie wyjątek dla tego rekordu i zwraca go w `batchItemFailures`.
   Pozostałe wiadomości z partii są usuwane z kolejki. Nieudana wraca po visibility timeout, a po 3 próbach trafia do DLQ.

Logi (etapy): API `PENDING_SAVED`, `ACCEPTED` (z `messageId`), `SEND_FAILED`, `RETRY_SEND_FOR_EXISTING`, `DUPLICATE_ALREADY_COMPLETED`;
worker `PROCESSING_STARTED` (z `receiveCount`), `DECISION_SAVED`, `SKIP_ALREADY_COMPLETED`, `PROCESSING_FAILED`.

## Uruchomienie

```bash
docker compose up -d localstack
python -m unittest discover -s tests -v     # 14 testów
bash infra/deploy.sh                          # tabela, kolejki, role, 2 funkcje, powiązanie, API
bash scripts/lab5-proby.sh                    # próby z karty -> dowody/lab5-*.txt
```

## Wynik

**Dowód 1** (`dowody/lab5-dowod1-pending-completed.png`): jedno ID, oba stany.
- Powiązanie wyłączone (stan `Disabled` widoczny) → POST **202** → GET **PENDING**, w kolejce 1 wiadomość.
- Powiązanie włączone (`Enabled`) → GET **COMPLETED** `{"decision": "APPROVED", "reason": "IN_STOCK"}`.
- CloudWatch: API `PENDING_SAVED`, `ACCEPTED`; worker `PROCESSING_STARTED`, `DECISION_SAVED`.

**Dowód 2** (`dowody/lab5-dowod2-powtorzenia.png`): powtórzenia.
- A. Powtórny POST dla zakończonego → **200** z `result`.
- B. Ta sama wiadomość wysłana ponownie do kolejki (`aws sqs send-message`) → worker `SKIP_ALREADY_COMPLETED`,
  `completedAt` i decyzja bez zmian, brak drugiego `DECISION_SAVED`.
- C. To samo ID, zmienione dane → **409**, wynik bez zmian.
- D. Kontrolowane 503: Lambda API z adresem nieistniejącej kolejki → **503**, rekord **PENDING**; po przywróceniu
  kolejki ponowienie z tym samym ID → **202** → **COMPLETED** (`REJECTED / QUANTITY_LIMIT_EXCEEDED`, quantity 6).
- E. 14 testów jednostkowych OK, m.in. `test_redelivery_keeps_result_and_skips_second_final_write`,
  `test_concurrent_delivery_only_one_write_wins`, `test_batch_failure_reports_only_broken_record`,
  `test_send_failure_gives_503_keeps_pending_and_retry_with_same_id_works`.

**Test, który wykrywa błąd:** `test_redelivery_keeps_result_and_skips_second_final_write` wykryje usunięcie sprawdzenia
`COMPLETED` i warunku `#s = PENDING`, bo drugie wykonanie zrobiłoby drugi zapis (`updates == 2`) i zmieniło `completedAt`.

# Lab 6 – reguły biznesowe i analiza wyników

## Moduł decyzji (`app/decision.py`)

Czysta funkcja `decide(payload) -> {"decision", "reason"}`: bez SQS, DynamoDB i boto3. Wywołują ją
Lambda przetwarzająca, testy i (w lab. 7) kontener. `worker.py` tylko czyta komunikat i stan, wywołuje moduł i zapisuje wynik.

| Reguła (migawka `stock-2026-12`: SKU-A = 5, SKU-B = 2) | Wynik |
| --- | --- |
| `quantity <= dostępność` (limit włącznie) | `APPROVED / IN_STOCK` |
| `quantity > dostępność` | `REJECTED / OUT_OF_STOCK` |
| `sku` spoza migawki | `REJECTED / UNKNOWN_SKU` |

Każde zlecenie jest rozpatrywane względem tej samej migawki: zatwierdzenia nie zmniejszają dostępności.
Rozróżnienie trzech rzeczy: zła wartość wejściowa → **400** w API (nic nie zapisane); poprawne zlecenie ponad limit →
**COMPLETED** z `REJECTED`; awaria przejściowa → próba przerwana, zlecenie zostaje **PENDING** i jest ponawiane.

## Scenariusz `transient_once`

Kolejne wywołanie Lambdy może trafić do innego środowiska wykonawczego, więc pamięć procesu nie odróżni pierwszej próby.
Sygnałem jest **stan w DynamoDB**: atrybut `transientInjectedAt` ustawiany atomowo
(`#s = PENDING AND attribute_not_exists(transientInjectedAt)`).

1. Pierwsza próba ustawia znacznik → log `TRANSIENT_FAILURE_INJECTED` → wyjątek → rekord w `batchItemFailures`.
2. SQS oddaje wiadomość po visibility timeout (60 s), `ApproximateReceiveCount = 2`.
3. Druga próba widzi znacznik (warunek nie przechodzi) → zwykłe reguły → `DECISION_SAVED`.

Działa także przy ponowieniu przez API (nowa wiadomość, `receiveCount` znów 1), dlatego nie polegam na `receiveCount`.

## Testy (`python -m unittest discover -s tests -v`: 24 testy)

- `tests/test_decision.py`: granica limitu (SKU-A 5, SKU-B 2 → APPROVED), przekroczenie (6, 3 → OUT_OF_STOCK),
  nieznany produkt (SKU-X, `sku-a` → UNKNOWN_SKU), ta sama migawka dla kolejnych zleceń oraz cała próbka CSV → tabela referencyjna.
- `tests/test_handler.py` (`TransientOnceTest`): 1. próba błąd i PENDING, 2. próba COMPLETED; sygnał w tabeli, nie w pamięci
  (przeładowanie modułu); ponowienie przez API nie powoduje drugiej awarii; scenariusz `normal` nigdy nie zawodzi.

**Test, który wykrywa błąd:** `test_at_limit_is_approved` wykryje pomyłkę `<` zamiast `<=` (limit włącznie).
`test_api_retry_with_new_message_does_not_fail_again` wykryje oparcie `transient_once` na `receiveCount`.

## Uruchomienie

```bash
docker compose up -d                 # LocalStack + MinIO (prywatne S3 z lab. 3)
bash infra/deploy.sh
bash scripts/lab6-proby.sh           # 3 przypadki + pobranie próbki rolą lab3-reader-sd + analiza 12 wierszy
```

## Wyniki

**Kontrolowane przypadki** (`dowody/lab6-przypadki.txt`, zrzut `dowody/lab6-przypadki-transient.png`):

| Przypadek | Dane | Wynik GET |
| --- | --- | --- |
| zatwierdzenie | SKU-A, 5 (granica) | `COMPLETED`, `APPROVED / IN_STOCK` |
| odrzucenie | SKU-X, 1 | `COMPLETED`, `REJECTED / UNKNOWN_SKU` |
| awaria przejściowa | `transient_once`, SKU-B, 2 | `COMPLETED`, `APPROVED / IN_STOCK` po 2. próbie |

Logi dla ID `07f9cb9e-6d02-493c-897f-7d36e693fed3`: 15:51:15 `PROCESSING_STARTED` (receiveCount 1) →
`TRANSIENT_FAILURE_INJECTED` → `PROCESSING_FAILED`; 15:52:18 `PROCESSING_STARTED` (receiveCount 2) → `DECISION_SAVED`.

**Analiza próbki** (`dowody/lab6-analiza.md`, `lab6-mapowanie.csv`, `lab6-wyniki.csv`, zrzut `dowody/lab6-analiza.png`).
Próbka pobrana z prywatnego S3 rolą `lab3-reader-sd` (`dowody/lab6-pobranie-s3.txt`), 12 wierszy wysłanych ze świeżymi UUID,
mapowanie `caseId / group / requestId` zachowane, jeden odczyt końcowy na UUID.

| Grupa | Zakończone | Odrzucone biznesowo | Odsetek | Przyczyny |
| --- | --- | --- | --- | --- |
| standard | 4 | 1 | 25% | OUT_OF_STOCK ×1 (O04: SKU-B 3 > 2) |
| limit | 4 | 3 | **75%** | OUT_OF_STOCK ×2 (O06, O07), UNKNOWN_SKU ×1 (O08) |
| retry | 4 | 0 | 0% | – |

Pełna zgodność z tabelą referencyjną. **Ręcznie:** O07 = SKU-B, 4 > dostępność 2 → `REJECTED / OUT_OF_STOCK`, zgodnie z API.

**Wniosek:** odstaje grupa **limit**. Jej wiersze leżą na granicy lub ponad dostępnością (O05 dokładnie na limicie → APPROVED,
O06 i O07 ponad → OUT_OF_STOCK, O08 nieznany produkt). O decyzji decydują `sku` i `quantity`. `scenario=transient_once`
w grupie retry zmienia tylko liczbę prób (każde zlecenie skończyło się po 2. próbie, ~65 s), a nie decyzję.

## Na kolejny etap

Moduł `app/decision.py` (do kontenera), testy, adres API (`build/api-url.txt`, po restarcie LocalStacka `bash infra/deploy.sh`),
zakończone zlecenie `07f9cb9e-6d02-493c-897f-7d36e693fed3` (lokalny stan znika przy restarcie LocalStacka), zapis analizy w `dowody/lab6-*`.

# Lab 7 – Docker i wdrożenie z GitHub Actions

## Kontener

`app/http_app.py` udostępnia moduł `app/decision.py`, bez SQS i DynamoDB: `POST /decide {"sku","quantity"}` →
`{decision, reason, version, commit}` oraz `GET /health`. Proces działa jako użytkownik 10001, architektura `linux/amd64`
(zgodna z lokalnym klastrem).

```bash
docker build --platform linux/amd64 --build-arg GIT_SHA=$(git rev-parse HEAD) -t chmura-sd-rules .
docker run --rm -p 8080:8080 chmura-sd-rules
python scripts/compare_container.py http://localhost:8080   # kontener a moduł, cała próbka
```

## Pipeline (`.github/workflows/ci-cd.yml`)

- `test` – przy PR i na `main`: testy jednostkowe, budowa obrazu, porównanie kontenera z modułem.
- `deploy` – tylko `main` i tylko po udanym `test`: rola AWS przez OIDC, obraz do prywatnego ECR (tag = SHA commita),
  aktualizacja kodu `chmura-sd-api`, odczyt znanego zlecenia przed i po. Błąd, gdy API nie zwraca oczekiwanej wersji
  albo zmienił się wynik zlecenia.
- `deploy-local` – wariant bez konta AWS (GHCR + LocalStack w przebiegu), działa tylko, gdy `AWS_DEPLOY` ≠ `true`.

Wersja jest w kodzie (`app/version.py`), bo wdrożenie podmienia tylko kod funkcji.

## Role

| Rola | Kto jej używa | Uprawnienia |
| --- | --- | --- |
| `chmura-sd-github-deploy` | GitHub Actions, tylko gałąź `main` tego repozytorium (`infra/github-trust.json`) | aktualizacja kodu `chmura-sd-api`, publikacja w ECR `chmura-sd-rules` |
| `chmura-sd-api-role` | Lambda API | zapis i odczyt tabeli, `SendMessage` do kolejki, własne logi |
| `chmura-sd-worker-role` | Lambda przetwarzająca | odbiór z kolejki, odczyt i aktualizacja tabeli, własne logi |

W repozytorium nie ma stałych kluczy AWS. Numer konta i adres API są sekretami GitHuba tylko po to, żeby nie pojawiały się
w publicznych logach.

## Konfiguracja konta

```bash
ENDPOINT= ACCOUNT=<numer konta> bash infra/deploy.sh   # DynamoDB, SQS, role, 2 funkcje, HTTP API
bash infra/setup-cicd.sh                               # ECR, dostawca OIDC, rola wdrożeniowa; wypisuje polecenia gh
```

## Wynik (dowód: `dowody/aws/lab7-dowod.txt`, zrzut `dowody/aws/lab7-dowod.png`)

| Przebieg | Wynik |
| --- | --- |
| [celowo zepsuta granica limitu](https://github.com/Sebka-D/chmura-lab3/actions/runs/49240623402) | 3 testy nieudane, wdrożenie pominięte |
| [main, wersja 1.1](https://github.com/Sebka-D/chmura-lab3/actions/runs/49363713390) | udany, obraz 1.1 w ECR |
| [main, wersja 1.2](https://github.com/Sebka-D/chmura-lab3/actions/runs/49364140035) | udany, `apiVersion` 1.1 → 1.2, wynik zlecenia bez zmian |

| Wersja | Tag w ECR | Digest |
| --- | --- | --- |
| 1.1 | `da71ac0ad6c1b86168bd7b41e721d78e7e657b80` | `sha256:25752e65cdfaf095cc1b6ecdd605819b25204f1e07323add02983c9376476a78` |
| 1.2 | `a684ab3dfb6f2797e51a9219b3a3c5c80d529032` | `sha256:7c1f2cc13303602f4144f9566e74e083e26314bf724a1175e6f72af03771e40e` |

Wcześniejszy wariant bez konta AWS (wersje 1.0 i 1.1, GHCR, LocalStack) opisuje `dowody/lab7-dowod.txt`.

## Lab 3–6 powtórzone na AWS

Pierwsze wyniki Lab 3–6 powstały lokalnie (MinIO, LocalStack). 14.12.2026 te same próby wykonałem na koncie AWS w `eu-central-1`:

| Etap | Wynik na AWS | Dowód |
| --- | --- | --- |
| Lab 3 | Block Public Access włączone; rola `lab3-reader-sd` czyta `student-sd/`, a `kontrola/` → `AccessDenied` | `dowody/aws/lab3-dowod.txt` |
| Lab 4–5 | HTTP API; kontrakt: 0 niezgodności; powtórny komunikat → `SKIP_ALREADY_COMPLETED` | `dowody/aws/kontrakt.txt`, `lab5-6-proby.txt` |
| Lab 6 | `transient_once`: błąd, po 60 s decyzja; analiza 25 / 75 / 0% | `dowody/aws/lab5-6-proby.txt`, `lab6-analiza.md` |

```bash
bash scripts/lab3-aws.sh && bash scripts/aws-proby.sh
```

Trasy API są publiczne (autoryzacja `NONE`), z limitem 5 żądań/s (chwilowo 20). Ponad limit API Gateway zwraca 429.
Alarm kosztów `chmura-sd-alarm`: 1 i 5 USD. Po odbiorze projektu: `bash infra/sprzatanie-aws.sh` (usuwa wszystkie zasoby).

## Na kolejny etap

Obrazy z ECR w wersjach 1.1 i 1.2 (powyższe tagi): wdrożenie 1.1 → 1.2 → powrót do 1.1 w lokalnym Kubernetesie.

# Lab 8 – Kubernetes, rollback i odbiór

## Część A – lokalny klaster

Klaster `kind` (Kubernetes 1.36 w Dockerze), kontekst `kind-chmura-sd`; skrypt przerywa pracę, gdy aktywny jest inny kontekst.
Manifesty: `k8s/kind-cluster.yaml`, `k8s/rules.yaml` (Namespace, Deployment z 2 podami, Service NodePort → `http://127.0.0.1:8090`).

```bash
kind create cluster --config k8s/kind-cluster.yaml --wait 180s
bash scripts/lab8-k8s.sh
```

| Krok | Rewizja | Obraz (commit) | Odpowiedź dla `SKU-B, 3` |
| --- | --- | --- | --- |
| `kubectl apply` | 1 | `da71ac0` | 1.1, `REJECTED / OUT_OF_STOCK` |
| `kubectl set image` | 2 | `a684ab3` | 1.2, `REJECTED / OUT_OF_STOCK` |
| `kubectl rollout undo --to-revision=1` | 3 (dawna 1) | `da71ac0` | 1.1, `REJECTED / OUT_OF_STOCK` |

- **Dostęp do obrazów:** pobrane z prywatnego ECR i załadowane do klastra (`kind load`), więc klaster nie potrzebuje hasła do
  rejestru. `imagePullPolicy: Never` gwarantuje, że działa dokładnie ten obraz. Tag to nadal SHA commita.
- **Aktualizacja bez przerwy:** `maxUnavailable: 0` i `readinessProbe`, stary pod znika dopiero, gdy nowy jest gotowy.
- Każde żądanie wysyłam 4 razy po zniknięciu starych podów i sprawdzam wersję w odpowiedzi, bo `Ready` nie mówi, która wersja działa.
- Po `rollout undo` klaster różni się od manifestu tylko wtedy, gdy w pliku jest nowsza wersja. Tu `k8s/rules.yaml` wskazuje 1.1.

Dowód: `dowody/lab8-k8s.txt`, zrzut `dowody/lab8-k8s.png`.

## Część B – pokaz na AWS

`bash scripts/lab8-aws.sh` tworzy zlecenie z nowym UUID i pokazuje to samo ID w odpowiedziach API, logach obu funkcji i tabeli.
Dowód: `dowody/aws/lab8-pokaz.txt`, zrzut `dowody/aws/lab8-pokaz.png`. Wersja `1.2`, wdrożona przebiegiem
[49364140035](https://github.com/Sebka-D/chmura-lab3/actions/runs/49364140035).

| Pytanie | Odpowiedź |
| --- | --- |
| Kto wysłał wiadomość? | `chmura-sd-api` w roli `chmura-sd-api-role` (`sqs:SendMessage`) |
| Kto obsłużył kolejkę? | `chmura-sd-worker` w roli `chmura-sd-worker-role` (`ReceiveMessage`, `DeleteMessage`) |
| Gdzie jest stan końcowy? | DynamoDB `chmura-sd-requests`, zapis warunkowy `PENDING → COMPLETED` |
| Co po przerwaniu między zapisem a potwierdzeniem SQS? | Rekord zostaje `PENDING`, klient nie dostaje 202 (503 albo brak odpowiedzi) i ponawia z tym samym ID. API wysyła komunikat jeszcze raz. Jeśli pierwszy jednak dotarł, worker pominie powtórkę, bo rekord jest już `COMPLETED`. |

**Słaby punkt:** gdy klient nie ponowi żądania, zlecenie może zostać w `PENDING` bez komunikatu. Rozwiązaniem byłby wzorzec outbox
(np. DynamoDB Streams) albo okresowe wysyłanie starych `PENDING`.

**Test, który daje podstawę do uznania zmiany:** `test_at_limit_is_approved`. Zamiana `>` na `>=` w regule odrzuciłaby zamówienie równe
dostępności. Ten błąd został zatrzymany w
[przebiegu 49240623402](https://github.com/Sebka-D/chmura-lab3/actions/runs/49240623402), wdrożenie się nie uruchomiło.

Funkcje mają 512 MB pamięci: przy 128 MB zimny start funkcji przetwarzającej trwał 6,5 s przy limicie 10 s, teraz 1,4 s.

Obie części na odbiorze uruchamia `POKAZ.cmd` (Docker Desktop włączony, zalogowane AWS CLI); wyniki trafiają do `build/lab8/`, a nie do dowodów.

## Rozszerzenie – odzyskanie zlecenia z DLQ

`bash scripts/lab8-dlq.sh` (dowód `dowody/aws/lab8-dlq.txt`): funkcja przetwarzająca dostaje nazwę nieistniejącej tabeli → 3 nieudane
próby co 60 s → komunikat w `chmura-sd-orders-dlq`, zlecenie nadal `PENDING` → przywrócenie konfiguracji → przeniesienie komunikatu
z DLQ do kolejki → to samo ID `COMPLETED`.

## Po odbiorze

```bash
kind delete cluster --name chmura-sd
POTWIERDZAM=tak bash infra/sprzatanie-aws.sh
```
