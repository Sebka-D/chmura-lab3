# UWB Chmura – Lab 3: IAM i prywatne dane w S3

Projekt semestralny: asynchroniczne przetwarzanie zleceń (karta: valdemarcz/UWB `lab-03-iam-s3.md`).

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
