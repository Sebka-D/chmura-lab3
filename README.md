# UWB Chmura – projekt: asynchroniczne przetwarzanie zleceń (wariant: zamówienia)

Karty: valdemarcz/UWB. Każde laboratorium rozbudowuje to repozytorium.

| Lab | Zakres | Sekcja |
| --- | --- | --- |
| 3 | IAM i prywatne dane w S3 | [Lab 3](#lab-3--iam-i-prywatne-dane-w-s3) |
| 4 | HTTP API i stan w DynamoDB | [Lab 4](#lab-4--http-api-i-stan-w-dynamodb) |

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
| `apiVersion` | tekst, wartość `"1.0"` (zmienna środowiskowa `API_VERSION`) |
| Walidacja POST | poprawny JSON-obiekt; dokładnie pola `requestId`, `scenario`, `payload`; `requestId` = UUID tekstowy; `scenario` ∈ {`normal`, `transient_once`}; `payload` = dokładnie `sku` (niepusty tekst) i `quantity` (int > 0, bez `true`/`1.5`) |
| Kody błędów | `INVALID_JSON`, `VALIDATION_ERROR` (400), `NOT_FOUND` (404), `CONFLICT` (409) |
| Kody `reason` (od lab 6) | `IN_STOCK`, `OUT_OF_STOCK`, `QUANTITY_LIMIT_EXCEEDED`, `UNKNOWN_SKU` |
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
