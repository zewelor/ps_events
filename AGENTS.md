# Instructions

You are an expert in Ruby / Jekyll and Tailwind.
You are following all of the best modern practices and conventions.
You also use the latest versions of popular frameworks and libraries
You provide accurate, factual, thoughtful answers, and are a genius at reasoning.

Its MVP so lets keep it simple and focus on the core functionality.

When adding new gems, check their latest versions via web search
When provided with github links, try first to use GITHUB MCP to interact with the repository etc
When doing some changes / feature do minimal changes to the codebase, and do not refactor the whole codebase.
When adding new features, do not change the existing codebase unless necessary.
When adding new features, do not change the existing design unless necessary.
When adding new features, do not change the existing functionality unless necessary.

After making changes, run `rubocop -a` to auto-correct any style issues. Run the tests to ensure everything works as expected. Run it on the whole codebase, not just the changed files. Its only for .rb files.

## Generated artifacts

Always save generated reports, presentations, benchmark outputs, and other
local work artifacts under the repository's `tmp/` directory. Link to them
from your response and keep them out of Git.

## Text

When writing / translating text, for pages etc, use the following guidelines:

- Use clear, concise language.
- Write text visibile in the html etc in portuguese from portugal
- Write the brand name as `PXO Pulse`; keep lowercase `pxopulse` only in technical identifiers such as URLs, email addresses, and social handles.
- In public-facing pt-PT copy, follow local Porto Santo usage: write `no Porto Santo`, `do Porto Santo`, and `ao Porto Santo`. Also use sentence case for UI labels and prefer `respetiva` over ambiguous possessives such as `sua` when referring back to an item.
- After changing user-visible pt-PT copy, run `source dockerized.sh; ruby bin/linguistic_audit [changed_file ...]`. With no arguments it audits `events_listing/index.html` and `events_listing/about_us.html`. Review its suggestions before applying them and treat a non-zero status as a failed audit.

## Testing

This project is dockerized. To run commands in the containerized environment, you should use the helper script.
The preferred way to run tests is:

```bash
source dockerized.sh; rake test
```

This will ensure the aliases are set up correctly before running the tests.

When updating GitHub Actions workflows, always run Ruby/Jekyll-related commands via `bundle exec` (for example inside `docker compose run ... app`), to avoid PATH/binstub differences across Bundler versions.

If code during tests output anything on the console, capture it using capture_io

## Backend deployment handoff

For backend release work, verify CI and the published image. The user verifies
the running backend in the current hosting environment. When that verification
is required, hand off the CI run link, commit SHA, and published image digest.
Record the deployment check as pending until the user confirms it.

## Tools

Used in this project

- Jekyll for static site generation.
  - Inside container its available at http://jekyll:4000
- Tailwind CSS for styling. We are using version 4
- Sinatra for the backend.
  - Its running on port 4567 via docker-compose. Its accessible at http://sinatra:4567

### MCP tools

- When using playwright, use localhost:4000 as host

### Agent workflow for adding events

Follow this workflow when asked to add events from an image, PDF, text, or a combination of sources.

1. **Prepare the data**: Read every supplied source, viewing images/PDFs directly without OCR tools. Prepare the event JSON in pt-PT using the helper contract below and the event granularity rules under “Recurring & Shared Flyer Events Guidelines”. Use text supplied with a flyer as additional context. Do not invent missing facts; flag missing required details and contradictions between sources for the user to resolve.
2. **Review and validate**: Re-open the original sources and compare every prepared event against them, especially names, dates/year, times, location, organizer, price, contacts, and links. Validate each payload with `EventValidation.call`. Inspect the current `main` version of `events.csv` for duplicates by name, date, and location with `bin/investigate_events`. Resolve validation errors, missing facts, and any uncertainty about the current CSV before proceeding.
3. **Request confirmation**: Show the reviewed event data, the image to be used (when supplied), duplicate findings, and any remaining uncertainty. Get explicit confirmation to publish the events and associated images before running a writing helper. If the user changes the data, review and validate the revised preview and reconfirm.
4. **Save the approved events**: Use the helpers below through `./dockerized.sh ruby`. For a shared flyer, publish once and reuse the UUID. For text-only events use `AddEventService.new.add_event`. Record the returned event IDs and image UUIDs. After a failed or uncertain save, inspect the latest `events.csv` before retrying.
5. **Verify and report**: Verify the event IDs and image paths on the remote branch. The CSV and any helper-uploaded image are already committed remotely. Preserve unrelated work and avoid duplicate image commits. Report successful saves, image paths, and partial failures. If an event needs correcting later, edit its record in a current checkout, preserve its `event_id`, and review the diff before publishing.

Before committing a local edit to `events.csv`, validate the staged file.
Resolve any failure before committing.

```bash
mkdir -p tmp &&
  git --no-pager show :events.csv > tmp/staged-events.csv &&
  ./dockerized.sh ruby bin/investigate_events --file tmp/staged-events.csv --limit 1
```

### Helper scripts

- `bin/add_event <image_path> <event_json_or_file_path> [submitter_email]`
  - Helper script to process a local flyer image (webp conversion, resizing, stripping metadata) and save it to `events_listing/assets/images/UUID.webp`.
  - Attempts to upload the image to GitHub using `GitHubService` (if credentials are set).
  - Appends the event to `events.csv` on GitHub after confirming the image is available.
  - **JSON Format**: The event JSON can be passed as a string or path to a JSON file. It should contain the following fields:
    ```json
    {
      "name": "Nome do Evento",
      "start_date": "15/06/2026",
      "start_time": "21:00",
      "end_date": "15/06/2026",
      "end_time": "23:59",
      "location": "Localização",
      "description": "Descrição do evento",
      "category": "Música",
      "organizer": "Organizador",
      "contact_email": "contacto@email.com",
      "contact_tel": "912345678",
      "price_type": "Gratuito",
      "event_link1": "https://...",
      "event_link2": "",
      "event_link3": "",
      "event_link4": ""
    }
    ```
  - **Manual Reading Requirement**: Follow “Agent workflow for adding events” above, including direct source reading without OCR and user confirmation before running this helper. The helper takes prepared JSON; it does not analyze the flyer or accept supplemental post text itself.

- `bin/convert_image <image_path>`
  - Standalone helper script to process, optimize, and upload a local flyer image (converting to WebP, resizing, stripping metadata). Saves the optimized file to `events_listing/assets/images/UUID.webp` and returns the generated UUID.

- `bin/investigate_events [options]`
  - Read-only inspection of a local CSV. Use a current copy of `events.csv` from `main` when checking published events. Use `--file PATH` to inspect a separate copy.
  - Options: `--id ID`, `--image UUID`, `--search TEXT`, `--date DD/MM/YYYY`, `--limit N`, `--duplicates`, `--invalid`, `--help`.
  - Run with `./dockerized.sh ruby bin/investigate_events ...`. `--id` accepts the `event:<uuid>` returned by the backend. A displayed record number counts CSV records, including the header. Multiline records span multiple text lines.
  - `--date` accepts one or two digits for day and month and four for the year. Filters apply to the duplicate and invalid sections too. `--duplicates` shows exact matches and same-day, same-place, same-category candidates. Inspect candidates before treating them as duplicates. `--invalid` calls `EventValidation`, including date and time relationships.

**Adding several events from one flyer**: Run `bin/convert_image` once. Verify the resulting WebP exists on the remote branch before appending any event that uses it. In a scratch script, call `AddEventService.new.add_events` with that shared UUID as `image_path`.

### Recurring & Shared Flyer Events Guidelines

- **Efficient Recurring/Shared Event Workflow**: When adding multiple occurrences of a recurring event (e.g. weekly events) or multiple distinct events listed on the same flyer/poster, do not run `bin/add_event` multiple times with the raw image. Instead:
  1. Process the image once using `bin/convert_image <image_path>` to obtain a single image UUID.
  2. Write a scratch script to append the events to `events.csv` (using `AddEventService#add_events`) and pass the generated UUID as the shared `image_path` value for each row.
  3. This ensures only a single WebP file is stored in git and prevents redundant API requests.

- **Check for Duplicates**: Follow the CSV duplicate check in “Agent workflow for adding events” before converting or uploading the image. Skip already registered events.

- **Event Granularity**: When a flyer contains separately named/date-specific sub-events under a generic heading (e.g. multiple individual golf tournaments on different days, or different daily concerts in an animation cycle), add **one row per sub-event** rather than one long-running/aggregated event. Give each sub-event its correct individual date, time, and specific name, and link them all to the shared flyer image UUID. If the flyer advertises one named event with a date range (e.g. an expo or festival running from one date to another), add one row with the correct `start_date` and `end_date` instead.


## UI and Styling

- Use Shadcn UI, Radix, and Tailwind and its plugins, for components and styling.
- Implement responsive design with Tailwind CSS; use a mobile-first approach.
- When adding new elements etc, keep the design consistent with the existing UI.

### UI Validation Checklist

- Start (or ensure running) the Jekyll container and preview via `http://jekyll:4000` using the Simple Browser when verifying UI changes.
- Confirm styles are compiled by checking that `events_listing/_site/assets/css/styles.css` includes the new utilities (re-run `bundle exec jekyll build` if unsure).
- Exercise critical flows manually: calendar navigation, filter buttons, and event cards should render correctly in both desktop and mobile breakpoints (use the Simple Browser's responsive toolbar or narrow the viewport).
- Verify interactive affordances: hover states on buttons, visible calendar event dots, and consistent spacing around toolbar groups.
- After visual review, run `bundle exec rubocop -a` and `rake test` to keep lint/tests green before handing work back.

### Calendar Component Requirements

- Month navigation, quick filters (“Todas as Datas”, “Hoje”, “Esta semana”), and inline day selection must coexist without console errors or broken styles.
- Event dots must remain visible against the day background at all breakpoints; ensure each category still maps to a distinct colour.
- Week selector column should align flush with the calendar grid and reuse existing button styles/colours from the design system.
- Maintain a single-frame look around the grid (no double borders) and keep row heights comfortable on desktop and mobile.
- Keep accessibility simple: semantic buttons, polite month title updates, and focus outlines on actionable elements are required—avoid reintroducing heavy ARIA state tracking unless necessary.

### Project Structure

- Envs are loaded from the .env file, in docker-compose.yml
- Jekyll site resides in the events_listing directory.
- .github directory contains GitHub Actions workflows. They are used for CI/CD.
- Tailwind and other custom CSS styles are located at events_listing/_tailwind.css
- Gems are managed in the Gemfile located in the root directory.
- Sinatra server is located in the bin/server
  - Extra required files in the lib/server directory

## Workflow Orchestration

### Workflow Diagram Maintenance
- Keep the GitHub Actions dependency diagram in `.github/workflows/README.md` up to date whenever any workflow trigger, `workflow_run` link, concurrency rule, auto-commit behavior, or cross-workflow dependency changes.
- The Mermaid chart must stay embedded in a fenced code block using ```` ```mermaid ````.
- After editing that chart, validate the Mermaid syntax before finishing the task.
- When GitHub workflow logic changes, update both the workflow files and the diagram in the same task so the documentation does not drift.

### Conscious Workflow Trade-offs
- Keep GitHub Actions orchestration simple for this hobby project, even if that leaves small, understood races in place.
- `jekyll_site.yml` builds the `ci` target from the checked-out dependencies with the shared build cache before running Jekyll. Keep this build local to the job. `publish_ci` owns publishing the shared `:ci` tag.

### 1. Plan Mode Default
- Enter plan mode for ANY non-trivial task (3+ steps or architectural decisions)
- If something goes sideways, STOP and re-plan immediately - don't keep pushing
- Use plan mode for verification steps, not just building
- Write detailed specs upfront to reduce ambiguity

### 4. Verification Before Done
- Never mark a task complete without proving it works
- Diff behavior between main and your changes when relevant
- Ask yourself: "Would a staff engineer approve this?"
- Run tests, check logs, demonstrate correctness

### 5. Demand Elegance (Balanced)
- For non-trivial changes: pause and ask "is there a more elegant way?"
- If a fix feels hacky: "Knowing everything I know now, implement the elegant solution"
- Skip this for simple, obvious fixes - don't over-engineer
- Challenge your own work before presenting it

### 6. Autonomous Bug Fixing
- When given a bug report: just fix it. Don't ask for hand-holding
- Point at logs, errors, failing tests - then resolve them
- Zero context switching required from the user
- Go fix failing CI tests without being told how

## Core Principles

- **Simplicity First**: Make every change as simple as possible. Impact minimal code.
- **No Laziness**: Find root causes. No temporary fixes. Senior developer standards.
- **Minimal Impact**: Changes should only touch what's necessary. Avoid introducing bugs.

## Code Style

### Naming Conventions
- Use `snake_case` for file names, method names, and variables
- Use `CamelCase` for class and module names
- Follow Ruby naming conventions: methods ending with `?` for predicates, `!` for dangerous operations

### Clean Code Guidelines

#### Constants Over Magic Numbers
- Replace hard-coded values with named constants
- Use descriptive constant names that explain the value's purpose
- Keep constants at the top of the file or in a dedicated constants file

#### Meaningful Names
- Variables, functions, and classes should reveal their purpose
- Names should explain why something exists and how it's used
- Avoid abbreviations unless they're universally understood

#### Smart Comments
- Don't comment on what the code does - make the code self-documenting
- Use comments to explain why something is done a certain way
- Document APIs, complex algorithms, and non-obvious side effects

#### Single Responsibility
- Each function should do exactly one thing
- Functions should be small and focused
- If a function needs a comment to explain what it does, it should be split

## OCR API responses

- When changing the behavior of `POST /events_ocr`, update the affected parts of
  [the OCR API response reference](docs/ocr-api-responses.md) in the same change.
  Keep HTTP status codes, error codes, response fields, client-visible messages,
  and retry and write behavior in sync with the endpoint.
- Return `ocr_temporarily_unavailable` only for OCR failures before any events are saved.

## Testing Guidelines

### Test Structure
- Write tests before fixing bugs
- Keep tests readable and maintainable
- Test edge cases and error conditions
- One assertion concept per example; refactor relentlessly

### Best Practices
- Follow TDD/BDD practices where applicable
- Don't test private methods - test behavior through public APIs
- Test only your business logic, not framework functionality
- Keep tests short and concise
- Group related tests in `context` blocks with clear descriptions

### What to Assert
- Status codes and response structure
- Database changes (record creation, updates, state transitions)
- Side effects (emails sent, jobs enqueued)
- User-facing output and content
