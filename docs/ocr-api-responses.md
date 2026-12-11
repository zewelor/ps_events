# Odpowiedzi API `POST /events_ocr`

Endpoint wykonuje jedną próbę OCR przesłanego obrazu z opcjonalnym tekstem.
Dla uwierzytelniania Bearer limit czasu żądania do modelu wynosi 300 sekund.
PDF-y obsługują narzędzia CLI i benchmark, a endpoint przyjmuje obrazy.

## Kody i komunikaty

| HTTP | Pole rozpoznawcze | `message` | Działanie klienta |
| --- | --- | --- | --- |
| 401 | `status: "error"` | `Authentication required` lub `Google authentication failed: …` | Poproś o poprawne uwierzytelnienie. |
| 403 | `status: "error"` | `Email not authorized` lub `Forbidden origin` | Sprawdź uprawnienia konta lub nagłówek `Origin`. |
| 422 | `status: "error"`, bez `error_code` | `Selecione uma imagem.`, `As informações adicionais não podem exceder 5000 caracteres`, komunikat przetwarzania obrazu lub `Erro ao analisar imagem: …`. Ogólny wyjątek zwraca swoją treść. | Pokaż komunikat. Przy błędzie wejścia popraw dane i wyślij ponownie. |
| 422 | `error_code: "ocr_review_required"` | `A análise contém informações que precisam de revisão. Nenhum evento foi submetido.` | Pokaż `review_items` do ręcznej korekty. `events` jest puste. Nie zapisano wydarzenia ani nie opublikowano obrazu. |
| 429 | `error_code: "rate_limit_exceeded"` | `Limite de pedidos/quota do modelo LLM excedido: …` | Ponawiaj z rosnącym odstępem i ograniczoną liczbą prób tylko przy `retry_safe: true`. Flaga oznacza, że błąd wystąpił w analizie, przed zapisem. Ten sam kod obejmuje zarówno chwilowy limit, jak i wyczerpanie limitu użycia. |
| 503 | `error_code: "ocr_temporarily_unavailable"` | `O serviço de análise está temporariamente indisponível. Tente novamente mais tarde.` | Ponawiaj z rosnącym odstępem i ograniczoną liczbą prób. Błąd wystąpił podczas analizy, przed zapisem. |
| 503 | `error_code: "ingestion_failed"` | `Não foi possível concluir a submissão. Adicionados: {added}. Já existentes: {skipped}. A aguardar revisão: {conflicted}. Os dados foram mantidos. Verifique os eventos antes de tentar novamente.` | Pokaż dotychczasowe wyniki. Przed ponowieniem sprawdź aktualny `events.csv`, ponieważ część operacji mogła się udać. |
| 409 | `status: "needs_review"`, bez `error_code` | `Encontrámos eventos semelhantes. Confirme se são os mesmos eventos.` | Pokaż możliwe duplikaty. Poprzednie lub kolejne pozycje w tej samej partii mogły zostać zapisane. |
| 200 | `status: "ok"`, `outcome: "added"` lub `"skipped"` | Podsumowanie liczników lub informacja, że wydarzenia są już zarejestrowane. | Pokaż wyniki zapisu wraz z pozycjami do korekty z `review_items` i polami do sprawdzenia z `results[].uncertain_fields`, gdy odpowiedź je zawiera. |

Limit czasu lub błąd połączenia podczas analizy zwraca `503
ocr_temporarily_unavailable` dla żądań Bearer. Przy uwierzytelnieniu Google
ten przypadek trafia do zwykłego HTTP 422. Ogólne HTTP 503, przerwane
połączenie lub brak odpowiedzi wymagają sprawdzenia aktualnego `events.csv` przed powtórzeniem
żądania. Utrzymujące się błędy modelu należy zgłosić po wyczerpaniu prób.

Komunikaty przetwarzania obrazu zaczynają się od `Image processing failed: …`.
Przykładowe szczegóły to `File size too large. Maximum size is 10MB.` oraz
`Invalid file type. Please upload an image file (JPEG, PNG, GIF, WebP, BMP, or TIFF).`

## Jak odczytać wynik zapisu i pozycje do korekty

Przy HTTP 200, 409 i `503 ingestion_failed` tablica `events` zawiera
wydarzenia przekazane do etapu zapisu. `results[].index` wskazuje pozycję
w `events`, licząc od zera. `counts` podaje liczbę `added`, `skipped`
i `conflicted`.

| `results[].status` | Znaczenie |
| --- | --- |
| `added` | Zapis potwierdzony. `range` zawiera identyfikator wpisu w formacie `event:<uuid>`. |
| `skipped` | Zgodny wpis już istnieje. `existing_row` wskazuje ten wpis. |
| `conflict` | Znaleziono podobne wpisy. `candidates` zawiera dane do porównania. |
| `failed` | Operacja zakończyła się błędem. CSV może już zawierać wpis, np. po utracie odpowiedzi na zapis. |
| `not_attempted` | Pozycja następuje po błędzie i nie została wysłana do zapisu. |

Kontrola najpierw szuka wśród wszystkich odczytanych wierszy wpisu, który
pokrywa zgłoszone dane. Następnie porównuje wydarzenia o wspólnej dacie
rozpoczęcia lub o nakładających się terminach w tym samym miejscu, również
pod znanym aliasem. Sygnały powiązania obejmują tytuły, wzmianki w opisach,
powtórzone opisy, organizatorów, godziny rozpoczęcia, kontakty i linki.
Linki z opisów i osobnych pól są porównywane razem, z zachowaniem wielkości
liter w ścieżce URL.

Przy wspólnej dacie rozpoczęcia sygnałem są wspólne słowa w tytule o długości
co najmniej czterech znaków. Przy różnych datach i nakładających się
terminach w tym samym miejscu liczą się też krótsze słowa. Ogólny tytuł
**Exposição** wymaga wtedy weryfikacji, a w przypadku dwóch dłuższych
tytułów wystaw porównywane są słowa po **Exposição**.

Przy braku sygnałów powiązania automatyczny zapis jest możliwy w trzech przypadkach.

- Dwa jednodniowe wydarzenia tego samego dnia mają różne znane godziny
  rozpoczęcia i kategorie. Jeśli podano obu organizatorów, muszą być różni.
  Można pominąć jednego organizatora, jeśli drugi jest znany. Przy obu pustych
  polach i wspólnym miejscu OCR pozwala zapisać parę, gdy każdy wpis można
  jednoznacznie przypisać do innej pozycji na przesłanym plakacie z nazwą
  i godziną rozpoczęcia w jednym wierszu. Opis musi odpowiadać wydrukowanej
  nazwie i tekstowi tej pozycji. Jeśli opis zgadza się z odczytem OCR, może
  pomijać słowa lub dodawać wyrazy łączące, zachowując kolejność treści.
  Kilka odczytów tej samej nazwy i godziny na plakacie, cały wiersz powtórzony
  w obu cytatach lub wzmianka o nazwie albo godzinie drugiej pozycji w opisie
  lub cytacie kierują parę do weryfikacji.
  Jeżeli znamy godzinę zakończenia wcześniejszego wydarzenia, późniejsze
  zaczyna się najwcześniej o tej godzinie.
- Dwa wydarzenia zaczynają się tego samego dnia, mają różne kategorie i
  odbywają się w dwóch odrębnych miejscach z listy (audytorium urzędu,
  biblioteka miejska, hotel Navigator i pole golfowe).
- Dwa wydarzenia w tym samym miejscu mają różne daty rozpoczęcia i różnych
  znanych organizatorów. Późniejsze zaczyna się przed ostatnim dniem
  wcześniejszego i kończy po nim. Pozycja, która w całości mieści się
  w terminie programu, wymaga weryfikacji.

`review_items` zawiera pozycje wymagające korekty OCR i pojawia się tylko
wtedy, gdy są takie pozycje. Każda ma `reason`, opcjonalną treść `message`
oraz `candidate` z odczytanymi danymi lub `null`, gdy brakuje kandydata.
Przy `invalid_event_fields` pole `validation_errors` grupuje błędy według
nazwy pola, a `candidate` zachowuje odczytane wartości. Jeśli istnieją
wyłącznie pozycje do korekty, endpoint zwraca `422 ocr_review_required`.

Element `results` może zawierać `uncertain_fields`, jeśli przynajmniej jedno
pole wymaga sprawdzenia. Klucze są nazwami pól wydarzenia, a wartości zawierają
`candidate` i `evidence` zwrócone przez model. Oba odczyty należy sprawdzić
na oryginale. Obecnie dotyczy to pola `location`: gdy nazwa miejsca i tekst
podany jako dowód wskazują dwa różne miejsca ze słownika, wydarzenie może
zostać zapisane bez miejsca. Sam brak miejsca nie wymaga sprawdzenia.

Przy `added` pole `range` wskazuje `event_id` wpisu w `events.csv`. Przy
`skipped` identyfikator w tym samym formacie zwraca `existing_row`. Konflikty
zwracają identyfikator w `candidates[].reference`. Nie przesyłaj ponownie wydarzenia jako
korekty. Przy `conflict`, `failed` lub `not_attempted` sprawdź wynik zapisu
przed podjęciem działania. Powody wymagające korekty przed zapisem pozostają
w `review_items`.

Ta kontrola porównuje tylko rozpoznane nazwy miejsc. Nie potrafi niezależnie
ustalić, czy podpis lub nazwa w stopce obrazu wskazuje miejsce wydarzenia;
model może błędnie oznaczyć taką nazwę jako tekst główny. Oryginał pozostaje
źródłem do weryfikacji.

## Komunikaty formularza podczas korekty

Formularz pokazuje własną instrukcję dla powodów z tabeli. Dla pozostałych
powodów pokazuje `review_items[].message`, jeżeli odpowiedź je zawiera.

| Powód | Instrukcja w formularzu |
| --- | --- |
| `conflicting_location_evidence` (wcześniejsze linki do korekty) | `Confirme o local do evento.` |
| `missing_start_date` | `Indique a data de início do evento.` |
| `conflicting_inset` | `Confirme a data e a hora do evento antes de submeter.` |

Przy błędach przypisanych do pól formularz wyświetla `Verifique o campo «{pole}».`
i w razie dostępności dodaje `Sugestão do OCR: {wartość}.`
[Kod formularza](../events_listing/assets/js/upload_form.js)

## Wdrożenie

Obsługę wyników z `review_items` lub `results[].uncertain_fields` należy
wdrożyć w formularzu i kliencie Câmara przed włączeniem tego zachowania
w endpoincie. [Kod endpointu](../bin/server.rb) ·
[Reguły korekty OCR](../lib/server/ocr/admission.rb) ·
[Obsługa duplikatów](../README.md#duplicate-feedback)
