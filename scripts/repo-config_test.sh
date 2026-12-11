#!/usr/bin/env bash
#
# Conformance checks for the repository's build and CI configuration: the
# rules in README.md ("Image") and the decision log
# docs/adr/dependabot-image-versions.md that nothing else would catch.
# yq comes from $YQ (a binary path), as in scripts/render-manifest.sh.
#
# Usage: scripts/repo-config_test.sh

set -uo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
dockerfile="${repo}/Dockerfile"
release="${repo}/.github/workflows/release-image.yaml"

# Every input must exist: a missing file would otherwise read as "no match".
for f in "${dockerfile}" "${release}" "${repo}/Makefile" "${repo}/README.md" \
  "${repo}/.github/dependabot.yml" "${repo}/.github/workflows/auto-merge.yaml"; do
  [[ -f "${f}" ]] || { echo "FAIL - ${f} does not exist" >&2; exit 1; }
done

if [[ -n "${YQ:-}" ]]; then
  yq_cmd=("${YQ}")
else
  yq_cmd=(go -C "${repo}/versions" tool yq)
fi

passed=0
failed=0

pass() {
  passed=$((passed + 1))
  echo "ok   - $1"
}
fail() {
  failed=$((failed + 1))
  echo "FAIL - $1" >&2
  if [[ -n "${2:-}" ]]; then echo "       $2" >&2; fi
}

# expect_eq NAME GOT WANT
expect_eq() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "want '$3', got '$2'"; fi
}

# --- release workflow: log in and publish only from main ---------------------
expect_eq "PUBLISH is true only on main for push, schedule or manual runs" \
  "$("${yq_cmd[@]}" '.env.PUBLISH' "${release}")" \
  "\${{ github.ref == 'refs/heads/main' && (github.event_name == 'push' || github.event_name == 'schedule' || github.event_name == 'workflow_dispatch') }}"
expect_eq "concurrency groups by the full ref only" \
  "$("${yq_cmd[@]}" '.concurrency.group' "${release}")" "\${{ github.workflow }}-\${{ github.ref }}"
push_step='.jobs.build-and-push-image.steps[] | select(.with.push != null and .with.platforms != null)'
expect_eq "the multi-platform build pushes only when PUBLISH" \
  "$("${yq_cmd[@]}" "${push_step} | .with.push" "${release}")" "\${{ env.PUBLISH == 'true' }}"
expect_eq "Docker Hub login happens only when PUBLISH" \
  "$("${yq_cmd[@]}" '.jobs[].steps[] | select(.uses == "docker/login-action*") | .if' "${release}")" \
  "\${{ env.PUBLISH == 'true' }}"
expect_eq "secrets reach only the login and Slack steps" \
  "$("${yq_cmd[@]}" '[.jobs[].steps[] | select(to_yaml | test("secrets\\.")) | .uses | sub("@.*", "")] | join(",")' "${release}")" \
  'docker/login-action,act10ns/slack'
expect_eq "multi-platform build covers amd64 and arm64" \
  "$("${yq_cmd[@]}" "${push_step} | .with.platforms" "${release}")" 'linux/amd64,linux/arm64'
expect_eq "the workflow has exactly two build steps (so the next check is not vacuous)" \
  "$("${yq_cmd[@]}" '[.jobs[].steps[] | select(.uses == "docker/build-push-action*")] | length' "${release}")" '2'
expect_eq "no other build step pushes" \
  "$("${yq_cmd[@]}" '[.jobs[].steps[] | select(.uses == "docker/build-push-action*" and .with.push != false and .with.platforms == null)] | length' "${release}")" '0'
expect_eq "release workflow still runs on schedule" \
  "$("${yq_cmd[@]}" '.on.schedule | length' "${release}")" '1'

# --- merge queue: required workflows must report on merge_group ------------
for wf in release-image pre-commit; do
  expect_eq "${wf}.yaml runs in the merge queue" \
    "$("${yq_cmd[@]}" '.on | has("merge_group")' "${repo}/.github/workflows/${wf}.yaml")" 'true'
done

# --- actions pinned by full commit SHA, with the version for Dependabot ------
unpinned=$(grep -rnE '^\s*(-\s+)?uses:' "${repo}/.github/workflows" \
  | grep -vE 'uses: \./|uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40} # v[0-9]+(\.[0-9]+)*$')
[[ $? -le 1 ]] || unpinned="grep failed"
expect_eq "every action is pinned to a commit SHA with a version comment" "${unpinned}" ''

# --- Dockerfile: compiler and module integrity (ADR D2, D4) ------------------
if grep -qx 'ENV GOTOOLCHAIN=local' "${dockerfile}"; then
  pass "Dockerfile builds with GOTOOLCHAIN=local"
else
  fail "Dockerfile builds with GOTOOLCHAIN=local"
fi
overrides=$(grep -nE '\b(GOFLAGS|GONOSUMDB|GONOSUMCHECK|GOSUMDB|GOPROXY|GOINSECURE|GOPRIVATE|GONOPROXY)\b' "${dockerfile}")
[[ $? -le 1 ]] || overrides="grep failed"
expect_eq "Dockerfile does not override Go module integrity settings" "${overrides}" ''

# --- Dependabot: grouped weekly updates with a cooldown (spec AC 9) -----------
# dependabot_problems FILE : prints every entry that breaks the rules, or nothing.
dependabot_problems() {
  "${yq_cmd[@]}" '
    .updates[]
    | select(
        .schedule.interval != "weekly"
        or .cooldown."default-days" != 7
        or (.groups.all.patterns | to_json(0)) != "[\"*\"]"
      )
    | .["package-ecosystem"] + " " + .directory
  ' "$1"
}
dependabot="${repo}/.github/dependabot.yml"
expect_eq "every Dependabot entry is weekly, grouped and has a 7-day cooldown" \
  "$(dependabot_problems "${dependabot}")" ''
expect_eq "Dependabot covers versions/, the Dockerfile and the workflows" \
  "$("${yq_cmd[@]}" '[.updates[] | .["package-ecosystem"] + " " + .directory] | sort | join(",")' "${dependabot}")" \
  'docker /,github-actions /,gomod /versions/'
# TEMPORARY (DPDV-20517): remove together with the ignore in dependabot.yml.
expect_eq "versions/ holds hashicorp modules and the OTel release (DPDV-20517)" \
  "$("${yq_cmd[@]}" '.updates[] | select(.directory == "/versions/") | [.ignore[].dependency-name] | join(",")' "${dependabot}")" \
  'github.com/hashicorp/*,go.opentelemetry.io/collector/cmd/builder'
# The check above must notice a broken entry, not just pass on a good file.
mutated="$(mktemp)"
trap 'rm -f "${mutated}"' EXIT
"${yq_cmd[@]}" '(.updates[] | select(.directory == "/versions/")) |= del(.cooldown)' "${dependabot}" >"${mutated}"
expect_eq "the Dependabot check flags an entry without a cooldown" \
  "$(dependabot_problems "${mutated}")" 'gomod /versions/'
"${yq_cmd[@]}" '(.updates[] | select(.["package-ecosystem"] == "docker")) |= del(.groups)' "${dependabot}" >"${mutated}"
expect_eq "the Dependabot check flags an entry without a group" \
  "$(dependabot_problems "${mutated}")" 'docker /'

# --- auto-merge: only Dependabot PRs, squash after required checks (AC 10) ----
automerge="${repo}/.github/workflows/auto-merge.yaml"
expect_eq "auto-merge runs for PRs to main" \
  "$("${yq_cmd[@]}" '.on.pull_request.branches | join(",")' "${automerge}")" 'main'
# automerge_guards FILE : the job condition and each step's name and condition.
automerge_guards() {
  "${yq_cmd[@]}" '[.jobs.auto-merge.if] + [.jobs.auto-merge.steps[] | .name + ": " + .if] | join("|")' "$1"
}
want_guards="github.event.pull_request.user.login == 'dependabot[bot]'"
want_guards+="|Withdraw approval and auto-merge after a push or re-run by someone else:"
want_guards+=" github.actor != 'dependabot[bot]' || github.triggering_actor != 'dependabot[bot]'"
want_guards+="|Approve: github.actor == 'dependabot[bot]' && github.triggering_actor == 'dependabot[bot]'"
want_guards+="|Enable auto-merge: github.actor == 'dependabot[bot]' && github.triggering_actor == 'dependabot[bot]'"
expect_eq "auto-merge approves only Dependabot's own pushes and runs, and withdraws after anyone else's" \
  "$(automerge_guards "${automerge}")" "${want_guards}"
expect_eq "a push by someone else disables auto-merge and dismisses the automated approval" \
  "$("${yq_cmd[@]}" '.jobs[].steps[0].run | (test("--disable-auto") and test("/dismissals"))' "${automerge}")" 'true'
expect_eq "auto-merge grants write access only to its job" \
  "$("${yq_cmd[@]}" '(.permissions | to_json(0)) + " " + (.jobs.auto-merge.permissions | to_json(0))' "${automerge}")" \
  '{} {"contents":"write","pull-requests":"write"}'
# shellcheck disable=SC2016 # ${HEAD_SHA} is workflow text matched by yq, not a shell expansion
expect_eq "auto-merge approves the commit the event is about, after checking it is the PR head" \
  "$("${yq_cmd[@]}" '.jobs[].steps[] | select(.name == "Approve") | .run | (contains("headRefOid") and contains("event=APPROVE -f commit_id=\"${HEAD_SHA}\""))' "${automerge}")" 'true'
# shellcheck disable=SC2016 # the literal workflow text, not a shell expansion
want_merge='gh pr merge "${PR_URL}" --auto --squash --match-head-commit "${HEAD_SHA}"'
expect_eq "auto-merge enables squash auto-merge, which waits for required checks" \
  "$("${yq_cmd[@]}" '.jobs[].steps[] | select(.name == "Enable auto-merge") | .run | trim' "${automerge}")" \
  "${want_merge}"
expect_eq "auto-merge does not check out PR code" \
  "$("${yq_cmd[@]}" '[.jobs[].steps[] | select(.uses == "actions/checkout*")] | length' "${automerge}")" '0'
# The auto-merge checks must notice a weakened workflow, not just pass on a good one.
"${yq_cmd[@]}" '(.jobs.auto-merge.steps[] | select(.name == "Approve")).if |= sub(" && github.triggering_actor == .dependabot\\[bot\\].", "")' \
  "${automerge}" >"${mutated}"
if [[ "$(automerge_guards "${mutated}")" != "${want_guards}" ]]; then
  pass "the auto-merge check flags an approval without the re-run guard"
else
  fail "the auto-merge check flags an approval without the re-run guard"
fi
"${yq_cmd[@]}" '.permissions = {"contents": "write"}' "${automerge}" >"${mutated}"
if [[ "$("${yq_cmd[@]}" '.permissions | to_json(0)' "${mutated}")" != '{}' ]]; then
  pass "the auto-merge check flags workflow-wide write permissions"
else
  fail "the auto-merge check flags workflow-wide write permissions"
fi

# --- removed inputs stay removed (spec AC 12) ---------------------------------
for f in Dockerfile.contrib_datasetexporter_latest otelcol-builder.yaml otelcol-builder.datasetexporter-latest.yaml; do
  if [[ -e "${repo}/${f}" ]]; then fail "${f} is gone" "it exists again"; else pass "${f} is gone"; fi
done
leftovers=$(grep -rnE 'DATASET_GO_SHA|CONTRIB_FORK_SHA|RELEASES_SHA|otelcol-builder' \
  "${dockerfile}" "${repo}/Makefile" "${repo}/.github" "${repo}/README.md")
[[ $? -le 1 ]] || leftovers="grep failed"
expect_eq "no references to the removed SHA build args or builder configs" "${leftovers}" ''

echo "${passed} passed, ${failed} failed"
[[ "${failed}" == 0 ]]
