# CI and delivery

How GitHub Actions builds, tests, previews, and releases the app. Read before changing a workflow, a Fastlane lane, or the signing and secret setup.

## Pipelines

```mermaid
flowchart LR
  Agent[Agent edits code + opens PR] --> CiTests[ci-tests workflow]
  CiTests --> Preview[testflight-release workflow]
  Preview --> TF[TestFlight internal]
  Human[Human tests on device] --> Approve[Approve PR]
  Approve --> Main[Merge to main]
  Tag[Human tags vX.Y.Z or manual dispatch] --> Release[app-store-release workflow]
  Release --> ASC[App Store Connect review]
  Release --> Clear[clear-release-notes workflow]
  Clear --> Notes[release_notes.txt emptied on main]
```

| Stage | Trigger | What runs | Human |
|-------|---------|-----------|-------|
| Fast feedback | PR push or push to `main` | `ci-tests` runs `ci_tests`: both test targets, coverage gate, warnings report | Optional |
| Feature validation | Successful completion of `ci-tests` on a PR (default) | `testflight-release` runs match → build → **TestFlight internal** | **Test on device** before approving the PR |
| Store release | Push tag `v*` (for example `vX.Y.Z`) or **Actions → App Store Release → Run workflow** with a version | Upload and **submit for review**; **automatic release** after Apple approves | Monitor in App Store Connect (no manual Release click) |
| Store release cleanup | Successful **App Store Release** run | `clear-release-notes` truncates `release_notes.txt` on `main` in one bot commit with `[skip ci]` | Optional |

The **`no-deploy`** label skips signing and the TestFlight upload for that PR; `testflight-release` still runs and comments that the upload was skipped.

A run with a PR is named `TestFlight — PR <number>`, from the manual `pr_number` input or the `workflow_run` payload, even though a chained run's own ref says `main`. A chained run whose CI failed is named the same way but skipped by the job guard. A chained run whose payload carries no PR is named `TestFlight — <head branch>`; it produces no build: a successful same-repo PR run fails in `Resolve PR context`, and a push to `main` is skipped by the job guard.

For a PR without `no-deploy`, the PR comment bot posts the workflow run number (labeled `Build number` in its comment) and a run link. The uploaded build number is the `Build number N` line in the Actions log, or the `using BUILD_NUMBER` line if the App Store Connect lookup fails; reference that in review notes.

## Dependabot updates and auto-merge

Version updates come from `.github/dependabot.yml`: the `bundler` ecosystem at `/` updates `Gemfile.lock`, and `github-actions` at `/` updates action refs. Both check weekly and explicitly label every PR `no-deploy`, so `TestFlight Release` skips signing and the TestFlight upload and posts the skip comment. The label is listed explicitly in `dependabot.yml`; do not rely on `labels: []` to suppress GitHub's default labels.

`.github/workflows/dependabot-auto-merge.yml` enables GitHub auto-merge for non-major Dependabot PRs targeting `main` whose update type is `version-update:semver-patch` or `version-update:semver-minor`. It runs on `pull_request_target` (`opened`, `synchronize`, `reopened`) because Dependabot-triggered `pull_request` runs get a read-only `GITHUB_TOKEN`; it never checks out PR code. Its jobs are limited to same-repository `dependabot[bot]` PRs in `chriskelly/MusicWall`.

The `disarm` job first disables any existing auto-merge using the workflow's `GITHUB_TOKEN` (`pull-requests: write` and `contents: write`, which `disablePullRequestAutoMerge` requires), so a missing or expired PAT cannot leave a previously armed PR armed. The `dependabot` job runs only after disarm succeeds and re-arms auto-merge only after all gates pass. A major or unknown update stays disarmed and manual; a failed metadata action, failed preflight, non-Dependabot commit, or stale head leaves auto-merge off. If GitHub refuses the disarm request itself, the run fails; the PR may remain armed, so check a red Dependabot auto-merge run. `dependabot/fetch-metadata` verifies only the first commit, so the workflow requires every commit in the PR to be authored by `dependabot[bot]`, committed by `dependabot[bot]` or GitHub's `web-flow`, and certified by a verified signature, and requires the evaluated head commit to be present in the commits response. `gh pr merge --auto --merge --match-head-commit` refuses a head that changed after evaluation.

The merge uses the `AUTO_MERGE_TOKEN` repository secret, a fine-grained personal access token scoped to this repository with **Contents: read and write**, **Pull requests: read and write**, and **Workflows: read and write**. `GITHUB_TOKEN` cannot be used to merge: a push attributed to it does not trigger other workflows, so the post-merge `push` `CI Tests` run on `main` would not start. The `dependabot` job's `GITHUB_TOKEN` stays read-only; the Workflows permission lets `github-actions` Dependabot PRs that edit workflow files merge.

The workflow fails closed before arming auto-merge unless the `main` ruleset requires the `CI Tests` check from the GitHub Actions integration (`15368`). It does not preflight **Allow auto-merge**: verify it in Settings (or via GraphQL `repository { autoMergeAllowed }`). With Allow auto-merge off, `gh pr merge --auto` errors while checks are pending and can only merge a PR whose requirements are already met, so keep Allow auto-merge on.

Auto-merge completes only when the required status checks pass. Red checks, merge conflicts, or a missing required setting leave the PR open.

### Dependabot auto-merge owner setup

These are repository settings, not workflow state. Apply them after the workflow is on `main`, because `pull_request_target` runs the base branch's workflow file and Dependabot reads `.github/dependabot.yml` from the default branch.

1. **Allow auto-merge** — Settings → General → Pull requests → Allow auto-merge. Required; not preflighted by the workflow.

2. **`main` ruleset requiring `CI Tests`** — active, no bypass actors, strict "require branches to be up to date" off. The workflow fails closed until this context is present. Create it with:

   ```sh
   gh api -X POST repos/chriskelly/MusicWall/rulesets --input - <<'JSON'
   {
     "name": "Require PR checks",
     "target": "branch",
     "enforcement": "active",
     "conditions": {
       "ref_name": {
         "include": ["~DEFAULT_BRANCH"],
         "exclude": []
       }
     },
     "rules": [
       {
         "type": "required_status_checks",
         "parameters": {
           "strict_required_status_checks_policy": false,
           "required_status_checks": [
             {"context": "CI Tests", "integration_id": 15368}
           ]
         }
       }
     ]
   }
   JSON
   ```

3. **Actions event policy** allowing `pull_request_target` — GitHub blocks `pull_request_target` by default in public repositories. The policy targets this workflow path, but the default block is repository-level, so enabling the event may make `pull_request_target` available to other workflow files too. Create it with:

   ```sh
   gh api -X POST repos/chriskelly/MusicWall/actions/policies --input - <<'JSON'
   {
     "name": "Allow pull_request_target for Dependabot auto-merge",
     "enforcement": "active",
     "conditions": {
       "workflow_path": {
         "include": [".github/workflows/dependabot-auto-merge.yml"],
         "exclude": []
       }
     },
     "rules": [
       {
         "type": "restrict_action_events",
         "parameters": {
           "allowed_events": ["pull_request_target"]
         }
       }
     ]
   }
   JSON
   ```

4. **`AUTO_MERGE_TOKEN` Actions secret** — fine-grained PAT scoped only to `chriskelly/MusicWall` with Contents, Pull requests, and Workflows read and write, stored as an Actions repository secret (not a Dependabot secret). Arming fails closed when the secret is absent; the disarm job uses `GITHUB_TOKEN`.

After the settings are applied, trigger Dependabot (Actions → Dependabot Updates → Check for updates, or wait for the weekly schedule) and verify on the new PR: it carries `no-deploy`, `TestFlight Release` skips signing and the TestFlight upload (posting the skip comment), a green patch/minor PR auto-merges once `CI Tests` passes, and a major or failing PR stays open.

## Ruby toolchain

The three Fastlane workflows pin Ruby 4.0 with `ruby-version: "4.0"` in `ruby/setup-ruby`, which resolves to the latest stable 4.0.x release. Fastlane 2.243.0 is locked in [`Gemfile.lock`](../Gemfile.lock) and requires Ruby 3.3.0 or newer; use Ruby 4.0 locally to match CI.

## Secrets (humans only)

Stored in GitHub → Settings → Secrets and variables → Actions. Agents reference secret **names** only; never print or commit values.

| Secret | Purpose |
|--------|---------|
| `MATCH_PASSWORD` | Decrypt match cert repo |
| `MATCH_GIT_PRIVATE_KEY` | SSH deploy key (read cert repo) |
| `MATCH_GIT_URL` | `git@github.com:…/musicwall-match-certs.git` |
| `APP_STORE_CONNECT_API_KEY_KEY_ID` | App Store Connect API |
| `APP_STORE_CONNECT_API_KEY_ISSUER_ID` | App Store Connect API |
| `APP_STORE_CONNECT_API_KEY_CONTENT` | Base64 `.p8` key |
| `AUTO_MERGE_TOKEN` | Fine-grained PAT for Dependabot auto-merge (Contents, Pull requests, Workflows read/write) |

## Before marking work complete

1. Confirm `ci-tests` passes before relying on `testflight-release`, or explain why `no-deploy` is appropriate.
2. Note any MusicKit or device-only verification for the human.
3. **Workflow evidence** means the Actions run log and the bot's run link; TestFlight processing and App Store submission status come from App Store Connect.

## Common failures

| Symptom | Likely cause |
|---------|----------------|
| match fails on CI | Wrong `MATCH_PASSWORD` or deploy key |
| No profiles for MusicWall | MusicKit capability missing on the App ID; re-run match on a Mac |
| Upload rejected as a duplicate build | Build number collision — CI must increment `CFBundleVersion` |
| Music works in the simulator but not TestFlight | Test the **internal TestFlight** build, not the simulator |
