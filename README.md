# Readme

## Setup

- cp .env.example .env
- source dockerized.sh
- lefthook install -f

Local development requires rootless Docker. Compose uses container UID/GID
`0:0`, which maps to the unprivileged host user running the daemon and allows
writes to the checkout without changing host permissions. See Docker's
[UID/GID mapping documentation](https://docs.docker.com/engine/security/rootless/uid-gid-mapping/).

`dockerized.sh` checks the connected daemon before each Compose command and
refuses rootful Docker or a failed inspection. Use `just up`, `just jekyll`,
the sourced aliases, or `./dockerized.sh compose ...` for local work. Direct
`docker compose` commands bypass the check and must connect to the rootless
daemon. CI invokes Compose directly with `docker-compose.ci.yml`, keeping its
separate image and user configuration.

Run hooks via the dockerized aliases:

```bash
source dockerized.sh; lefthook run pre-commit
```

## Usage

### OCR models

The CLI, benchmark and `POST /events_ocr` use OpenAI Responses with
`gpt-6.1-terra` and `medium` reasoning effort. Set `OPENAI_API_KEY` in `.env`.
For a local Gemini trial, set `GEMINI_API_KEY` and pass `--model gemini-flash-latest`.
Provider failures never switch models silently.
OCR returns candidates. Admission checks their evidence and validates
ready events against `lib/event_schema.json`. Optional fields are nullable in the
model schema and removed when empty before local event validation.

RubyLLM's registry resolves the model; OCR pins its first-party provider and
accepts only OpenAI and Gemini. Missing credentials do not redirect requests to
an aggregator. The parser reads the final structured answer, requires a normal
completion and rejects malformed collections or incomplete responses through
the workflow's error handling before any events are saved.

OCR reads the uploaded image. Publication uses a separate WebP with a 900 px
limit.

Run extraction without saving events:

```bash
./dockerized.sh ruby bin/ocr path/to/poster.jpg
./dockerized.sh ruby bin/ocr --json path/to/programme.pdf
./dockerized.sh ruby bin/ocr_benchmark \
  --repeat 3 --output tmp/ocr-results.json path/to/poster.jpg path/to/programme.jpg
./dockerized.sh ruby bin/ocr_benchmark --cases test/fixtures/ocr/cases_v2.json \
  --repeat 1 --artifacts-dir tmp/ocr-source-artifacts --output tmp/ocr-source-results.json
```

`bin/ocr` and `bin/ocr_benchmark` read images and PDFs. Each input
is sent in one model request. PDFs are attached as complete documents.
JPEG, PNG and WebP inputs at or below 4096 px on the longer side are sent byte
for byte. OpenAI also receives small static GIFs
unchanged. GIFs sent to Gemini, animated GIFs, BMPs and TIFFs use the first frame
as PNG. Larger images are scaled down proportionally, preserving
JPEG encoding for JPEG inputs and using PNG for other formats.

Both tools accept `--model` and `--effort` for individual runs. Use a new or
empty artifact directory for each run. Artifacts contain the original input,
the prepared image when resized or converted, the request, and its response or
failure. `bin/ocr --json` returns validated `events` and `review_items`.
Benchmark output contains these results inside `runs`.

The benchmark makes paid provider calls unless `--dry-run` or `--score-only` is used; it never
uploads images to GitHub or writes event records. `cases.json` preserves the
historical reference; `cases_v2.json` corrects source-role expectations without
rewriting historical measurements. The separate archived-image holdout has its
own fixed reference and is not a full-resolution upload benchmark.
`bin/llm_ocr_benchmark` is the older OpenCode Go experiment; its OpenAI-compatible
endpoint and prices are unrelated to this official API comparison.
See the [OCR notes](docs/ocr.md) for measured limits,
regression fixtures and benchmark instructions.

An event may omit `organizer` or supply an empty string. A supplied name must
contain at least two non-whitespace characters and be at most 100 characters.
The submission form does not require it; event pages retain available contacts
and omit the organizer from JSON-LD when absent.


### API Authentication (OCR)

Endpoint `/events_ocr` pode ser chamado com Bearer token em vez de Google OAuth.

**Configurar no .env:**

```bash
API_KEYS=token1:email1@example.com,token2:email2@partner.pl
```

**Gerar um token (CLI):**

```bash
just gen_api_key
```

**Exemplo de chamada:**

```bash
curl -X POST http://localhost:4567/events_ocr \
  -H "Authorization: Bearer SEU_TOKEN" \
  -F "event_image=@plakat.jpg"
```


An event can be saved with its venue blank. If a later submission supplies a
venue for the same event, verify the duplicate candidate and update the existing
record in `events.csv` with the organizer's confirmed details. Keep its `event_id`.

### OCR failure responses

See the [OCR API response reference](docs/ocr-api-responses.md) for status codes,
messages, review data, and retry rules.

### Duplicate feedback

Web ingestion endpoints share one authentication guard. Development uses the
same local submitter identity for OCR and selected-event review without requiring
Google sign-in. Outside development, forms/image uploads still require Google
and the whitelist. OCR retains its Google/API Bearer authentication strategies.
Use a test repository for development submissions because they write to `GH_REPO`.

Form and OCR submissions read `events.csv` from the default branch of the site
repository configured by `GH_REPO`. `GH_TOKEN` needs permission to update its
contents. Each added event receives a permanent `event_id`. To correct an event,
find it in a current checkout with `bundle exec ruby bin/investigate_events --id
'<id>'`, edit the matching CSV record, and review the diff before publishing.
Use the CSV record ID from `range`, `existing_row` or the conflict candidate.

The duplicate check reads a fresh CSV snapshot at the start of ingestion. A missing
file, invalid header, invalid ID or malformed stored date prevents an unchecked write.

Already covered event content returns HTTP 200, `outcome: "skipped"`, and the
existing row reference. Comparison normalizes valid dates, case outside URLs,
whitespace and ordinal spelling in names (`22º` / `22.º`); submission timestamps,
submitter and image UUIDs are ignored. URL path case is preserved, including URLs
embedded in descriptions. Optional blank end dates mean the start date.
Incoming contacts and links may be omitted when all other event content matches;
any supplied contact or link must match the stored value. Missing times do not
match known times. New or changed information remains a conflict, including
description changes, even when the occurrence appears to be the same. There is
no automatic correction or merge of an existing row.

Potential matches return HTTP 409 and `status: "needs_review"`. Both endpoints
return `counts: {added, skipped, conflicted}` and per-event `results`. Conflicts
include the submitted `event`, candidate `event` data, `reference`, `differences`
and a `fingerprint`. After checking for already covered content across the
snapshot, the duplicate check compares events that start on the same date or
overlap at the same venue, including known venue aliases. Related titles,
mentions in descriptions, reused descriptions, shared organizers, start times,
contacts or links send the pair to review. Links in descriptions are compared
alongside link fields, with URL path case preserved.

On the same start date, shared title words of four or more characters count. For
overlapping events at the same venue with different start dates, shorter words
also count. A generic **Exposição** title requires review in that case, and
two longer exhibition titles are compared by the words after **Exposição**.

Without a matching signal, automatic admission is possible in three cases.

- Two single-day events on the same date have different known start times and
  categories. Their organizers must be distinct when both are given. One may
  be omitted if the other identifies an organizer. With both organizers empty
  and the same venue, an OCR submission can save the pair when each record
  matches a different entry whose title and start time share an explicit line
  on the submitted poster. The description must match the entry's printed
  title and supporting text. A matching OCR summary may omit words or add
  connective wording while preserving their order. Competing readings of the
  same printed slot, a complete line repeated in both quotes, or a reference to
  the other slot's title or start time in the description or quoted text require
  review. If the earlier end time is known,
  the later event must start at or after it.
- Two events start on the same date in different categories at separate sites
  from the short list (town hall auditorium, municipal library, Navigator hotel
  and golf course).
- Two events with different start dates share a venue and have different known
  organizers. The later event starts before the earlier event’s last day and
  ends after it. Sessions wholly within a programme require review.

The form preserves its data, shows the submitted and stored values for every
differing field, and offers **Não guardar esta submissão** (no changes saved) or
**É outro evento**. New or corrected facts about the same occurrence remain for
review; treating them as a distinct occurrence would append another row.
The latter action resubmits that event to `/add_event` with
`distinct_from`, a JSON array of the candidate fingerprints being explicitly
acknowledged. Fingerprints bind the input, existing event content and row reference;
changed data is checked again. Already covered content is always skipped, even with
an acknowledgement. OCR review submits only the selected occurrence, without
rerunning extraction or resubmitting successful earlier occurrences.
On a partial failure, earlier conflicts remain reviewable; failed or unattempted
occurrences remain visible with their event data throughout review, including
after the last conflict is resolved. A failed selected-occurrence write also
stays visible for reconciliation. These occurrences are not automatically retried.
The failure summary and source inputs remain available for checking the uncertain
outcome.

When the flyer is used for events, ingestion responses include `image_ref`, the
UUID of the processed WebP. Selected-occurrence requests reuse this value instead
of uploading or processing the original file again. `/add_event` accepts either
`image_ref` or `event_image`, never both. References are transport metadata, not
event fields or duplicate acknowledgements. The server validates the UUID and
derives the fixed temporary path; clients cannot supply a filesystem path.

Image availability is checked only after an append is allowed. Production reuses
the existing GitHub image when its content matches, or publishes the processed
file if absent. It never overwrites different content. Published references can
still be reused after the temporary file disappears; an unpublished reference
requires that file on the current worker. Missing images or an unconfirmed
publication prevent the CSV append. A lost create response is reconciled with
one remote read rather than another blind upload.

`/events_ocr` removes its processed temporary image when the request finishes,
including OCR errors, empty results, successful batches and duplicate-only batches.
When the flyer is selected for events, conflicts and failed or uncertain saves keep
the file for review and reconciliation, including unattempted occurrences. Without
a selected flyer, even these responses discard the analysis-only image. Cleanup
errors are logged without changing the ingestion result. Retained files have no
automatic expiry; request cleanup does not cover a killed process or older files.

The [GitHub Contents API](https://docs.github.com/en/rest/repos/contents) is read
on the configured branch; its blob SHA is compared with the processed bytes
before an existing image is reused.

OCR processes events in order, updating one request-local index after every
confirmed append. A save failure stops the remaining appends; results identify
confirmed additions, the failed occurrence (its write outcome may be unknown),
and unattempted occurrences. The next request rebuilds the live index, so an
equivalent retry skips earlier successes, including lost append responses.

`AddEventService#add_event` now returns a hash with `status: "added"` and `range`,
`status: "skipped"` and `existing_row`, or `status: "conflict"` and candidates.
CLI `bin/add_event` prints this feedback; conflicts exit with status 2. A skipped
or conflicting event does not publish another image through these ingestion paths.

Each CSV update includes the blob SHA of the snapshot checked for duplicates.
GitHub rejects an update based on an older file version. After a conflict or an
uncertain write, inspect the latest CSV before submitting again. Similar wording
or date changes can still need review. The same image can belong to several events.

Run the Ruby suite with `./dockerized.sh rake test` and the JavaScript unit tests
with `node --test test/*_test.js`. Run `just e2e_install` to install Playwright
and Chromium, then `just e2e` to build the Jekyll site and test the review form
with simulated Google sign-in and submission. Frontend Checks runs both
JavaScript suites in CI.
