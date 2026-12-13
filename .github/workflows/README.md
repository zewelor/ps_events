# GitHub Actions Workflow Map

Update this diagram when a trigger, dependency, concurrency rule, or auto-commit path changes.

```mermaid
flowchart TD
    site_push["push to site inputs on main, including events.csv"] --> jekyll["build and deploy to Cloudflare<br/>group: pages, keeps active run"]
    schedule_site["schedule / manual on main"] --> jekyll

    frontend_change["push / PR touching frontend inputs<br/>or manual"] --> duplicate["Frontend Checks: look up prior runs<br/>only on the first push attempt on main"]
    duplicate -->|no matching Renovate push or lookup skipped / failed| frontend_checks["JS tests and Jekyll with Chromium"]

    backend_change["push / PR or manual"] --> docker_changes["Docker Checks: changes<br/>compare Git diff with BuildKit contexts<br/>excludes eligible Renovate bot PR events"]
    docker_changes -->|backend verification needed| docker_tests["tests<br/>builds local CI image"]
    docker_changes -->|Docker lint eligible| docker_lint["docker_lint"]
    docker_tests -->|image publication eligible| docker_ci["publish_ci on current default branch<br/>push and attest :ci under shared GHCR lock"]
    docker_lint --> docker_ci
    docker_tests -->|image verification needed| docker_smoke["production_smoke<br/>Puma HTTP and graceful shutdown"]
    docker_lint --> docker_smoke
    docker_ci --> docker_production["push_production on current default branch<br/>push image, attest digest and call webhook under shared GHCR lock"]
    docker_smoke --> docker_production
```

## Frontend verification

Skip the repeated tests on `main` only when the latest successful match is a push from a `renovate/` branch in this repository at the exact same commit. A failed lookup remains visible and the tests still run. PRs, branch pushes outside `main`, reruns and manual runs keep their full checks.

## Site publication

- The Pages workflow builds from the checked-out `events.csv`. A push touching the CSV or other site inputs starts deployment. The daily build keeps date-based pages current and also picks up changes that did not start a push workflow.
- Builds use the shared CI image cache. The `github-pages` environment is restricted to `main` and holds Cloudflare credentials. The Pages group serializes builds and deploys.
- Flyer pruning is manual. While ingestion can publish a flyer before its event is saved, a CSV-only cleanup could remove a flyer in use by an active submission.

## Google Sheets cutover

1. Pause the old form and OCR submissions and finish edits in `Approved`. Disable the legacy **Regenerate events** workflow. Wait for in-progress runs to finish and cancel queued runs before pushing the migration.
2. Compare the final `Approved` records with the staged `events.csv` across all existing columns. Reconcile any differences, preserve the order and poster references, and check the staged CSV as described in [the agent instructions](../../AGENTS.md#agent-workflow-for-adding-events).
3. After the approved push to `main`, verify the **Docker Checks** release revision and published image digest, then have the operator confirm that the hosting environment runs that image. Check Pages and verify the first approved submission by finding its returned `event_id` in `events.csv` and opening the published page with its poster and ICS before resuming routine intake.

For rollback after a CSV write, pause submissions and reconcile the Git records
with `Approved` before re-enabling the legacy exporter.

## Backend verification and publication

- Docker Checks compares immutable event revisions with full Git history. PR selection compares the merge result with the event's base commit. Pushes compare the previous and current commits. A missing comparison base or a manual run selects all checks. An empty diff selects backend tests and image verification and publication. Lint is selected for Docker-related paths, including both Docker ignore files.
- Image selection checks changed paths against the BuildKit context exported from the current revision and, if needed, the base revision. It uses the same exporter as `just show_dockerignore`, including `Dockerfile.dockerignore` when present. Changes to the Dockerfile, ignore files, or Docker Checks workflow and its scripts also select images. Paths excluded from both contexts follow the ordinary test and lint rules and skip image publication.
- `push_production` requires successful `publish_ci` and `production_smoke` from the same run. Each eligible production push refreshes `:ci` from its own revision, including dependency changes from any superseded run.
- Same-repository `renovate/` PR events skip Docker Checks when both the PR author and the triggering actor are Renovate. Push checks run on Renovate branches. Renovate merges action update PRs after CI passes. Updates to `docker://` action image digests require manual review.
- `:ci` is the published CI tooling image. In-repository verification builds it locally. `:latest` is the most recently published production-image-eligible revision on the default branch. The same production build pushes a full commit SHA tag. `production_smoke` tests the same source revision with the image's normal CMD and user, loopback HTTP and SIGTERM in `APP_ENV=test`. The publisher performs a separate `linux/amd64` build. The smoke does not validate the published digest or production integrations.
- Both published images use a pinned Ruby base and Debian snapshot, checked watchexec archives and the locked Ruby gems. The production OCR client reads the model catalog bundled with RubyLLM. Update the Debian snapshot and artifact checksums when updating those inputs.
- Docker Checks builds from the checkout so verification and publication use the same Docker ignore rules as context selection. The publishers normalize timestamps and file permissions and use stable metadata. The production SHA tag identifies the source revision externally. GitHub Actions attests each published digest separately so an attestation does not change it.
- Both writers use `ghcr-${{ github.repository }}` with `queue: max` and no cancellation of the active writer. Each rechecks the default-branch SHA just before Buildx, and production rechecks before sending its webhook. A branch update during the combined build and push can still precede the tag write. The webhook check stops the notification if the branch advanced. The webhook passes no digest to the downstream service.
- An eligible newer push can recover unpublished changes from a superseded run. If the branch advances to a revision that skips publication, start a new **Docker Checks → Run workflow** on `main` to verify and publish both tags and send the deploy webhook. A rerun of an old workflow uses the old revision and configuration. Automatic deletion of GHCR image versions is disabled.
