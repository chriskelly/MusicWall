#!/usr/bin/env python3
"""Tests for the Dependabot auto-merge workflow and configuration."""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from dataclasses import dataclass
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
WORKFLOW_PATH = REPO_ROOT / ".github" / "workflows" / "dependabot-auto-merge.yml"
CI_WORKFLOW_PATH = REPO_ROOT / ".github" / "workflows" / "ci-tests.yml"
TESTFLIGHT_WORKFLOW_PATH = (
    REPO_ROOT / ".github" / "workflows" / "testflight-release.yml"
)
DEPENDABOT_PATH = REPO_ROOT / ".github" / "dependabot.yml"

REPO = "chriskelly/MusicWall"
PR_URL = f"https://github.com/{REPO}/pull/300"
HEAD_SHA = "71e0f5acd574e23b7604c615c5f2549f37485092"
CHECKS = ["CI Tests"]

DISARM_STEP = "Disarm auto-merge before re-evaluating"
METADATA_STEP = "Dependabot metadata"
PREREQUISITES_STEP = "Check auto-merge prerequisites"
ENABLE_STEP = "Enable auto-merge for non-major updates"
PATCH_MINOR_CONDITION = (
    "steps.metadata.outputs.update-type == 'version-update:semver-patch' || "
    "steps.metadata.outputs.update-type == 'version-update:semver-minor'"
)

STUB_GH = """#!/usr/bin/env bash
set -euo pipefail
if [ -z "${GH_TOKEN:-}" ]; then
  echo "stub gh: missing GH_TOKEN" >&2
  exit 98
fi
if [ -n "${STUB_EXPECTED_TOKEN:-}" ] && [ "$GH_TOKEN" != "$STUB_EXPECTED_TOKEN" ]; then
  echo "stub gh: unexpected GH_TOKEN" >&2
  exit 98
fi
printf '%s\\n' "$*" >> "$STUB_CALLS"
if [ "$1" = "pr" ] && [ "$2" = "view" ]; then
  if [ "${STUB_VIEW_FAIL:-0}" = "1" ]; then
    echo "gh: view failed" >&2
    exit 1
  fi
  shift 2
  jq_expr=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --json) shift 2 ;;
      --jq) jq_expr="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  if [ -n "$jq_expr" ]; then jq -r "$jq_expr" "$STUB_PR"; else cat "$STUB_PR"; fi
  exit 0
fi
if [ "$1" = "pr" ] && [ "$2" = "merge" ]; then
  case " $* " in
    *" --disable-auto "*)
      if [ "${STUB_DISABLE_FAIL:-0}" = "1" ]; then
        echo "gh: disable-auto failed" >&2
        exit 1
      fi
      if [ "${STUB_IGNORE_DISABLE:-0}" != "1" ]; then
        printf '%s\\n' '{"autoMergeRequest":null}' > "$STUB_PR"
      fi
      ;;
    *" --auto "*)
      if [ "${STUB_AUTO_MERGE_FAIL:-0}" = "1" ]; then
        echo "gh: auto-merge refused" >&2
        exit 1
      fi
      ;;
  esac
  exit 0
fi
if [ "$1" = "api" ]; then
  shift
  jq_expr=""
  endpoint=""
  slurp=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --paginate) shift ;;
      --slurp) slurp=1; shift ;;
      --jq) jq_expr="$2"; shift 2 ;;
      -*) shift ;;
      *) [ -z "$endpoint" ] && endpoint="$1"; shift ;;
    esac
  done
  case "$endpoint" in
    *"/pulls/"*"/commits"*)
      if [ "${STUB_COMMITS_FAIL:-0}" = "1" ]; then
        echo "gh: commits failed" >&2
        exit 1
      fi
      source="$STUB_COMMITS"
      ;;
    *"/rules/branches/"*)
      if [ "${STUB_RULES_FAIL:-0}" = "1" ]; then
        echo "gh: rules failed" >&2
        exit 1
      fi
      source="$STUB_RULES"
      ;;
    *)
      echo "stub gh: unexpected api endpoint: $endpoint" >&2
      exit 99
      ;;
  esac
  if [ -n "$jq_expr" ]; then
    jq -r "$jq_expr" "$source"
  elif [ "$slurp" = "1" ]; then
    printf '['
    cat "$source"
    printf ']\n'
  else
    cat "$source"
  fi
  exit 0
fi
echo "stub gh: unhandled arguments: $*" >&2
exit 99
"""


@dataclass
class StepResult:
    status: int
    output: str
    calls: list[str]


def workflow_text() -> str:
    return WORKFLOW_PATH.read_text(encoding="utf-8")


def workflow_lines() -> tuple[str, ...]:
    return tuple(workflow_text().splitlines())


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip())


def step_lines(step_name: str) -> list[str]:
    lines = list(workflow_lines())
    start = next(
        (
            index
            for index, line in enumerate(lines)
            if line.strip() == f"- name: {step_name}"
        ),
        None,
    )
    assert start is not None, f"step not found: {step_name}"
    start_indent = _indent(lines[start])
    end = next(
        (
            index
            for index in range(start + 1, len(lines))
            if lines[index].strip()
            and (
                _indent(lines[index]) < start_indent
                or (
                    _indent(lines[index]) == start_indent
                    and lines[index].lstrip().startswith("- ")
                )
            )
        ),
        len(lines),
    )
    return lines[start:end]


def job_lines(job_name: str) -> list[str]:
    lines = list(workflow_lines())
    jobs_index = next(index for index, line in enumerate(lines) if line == "jobs:")
    start = next(
        index
        for index in range(jobs_index + 1, len(lines))
        if lines[index] == f"  {job_name}:"
    )
    end = next(
        (
            index
            for index in range(start + 1, len(lines))
            if lines[index].strip() and _indent(lines[index]) <= 2
        ),
        len(lines),
    )
    return lines[start:end]


def _if_condition(lines: list[str], *, context: str) -> str:
    for index, line in enumerate(lines):
        stripped = line.strip()
        if not stripped.startswith("if:"):
            continue
        value = stripped.removeprefix("if:").strip()
        if value not in {">-", ">", "|-", "|"}:
            return value
        indent = _indent(line)
        folded: list[str] = []
        for continuation in lines[index + 1 :]:
            if not continuation.strip():
                continue
            if _indent(continuation) <= indent:
                break
            folded.append(continuation.strip())
        return " ".join(folded)
    raise AssertionError(f"if condition not found for {context}")


def step_if_condition(step_name: str) -> str:
    return _if_condition(step_lines(step_name), context=f"step: {step_name}")


def job_if_condition(job_name: str) -> str:
    return _if_condition(job_lines(job_name), context=f"job {job_name}")


def _mapping_after(lines: list[str], key: str) -> dict[str, str]:
    index = next(index for index, line in enumerate(lines) if line.strip() == f"{key}:")
    indent = _indent(lines[index])
    mapping: dict[str, str] = {}
    for line in lines[index + 1 :]:
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if _indent(line) <= indent:
            break
        name, separator, value = stripped.partition(":")
        assert separator, f"expected mapping entry, got: {stripped}"
        mapping[name.strip()] = value.strip()
    return mapping


def step_env(step_name: str) -> dict[str, str]:
    lines = step_lines(step_name)
    if not any(line.strip() == "env:" for line in lines):
        return {}
    return _mapping_after(lines, "env")


def job_permissions(job_name: str) -> dict[str, str]:
    return _mapping_after(job_lines(job_name), "permissions")


def step_run_block(step_name: str) -> str:
    lines = step_lines(step_name)
    run = next(
        (index for index, line in enumerate(lines) if line.strip() == "run: |"),
        None,
    )
    assert run is not None, f"run block not found for step: {step_name}"
    indent = _indent(lines[run])
    body: list[str] = []
    for line in lines[run + 1 :]:
        if line.strip() and _indent(line) <= indent:
            break
        body.append(line)
    script = textwrap.dedent("\n".join(body))
    assert script.strip(), f"empty run block for step: {step_name}"
    return script


def step_uses(step_name: str) -> str:
    for line in step_lines(step_name):
        stripped = line.strip()
        if stripped.startswith("uses:"):
            return stripped.removeprefix("uses:").split("#", 1)[0].strip()
    raise AssertionError(f"uses not found for step: {step_name}")


def condition_allows(condition: str, update_type: str) -> bool:
    normalized = " ".join(condition.split())
    allowed = False
    for branch in normalized.split("||"):
        match = re.fullmatch(
            r"steps\.metadata\.outputs\.update-type == '([^']+)'",
            branch.strip(),
        )
        assert match, f"unexpected condition branch: {branch.strip()}"
        if match.group(1) == update_type:
            allowed = True
    return allowed


def dependabot_commit(sha: str, **overrides: Any) -> dict[str, Any]:
    commit: dict[str, Any] = {
        "sha": sha,
        "author": {"login": "dependabot[bot]"},
        "committer": {"login": "web-flow"},
        "commit": {"verification": {"verified": True}},
    }
    commit.update(overrides)
    return commit


def required_checks(
    contexts: list[str],
    *,
    integration_ids: dict[str, int | None] | None = None,
) -> list[dict[str, Any]]:
    entries: list[dict[str, Any]] = []
    for context in contexts:
        integration_id = (
            15368 if integration_ids is None else integration_ids.get(context, 15368)
        )
        entry: dict[str, Any] = {"context": context}
        if integration_id is not None:
            entry["integration_id"] = integration_id
        entries.append(entry)
    return [
        {
            "type": "required_status_checks",
            "parameters": {"required_status_checks": entries},
        }
    ]


DEFAULT_FIXTURES: dict[str, Any] = {
    "rules": required_checks(CHECKS),
    "commits": [dependabot_commit(HEAD_SHA)],
    "pr": {"autoMergeRequest": None},
}


def run_step(
    step_name: str,
    *,
    env: dict[str, str] | None = None,
    fixtures: dict[str, Any] | None = None,
) -> StepResult:
    if shutil.which("jq") is None:
        raise AssertionError("jq is required for workflow tests; install jq and rerun")
    with tempfile.TemporaryDirectory(prefix="dependabot-auto-merge-") as tmp:
        tmp_path = Path(tmp)
        bin_dir = tmp_path / "bin"
        fixture_dir = tmp_path / "fixtures"
        bin_dir.mkdir()
        fixture_dir.mkdir()
        calls_path = tmp_path / "calls"
        merged = {**DEFAULT_FIXTURES, **(fixtures or {})}

        def write_fixture(name: str, value: Any) -> str:
            path = fixture_dir / name
            path.write_text(
                value if isinstance(value, str) else json.dumps(value),
                encoding="utf-8",
            )
            return str(path)

        stub_env = {
            "STUB_RULES": write_fixture("rules.json", merged["rules"]),
            "STUB_COMMITS": write_fixture("commits.json", merged["commits"]),
            "STUB_PR": write_fixture("pr.json", merged["pr"]),
        }
        expected_token = (env or {}).get("GH_TOKEN")
        if expected_token:
            stub_env["STUB_EXPECTED_TOKEN"] = expected_token
        gh_path = bin_dir / "gh"
        gh_path.write_text(STUB_GH, encoding="utf-8")
        gh_path.chmod(0o755)

        script_env = {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "HOME": os.environ.get("HOME", ""),
            "GITHUB_REPOSITORY": REPO,
            "STUB_CALLS": str(calls_path),
            **stub_env,
            **(env or {}),
        }
        result = subprocess.run(
            [
                "bash",
                "--noprofile",
                "--norc",
                "-eo",
                "pipefail",
                "-c",
                step_run_block(step_name),
            ],
            cwd=tmp_path,
            env=script_env,
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
        try:
            calls = calls_path.read_text(encoding="utf-8")
        except FileNotFoundError:
            calls = ""
        return StepResult(
            status=result.returncode,
            output=f"{result.stdout}{result.stderr}",
            calls=calls.splitlines(),
        )


def dependabot_blocks() -> dict[str, str]:
    text = DEPENDABOT_PATH.read_text(encoding="utf-8")
    return {
        match.group(1): match.group(2)
        for match in re.finditer(
            r'(?ms)^  - package-ecosystem:\s*"?([^\s"]+)"?\n(.*?)'
            r"(?=^  - package-ecosystem:|\Z)",
            text,
        )
    }


class WorkflowStaticTests(unittest.TestCase):
    def test_workflow_disarms_before_metadata_and_rearms_last(self) -> None:
        disarm_job = "\n".join(job_lines("disarm"))
        arm_job = "\n".join(job_lines("dependabot"))
        self.assertIn(DISARM_STEP, disarm_job)
        self.assertNotIn(METADATA_STEP, disarm_job)
        self.assertIn("    needs: disarm", arm_job)
        names = [METADATA_STEP, PREREQUISITES_STEP, ENABLE_STEP]
        positions = [arm_job.index(f"- name: {name}") for name in names]
        self.assertEqual(positions, sorted(positions))

    def test_disarm_step_is_unconditional(self) -> None:
        self.assertFalse(
            any(line.strip().startswith("if:") for line in step_lines(DISARM_STEP))
        )

    def test_workflow_triggers_on_pull_request_target_for_main(self) -> None:
        self.assertRegex(
            workflow_text(),
            r"on:\s*\n\s+pull_request_target:\s*\n\s+branches: \[main\]\s*\n"
            r"\s+types: \[opened, synchronize, reopened\]",
        )

    def test_workflow_jobs_only_run_for_same_repo_dependabot_prs(self) -> None:
        expected = (
            "github.event.pull_request.user.login == 'dependabot[bot]' && "
            f"github.repository == '{REPO}' && "
            "github.event.pull_request.head.repo.full_name == github.repository"
        )
        for job_name in ("disarm", "dependabot"):
            with self.subTest(job=job_name):
                self.assertEqual(job_if_condition(job_name), expected)

    def test_metadata_action_is_sha_pinned(self) -> None:
        self.assertRegex(
            step_uses(METADATA_STEP),
            r"^dependabot/fetch-metadata@[0-9a-f]{40}$",
        )

    def test_workflow_does_not_checkout_pr_code(self) -> None:
        self.assertNotIn("actions/checkout", workflow_text())

    def test_workflow_scopes_github_token_permissions(self) -> None:
        permission_lines = [
            line.strip()
            for line in workflow_lines()
            if line.strip().startswith("permissions:")
        ]
        self.assertEqual(
            permission_lines,
            ["permissions: {}", "permissions:", "permissions:"],
        )
        self.assertEqual(
            job_permissions("disarm"),
            {"contents": "write", "pull-requests": "write"},
        )
        self.assertEqual(
            job_permissions("dependabot"),
            {"contents": "read", "pull-requests": "read"},
        )

    def test_workflow_step_env_mappings_are_exact(self) -> None:
        self.assertEqual(
            step_env(DISARM_STEP),
            {
                "GH_TOKEN": "${{ github.token }}",
                "PR_URL": "${{ github.event.pull_request.html_url }}",
            },
        )
        self.assertEqual(
            step_env(PREREQUISITES_STEP),
            {
                "GH_TOKEN": "${{ github.token }}",
                "BASE_REF": "${{ github.event.pull_request.base.ref }}",
                "PR_NUMBER": "${{ github.event.pull_request.number }}",
                "HEAD_SHA": "${{ github.event.pull_request.head.sha }}",
            },
        )
        self.assertEqual(
            step_env(ENABLE_STEP),
            {
                "GH_TOKEN": "${{ secrets.AUTO_MERGE_TOKEN }}",
                "PR_URL": "${{ github.event.pull_request.html_url }}",
                "HEAD_SHA": "${{ github.event.pull_request.head.sha }}",
            },
        )
        self.assertEqual(step_env(METADATA_STEP), {})
        self.assertEqual(
            workflow_text().count("${{ secrets.AUTO_MERGE_TOKEN }}"), 1
        )

    def test_update_type_gate_allows_only_patch_and_minor(self) -> None:
        for step_name in (PREREQUISITES_STEP, ENABLE_STEP):
            with self.subTest(step=step_name):
                condition = " ".join(step_if_condition(step_name).split())
                self.assertEqual(condition, PATCH_MINOR_CONDITION)
                self.assertTrue(
                    condition_allows(
                        condition, "version-update:semver-patch"
                    )
                )
                self.assertTrue(
                    condition_allows(
                        condition, "version-update:semver-minor"
                    )
                )
                self.assertFalse(
                    condition_allows(
                        condition, "version-update:semver-major"
                    )
                )
                self.assertFalse(
                    condition_allows(
                        condition, "version-update:semver-unknown"
                    )
                )
                self.assertFalse(condition_allows(condition, ""))

    def test_ci_tests_runs_workflow_tests(self) -> None:
        self.assertIn(
            "python3 Scripts/test_workflows.py",
            CI_WORKFLOW_PATH.read_text(encoding="utf-8"),
        )

    def test_dependabot_labels_every_update_no_deploy(self) -> None:
        blocks = dependabot_blocks()
        self.assertEqual(set(blocks), {"bundler", "github-actions"})
        for ecosystem, block in blocks.items():
            with self.subTest(ecosystem=ecosystem):
                self.assertIn('directory: "/"', block)
                self.assertIn('interval: "weekly"', block)
                self.assertIn("labels:\n      - no-deploy", block)

    def test_testflight_preview_reads_no_deploy_label(self) -> None:
        testflight = TESTFLIGHT_WORKFLOW_PATH.read_text(encoding="utf-8")
        self.assertIn('labels.includes("no-deploy")', testflight)


class DisarmStepTests(unittest.TestCase):
    def test_disarm_step_disables_existing_auto_merge(self) -> None:
        result = run_step(
            DISARM_STEP,
            env={"GH_TOKEN": "github-token", "PR_URL": PR_URL},
            fixtures={"pr": {"autoMergeRequest": {"enabledBy": {"login": "x"}}}},
        )

        self.assertEqual(result.status, 0, result.output)
        self.assertEqual(len(result.calls), 3)
        self.assertIn("pr view", result.calls[0])
        self.assertIn("pr merge --disable-auto", result.calls[1])
        self.assertIn("pr view", result.calls[2])

    def test_disarm_step_leaves_unarmed_pr_alone(self) -> None:
        result = run_step(
            DISARM_STEP,
            env={"GH_TOKEN": "github-token", "PR_URL": PR_URL},
        )

        self.assertEqual(result.status, 0, result.output)
        self.assertEqual(len(result.calls), 1)
        self.assertIn("pr view", result.calls[0])

    def test_disarm_step_fails_when_github_token_is_missing(self) -> None:
        result = run_step(
            DISARM_STEP,
            env={"GH_TOKEN": "", "PR_URL": PR_URL},
            fixtures={"pr": {"autoMergeRequest": {"enabledBy": {"login": "x"}}}},
        )

        self.assertEqual(result.status, 1)
        self.assertIn("GITHUB_TOKEN", result.output)
        self.assertEqual(result.calls, [])

    def test_disarm_step_fails_when_auto_merge_state_is_unreadable(self) -> None:
        result = run_step(
            DISARM_STEP,
            env={
                "GH_TOKEN": "github-token",
                "PR_URL": PR_URL,
                "STUB_VIEW_FAIL": "1",
            },
        )

        self.assertEqual(result.status, 1)
        self.assertIn("view failed", result.output)
        self.assertEqual(len(result.calls), 1)

    def test_disarm_step_fails_when_disabling_auto_merge_fails(self) -> None:
        result = run_step(
            DISARM_STEP,
            env={
                "GH_TOKEN": "github-token",
                "PR_URL": PR_URL,
                "STUB_DISABLE_FAIL": "1",
            },
            fixtures={"pr": {"autoMergeRequest": {"enabledBy": {"login": "x"}}}},
        )

        self.assertEqual(result.status, 1)
        self.assertIn("Could not disable auto-merge", result.output)
        self.assertEqual(len(result.calls), 2)

    def test_disarm_step_fails_when_auto_merge_remains_enabled(self) -> None:
        result = run_step(
            DISARM_STEP,
            env={
                "GH_TOKEN": "github-token",
                "PR_URL": PR_URL,
                "STUB_IGNORE_DISABLE": "1",
            },
            fixtures={"pr": {"autoMergeRequest": {"enabledBy": {"login": "x"}}}},
        )

        self.assertEqual(result.status, 1)
        self.assertIn("still enabled", result.output)
        self.assertEqual(len(result.calls), 3)


PREREQUISITES_ENV = {
    "GH_TOKEN": "read-token",
    "BASE_REF": "main",
    "PR_NUMBER": "300",
    "HEAD_SHA": HEAD_SHA,
}


class PrerequisitesStepTests(unittest.TestCase):
    def test_prerequisites_pass_with_required_checks_and_dependabot_commits(
        self,
    ) -> None:
        result = run_step(PREREQUISITES_STEP, env=PREREQUISITES_ENV)

        self.assertEqual(result.status, 0, result.output)
        self.assertTrue(any("/rules/branches/main" in call for call in result.calls))
        self.assertTrue(any("/pulls/300/commits" in call for call in result.calls))

    def test_prerequisites_accept_dependabot_or_web_flow_committers(self) -> None:
        commits = [
            dependabot_commit(HEAD_SHA),
            dependabot_commit("second-sha", committer={"login": "dependabot[bot]"}),
        ]
        result = run_step(
            PREREQUISITES_STEP,
            env=PREREQUISITES_ENV,
            fixtures={"commits": commits},
        )

        self.assertEqual(result.status, 0, result.output)

    def test_prerequisites_fail_naming_missing_required_check(self) -> None:
        result = run_step(
            PREREQUISITES_STEP,
            env=PREREQUISITES_ENV,
            fixtures={"rules": required_checks([])},
        )

        self.assertEqual(result.status, 1)
        self.assertIn("must require the status check: CI Tests", result.output)
        self.assertIn("from GitHub Actions integration 15368", result.output)

    def test_prerequisites_reject_required_check_from_wrong_integration(
        self,
    ) -> None:
        for context, integration_id in [
            ("CI Tests", None),
            ("CI Tests", 99999),
        ]:
            with self.subTest(context=context, integration_id=integration_id):
                rules = required_checks(
                    CHECKS, integration_ids={context: integration_id}
                )
                result = run_step(
                    PREREQUISITES_STEP,
                    env=PREREQUISITES_ENV,
                    fixtures={"rules": rules},
                )

                self.assertEqual(result.status, 1)
                self.assertIn(
                    "must require the status check: CI Tests", result.output
                )
                self.assertIn(
                    "from GitHub Actions integration 15368", result.output
                )

    def test_prerequisites_fail_closed_on_malformed_rules_payload(self) -> None:
        result = run_step(
            PREREQUISITES_STEP,
            env=PREREQUISITES_ENV,
            fixtures={"rules": "{not json"},
        )

        self.assertEqual(result.status, 1)

    def test_prerequisites_fail_closed_when_rules_request_fails(self) -> None:
        result = run_step(
            PREREQUISITES_STEP,
            env={**PREREQUISITES_ENV, "STUB_RULES_FAIL": "1"},
        )

        self.assertEqual(result.status, 1)
        self.assertIn(
            "Could not read the required status checks for main", result.output
        )

    def test_prerequisites_fail_closed_when_commits_request_fails(self) -> None:
        result = run_step(
            PREREQUISITES_STEP,
            env={**PREREQUISITES_ENV, "STUB_COMMITS_FAIL": "1"},
        )

        self.assertEqual(result.status, 1)
        self.assertIn("Could not list commits for PR #300", result.output)

    def test_prerequisites_fail_closed_on_unexpected_commits_shape(self) -> None:
        for fixture in ({}, [], None, [[]], "{not json"):
            with self.subTest(fixture=fixture):
                result = run_step(
                    PREREQUISITES_STEP,
                    env=PREREQUISITES_ENV,
                    fixtures={"commits": fixture},
                )

                self.assertEqual(result.status, 1)

    def test_prerequisites_require_head_commit_in_payload(self) -> None:
        result = run_step(
            PREREQUISITES_STEP,
            env=PREREQUISITES_ENV,
            fixtures={"commits": [dependabot_commit("other-sha")]},
        )

        self.assertEqual(result.status, 1)
        self.assertIn("Could not verify commits for PR #300", result.output)

    def test_prerequisites_reject_null_author_or_committer(self) -> None:
        for overrides in ({"author": None}, {"committer": None}):
            with self.subTest(overrides=overrides):
                result = run_step(
                    PREREQUISITES_STEP,
                    env=PREREQUISITES_ENV,
                    fixtures={
                        "commits": [dependabot_commit(HEAD_SHA, **overrides)]
                    },
                )

                self.assertEqual(result.status, 1)
                self.assertIn(HEAD_SHA, result.output)

    def test_prerequisites_reject_non_dependabot_author(self) -> None:
        human = dependabot_commit(HEAD_SHA, author={"login": "chriskelly"})
        result = run_step(
            PREREQUISITES_STEP,
            env=PREREQUISITES_ENV,
            fixtures={"commits": [human]},
        )

        self.assertEqual(result.status, 1)
        self.assertIn(HEAD_SHA, result.output)
        self.assertIn("dependabot[bot]", result.output)

    def test_prerequisites_reject_unverified_commit(self) -> None:
        unverified = dependabot_commit(
            HEAD_SHA, commit={"verification": {"verified": False}}
        )
        result = run_step(
            PREREQUISITES_STEP,
            env=PREREQUISITES_ENV,
            fixtures={"commits": [unverified]},
        )

        self.assertEqual(result.status, 1)
        self.assertIn(HEAD_SHA, result.output)

    def test_prerequisites_reject_human_committer(self) -> None:
        spoofed = dependabot_commit(HEAD_SHA, committer={"login": "chriskelly"})
        result = run_step(
            PREREQUISITES_STEP,
            env=PREREQUISITES_ENV,
            fixtures={"commits": [spoofed]},
        )

        self.assertEqual(result.status, 1)
        self.assertIn(HEAD_SHA, result.output)

    def test_prerequisites_reject_later_non_dependabot_commit(self) -> None:
        human = dependabot_commit("human-sha", author={"login": "chriskelly"})
        commits = [dependabot_commit(HEAD_SHA), human]
        result = run_step(
            PREREQUISITES_STEP,
            env=PREREQUISITES_ENV,
            fixtures={"commits": commits},
        )

        self.assertEqual(result.status, 1)
        self.assertIn("human-sha", result.output)


class EnableStepTests(unittest.TestCase):
    def test_enable_step_arms_auto_merge_against_evaluated_head(self) -> None:
        result = run_step(
            ENABLE_STEP,
            env={"GH_TOKEN": "pat", "PR_URL": PR_URL, "HEAD_SHA": HEAD_SHA},
        )

        self.assertEqual(result.status, 0, result.output)
        self.assertEqual(
            result.calls,
            [f"pr merge --auto --merge --match-head-commit {HEAD_SHA} {PR_URL}"],
        )

    def test_enable_step_fails_when_token_secret_is_missing(self) -> None:
        result = run_step(
            ENABLE_STEP,
            env={"GH_TOKEN": "", "PR_URL": PR_URL, "HEAD_SHA": HEAD_SHA},
        )

        self.assertEqual(result.status, 1)
        self.assertIn("AUTO_MERGE_TOKEN", result.output)
        self.assertEqual(result.calls, [])

    def test_enable_step_fails_when_auto_merge_is_refused(self) -> None:
        result = run_step(
            ENABLE_STEP,
            env={
                "GH_TOKEN": "pat",
                "PR_URL": PR_URL,
                "HEAD_SHA": HEAD_SHA,
                "STUB_AUTO_MERGE_FAIL": "1",
            },
        )

        self.assertEqual(result.status, 1)
        self.assertIn("auto-merge refused", result.output)


if __name__ == "__main__":
    unittest.main()
