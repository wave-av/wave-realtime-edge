#!/usr/bin/env bash
# Fixture tests for body-policy.sh.
#
# Deliberately fixture-only: the gate is NEVER proved by writing a real leak into a
# live public PR body, because doing so would publish the exact thing it guards.
#
# The negatives here are the load-bearing half. A leak gate that blocks everything
# is trivially "correct" and useless — it gets disabled within a week. The bare
# cross-reference case below is the one that keeps this gate deployable.
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/body-policy.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# The names the real gate is configured with come from an org variable; the tests
# pin their own so they are hermetic and do not depend on CI configuration. The
# names are DELIBERATELY FICTITIOUS: this file is public and excluded from the
# gate's own scans, so a real private-repo name written here would be committing
# the exact string class the gate exists to keep out of public trees.
export GUARD_PRIVATE_REPOS="fixture-repo-a, fixture-repo-b, fixture-repo-c"

PASS=0; FAIL=0

# expect <exit-code> <name> <body-text>
expect() {
  local want="$1" name="$2" body="$3" out rc
  printf '%s\n' "$body" > "$TMP/body.txt"
  out="$(bash "$SCRIPT" "$TMP/body.txt" 2>&1)"; rc=$?
  if [[ "$rc" == "$want" ]]; then
    PASS=$((PASS+1)); printf '  ok   %s\n' "$name"
  else
    FAIL=$((FAIL+1)); printf '  FAIL %s — want exit %s, got %s\n%s\n' "$name" "$want" "$rc" "$out"
  fi
  # The annotation is world-readable; a hit must never echo the matched text.
  # (`--` so a body that begins with "-", e.g. a markdown bullet, is a pattern.)
  if [[ "$rc" == 1 ]] && printf '%s' "$out" | grep -qF -- "$body"; then
    FAIL=$((FAIL+1)); printf '  FAIL %s — LEAKED the matched text into the annotation\n' "$name"
  fi
}

echo "body-policy fixtures"

# --- must BLOCK ---------------------------------------------------------------
expect 1 'private repo + credential name' \
  'Flip is live: WAVE_VIEWPORT_LEASE_SECRET is bound on fixture-repo-a now.'
expect 1 'private repo + credential name, reverse order' \
  'The MOQ_JOIN_SECRET was added; fixture-repo-b picks it up on deploy.'
# Regression: a \b before the credential name once killed the name-first
# direction for multi-part names — inside EXAMPLE_API_TOKEN the pattern can only
# match API_TOKEN, which sits after `_`, a word character. Note the line carries
# no other operational phrase, so only the credential-name alternative can fire.
expect 1 'private repo + multi-part credential name, name first' \
  'fixture-repo-a reads EXAMPLE_API_TOKEN at startup.'
# Regression: "bound on" once matched inside "inbound on". The window crosses
# lines, so that match used up the repo name on an exempted line and hid the
# credential name on the next one.
expect 1 'an ordinary word on an exempted line does not hide the next line' \
  $'fixture-repo-a inbound on Safari guard:allow docs\nSETTLE_SECRET is set too.'
expect 1 'private repo + secret count' \
  'fixture-repo-a went from 74 secrets to 75 after this change.'
expect 1 'private repo + service binding' \
  'This adds a service binding from the worker to fixture-repo-c for settlement.'
# Regression: the proximity window must CROSS line breaks. The materialize step
# joins title and body with a newline, so a repo name in the TITLE plus the
# wiring detail on the first body line is the single commonest leak shape — a
# line-scoped window scanned it clean.
expect 1 'private repo in the title + credential name on the next line' \
  $'fixture-repo-a: wire the settlement flip\nThis adds SETTLE_SECRET to the deploy.'
expect 1 'adjacent markdown bullets: repo name, then binding detail' \
  $'- touches fixture-repo-b\n- adds a service binding for settlement'
expect 1 'operator home path' \
  'Repro: run it from /Users/someoperator/Documents/notes and it fails.'  # enforce-ignore (fixture)
expect 1 'internal-only marker' \
  'Attaching the internal-only rollout plan for context.'
# Regression: pasted internal material writes its markers in capitals more often
# than not; case must not decide whether the gate sees them.
expect 1 'internal-only marker in CAPITALS' \
  'Attaching the INTERNAL ONLY rollout plan for context.'
expect 1 'do-not-share marker in Title Case' \
  'Please Do Not Share this deck outside the team.'
# Assembled at run time rather than written as a literal: a fixture that LOOKS like
# a live AWS key trips this repo's own pre-commit secret scanners (it did, on the
# first draft). Splitting the prefix keeps the fixture exercising the real regex
# without parking a credential-shaped string in source.
AKID_FIXTURE="AKI""A1234567890ABCDEF"
expect 1 'AWS access key id' \
  "The failing job had ${AKID_FIXTURE} configured."
# Regression: naming the gate on the line must not wave through a pasted
# credential. Discussing the gate is exactly where a real sample lands.
expect 1 'credential on a line that also names the gate still blocks' \
  "public-repo-guard flagged ${AKID_FIXTURE} in the last run, which is correct."
# Regression: the motivating leak shape — a body discussing the gate WHILE
# repeating the private repo + wiring detail — must still block; gate
# discussion earns no exemption.
expect 1 'gate discussion that repeats the leak shape still blocks' \
  'public-repo-guard blocked fixture-repo-a for naming SETTLE_SECRET in the diff.'
expect 1 'internal tailscale IP' \
  'It resolves to 100.71.4.19 from inside the fleet.'
# Regression: naming the gate must not exempt infrastructure identifiers
# either — it does not un-publish the address, id, or path sitting on the
# same line.
expect 1 'internal IP on a line that also names the gate still blocks' \
  'public-repo-guard flagged 100.71.4.19 in the run, which is correct.'
CFID_FIXTURE="0123456789abcdef""0123456789abcdef"
expect 1 'account id on a line that also names the gate still blocks' \
  "content-policy blocked account_id = ${CFID_FIXTURE} last week."
expect 1 'operator path on a line that also names the gate still blocks' \
  'body-policy flagged /Users/someoperator/notes/ as a path.'  # enforce-ignore (fixture)
expect 1 'unquoted marker next to a security doc mention still blocks' \
  'The SECURITY.md note says the internal-only plan is attached.'

# --- must PASS (precision — these keep the gate deployable) -------------------
expect 0 'bare private-repo cross-reference' \
  'This is the companion change to fixture-repo-b#260; merge that one first.'
expect 0 'two private repos, no operational detail' \
  'Both fixture-repo-a and fixture-repo-b will need a follow-up for this.'
# Regression: (?i) on the composed pattern must not leak into the SCREAMING_CASE
# credential-name alternative — lowercase prose like "api_key" is not a NAME, and
# blocking it would fire on exactly the bare cross-reference shape kept silent above.
expect 0 'lowercase api_key near a private repo is prose, not a credential NAME' \
  'Companion to fixture-repo-b#260 — it also updates the api_key handling.'
expect 0 'lowercase auth_token near a private repo is prose' \
  'See fixture-repo-a; the client now reads the auth_token from a cookie.'
expect 0 'credential NAME with no private repo nearby' \
  'The handler now reads SOME_API_TOKEN from the environment instead of a literal.'
expect 0 'a wiring phrase inside a longer word is ordinary prose' \
  $'Companion to fixture-repo-a#12.\n\nFixes audio inbound on Safari.'
# The cross-line window is still a WINDOW: a bare cross-reference in one
# paragraph and an unrelated credential name well beyond ~140 characters later
# must stay silent, or every multi-paragraph body with both becomes a false
# block and the gate gets switched off.
expect 0 'repo name and credential name far apart across lines stay silent' \
  "$(printf 'Companion to fixture-repo-a#12; merge that first.\n%s\nSeparately, the handler reads SOME_API_TOKEN from the environment.' \
     'The rest of this paragraph is ordinary review prose that just keeps going for long enough to put well over one hundred and forty characters between the two mentions above and below it.')"
expect 0 'public runner path is not an operator path' \
  'CI checks out to /home/runner/work/repo/repo before the scan runs.'  # enforce-ignore (fixture)
# Gate discussion stays deployable through rule PRECISION, not a prose-level
# exemption (there is none): SECRET_TOKEN is a credential NAME, but with no
# private repo within reach of it, private-repo-ops stays silent.
expect 0 'talking about the control' \
  'body-policy blocks a private repo named next to a SECRET_TOKEN; that is intended.'
expect 0 'explicit guard:allow with a reason' \
  'Example for the docs: fixture-repo-a holds EXAMPLE_SECRET — guard:allow documented-example'
expect 0 'ordinary clean body' \
  'Bumps the draft revision and regenerates the fixtures. No behaviour change.'
# Regression: the first CI run of this job failed on its own PR, because a review
# bot edited the body to summarize the change and quoted the marker verbatim.
expect 0 'marker MENTIONED in straight quotes is a description' \
  'Blocks infra identifiers and markers (account_id, home paths, "internal-only" text).'
expect 0 'marker MENTIONED in a code span' \
  'The rule matches `internal-only` and `for internal use` in body text.'
expect 0 'marker MENTIONED in smart quotes' \
  'Blocks operator home paths and “internal-only” text.'
expect 0 'capitalised marker MENTIONED in quotes is still a description' \
  'The gate now also catches "INTERNAL ONLY" and similar capitalised markers.'
# Regression: the QUOTE lookarounds alone must keep gate discussion deployable
# — internal-marker has no other false-positive protection.
expect 0 'quoted marker on a line that names the gate still passes' \
  'public-repo-guard treats "internal-only" as a self-identifying marker.'
expect 1 'marker USED unquoted still blocks' \
  'Attaching the internal-only rollout plan; do not share outside the team.'

# --- fail closed --------------------------------------------------------------
# Invoked directly, not through expect(): expect() always materializes a file, so
# it cannot reach these paths. A gate that returns "OK" when it was handed nothing
# to scan is the failure mode this whole file exists to prevent.
for case in "no argument at all::" "nonexistent path::$TMP/does-not-exist.txt"; do
  name="${case%%::*}"; arg="${case##*::}"
  if [[ -n "$arg" ]]; then bash "$SCRIPT" "$arg" >/dev/null 2>&1; else bash "$SCRIPT" >/dev/null 2>&1; fi
  rc=$?
  if [[ "$rc" == 2 ]]; then
    PASS=$((PASS+1)); printf '  ok   %s → exit 2 (fails closed)\n' "$name"
  else
    FAIL=$((FAIL+1)); printf '  FAIL %s — want exit 2, got %s\n' "$name" "$rc"
  fi
done

# --- unset GUARD_PRIVATE_REPOS is a LOUD skip, never a silent pass ------------
# The proximity rule cannot run without the injected names, and that is
# tolerated (local runs, repos without the variable) — but it must announce
# itself with a ::warning annotation. A silent skip would be the one fail-open
# path in a script that otherwise fails closed on every unscanned input.
printf '%s\n' 'WAVE_VIEWPORT_LEASE_SECRET is bound on fixture-repo-a now.' > "$TMP/body.txt"
out="$(env -u GUARD_PRIVATE_REPOS bash "$SCRIPT" "$TMP/body.txt" 2>&1)"; rc=$?
if [[ "$rc" == 0 && "$out" == *'::warning'* && "$out" == *'GUARD_PRIVATE_REPOS is not set'* ]]; then
  PASS=$((PASS+1)); printf '  ok   unset GUARD_PRIVATE_REPOS → exit 0 with a ::warning (loud skip)\n'
else
  FAIL=$((FAIL+1)); printf '  FAIL unset GUARD_PRIVATE_REPOS — want exit 0 + ::warning, got exit %s\n%s\n' "$rc" "$out"
fi

# --- newline-separated GUARD_PRIVATE_REPOS must not truncate -------------------
# GitHub Actions variables accept multi-line values, so one-name-per-line is a
# legitimate way to configure the list. Regression: a plain `read -a` consumes a
# single LINE, silently dropping every name after the first — a body naming a
# dropped repo alongside wiring detail scanned clean and reported "body policy OK".
printf '%s\n' 'SETTLE_SECRET is bound on fixture-repo-e now.' > "$TMP/body.txt"
out="$(GUARD_PRIVATE_REPOS=$'fixture-repo-d\nfixture-repo-e\nfixture-repo-f' bash "$SCRIPT" "$TMP/body.txt" 2>&1)"; rc=$?
if [[ "$rc" == 1 ]]; then
  PASS=$((PASS+1)); printf '  ok   newline-separated GUARD_PRIVATE_REPOS scans names after the first line\n'
else
  FAIL=$((FAIL+1)); printf '  FAIL newline-separated GUARD_PRIVATE_REPOS — want exit 1, got %s\n%s\n' "$rc" "$out"
fi

echo "  ---"
if (( FAIL > 0 )); then
  echo "  $PASS passed, $FAIL FAILED"; exit 1
fi
echo "  $PASS passed, 0 failed"
