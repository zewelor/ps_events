# GitHub Actions Workflow Map

Update this diagram when a trigger, dependency, concurrency rule, or auto-commit path changes.

```mermaid
flowchart TD
    regen_trigger["push to regeneration workflow on main<br/>schedule / repository_dispatch / manual on main"] --> regenerate["Regenerate events<br/>group: regenerate-events, cancels active run"]
    regenerate --> regen_image["build local CI image"]
    regen_image --> regen_validate["download and validate CSV<br/>prune images and validate Jekyll build"]
    regen_validate --> regen_commit["auto-commit CSV and images<br/>with GITHUB_TOKEN"]
    regen_commit --> regen_complete["workflow_run completed successfully"]
    regen_commit -. no push workflow .-> token_note["GITHUB_TOKEN commit"]

    site_push["push to site inputs on main"] --> select_push["select_push compares the pushed commits"]
    select_push -. mixed push uses workflow_run .-> regen_complete
    select_push -->|direct deploy eligible| jekyll["build and deploy to Cloudflare<br/>group: pages, keeps active run"]
    regen_complete --> jekyll
    schedule_site["schedule / manual on main"] --> jekyll

    frontend_change["push / PR touching frontend inputs<br/>or manual"] --> frontend_checks["Frontend Checks<br/>JS tests and Jekyll with Chromium"]

    backend_change["push / PR with files outside site paths<br/>or manual"] --> docker_changes["Docker Checks: changes<br/>excludes eligible Renovate bot PR events"]
    docker_changes -->|backend verification needed| docker_tests["tests<br/>builds local CI image"]
    docker_changes -->|Docker lint eligible| docker_lint["docker_lint"]
    docker_tests --> docker_ci["publish_ci on current default branch<br/>push :ci under shared GHCR lock"]
    docker_lint --> docker_ci
    docker_tests --> docker_smoke["production_smoke<br/>Puma HTTP and graceful shutdown"]
    docker_lint --> docker_smoke
    docker_ci --> docker_production["push_production on current default branch<br/>image and webhook under shared GHCR lock"]
    docker_smoke --> docker_production
```

## Site publication

- Both site workflows build their CI image locally from the checked-out dependencies. The `ci` build cache is shared with Docker Checks. Successful regeneration hands off to Pages via `workflow_run`. For a push triggering both workflows, the Pages selector defers to the regeneration run when it can confirm the workflow changed and was not deleted. If the comparison is unavailable or its file list omits the workflow, the direct deploy can still run. The Pages group serializes eligible builds and deploys. A newer pending build can replace an older pending build.
- Regeneration and the Pages deployment run on the default branch. The native push filters still target `main` and Cloudflare uses `main` as its production channel. The Pages deploy uses the GitHub `github-pages` environment restricted to `main`. To scope `CSV_ENDPOINT` to an environment, create a regeneration environment restricted to `main`, set its secret, and reference that environment from the `regenerate` job. Confirm a successful regeneration before removing the repository-level secret. Cloudflare credentials can be scoped to the existing `github-pages` environment.
- A failed download, an empty or malformed CSV, missing columns, a row with the wrong number of fields, or a missing event name or start date prevents CSV replacement and image pruning. An export with no event rows also fails before pruning. The successful auto-commit uses `GITHUB_TOKEN`, whose pushes do not start a second push workflow.

## Backend verification and publication

- Docker Checks compares immutable event revisions with full Git history. PR selection compares the merge result with the event's base commit. Pushes compare the previous and current commits. A missing comparison base or a manual run selects all checks. Changes limited to root `AGENTS.md`, `README*`, `docs/`, the workflow map, Renovate configuration, or frontend inputs skip backend tests, smoke, and publication. Frontend inputs here include site files, E2E, top-level JavaScript tests, and the Frontend Checks workflow. Shared inputs such as the event schema, Docker configuration, and mixed changes with backend inputs still select backend verification. Root `images/` is part of the production Docker context and selects backend verification. The lint job selects Docker-related changes.
- Same-repository `renovate/` PR events skip Docker Checks when both the PR author and the triggering actor are Renovate. Push checks run on Renovate branches. Renovate merges action update PRs after CI passes. Updates to `docker://` action image digests require manual review.
- `:ci` is the published CI tooling image. In-repository verification builds it locally. `:latest` is the most recently published eligible backend revision on the default branch. The same production build pushes a full commit SHA tag. `production_smoke` tests the same source revision with the image's normal CMD and user, loopback HTTP and SIGTERM in `APP_ENV=test`. The publisher performs a separate `linux/amd64` build. The smoke does not validate the published digest or production integrations.
- Both writers use `ghcr-${{ github.repository }}` with `queue: max` and no cancellation of the active writer. Each rechecks the default-branch SHA just before Buildx, and production rechecks before sending its webhook. A branch update during the combined build and push can still precede the tag write. The webhook check stops the notification if the branch advanced. The webhook passes no digest to the downstream service.
- If publication fails because a newer commit advanced the branch and that commit skips backend publication (for example, a frontend-only or Renovate configuration change), start a new **Docker Checks → Run workflow** on `main` to verify and publish the current revision. A rerun of an old workflow uses the old revision and configuration. Automatic deletion of GHCR image versions is disabled.
