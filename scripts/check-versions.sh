#!/usr/bin/env bash
# check-versions.sh — drift gate against versions.yaml (the single source of truth).
#
# Scans every bundle Dockerfile for its pgRDF / pgCK / cklib / pgRDF-console
# pin and reports whether it matches the canonical version in versions.yaml.
# Exits non-zero if any non-frozen bundle drifts — wire it into CI so the
# matrix can never silently rot again.
#
# Usage:  scripts/check-versions.sh            # report + gate
#         scripts/check-versions.sh --report   # report only, always exit 0
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

REPORT_ONLY=0
[ "${1:-}" = "--report" ] && REPORT_ONLY=1

# Minimal YAML reads (no yaml lib): pull the first quoted value off the line
# whose key matches. Portable on BSD/macOS grep + sed (no \s).
val() { grep -E "^[[:space:]]*$1:[[:space:]]" versions.yaml | head -1 | sed -E 's/^[^"]*"([^"]+)".*/\1/'; }

# Read a nested `version:` out of a bundle.yaml — the block key ($2) sits alone
# on its line (`  pgck:`) with `version:` a line or two under it.
#
# Why this exists: until 2026-08-16 this gate read ONLY Dockerfiles, so every
# pin in bundle.yaml was unchecked by anything. bundle-pg18-pgrdf-pgck-nats-micro
# declared pg_major 17, postgres:17-bookworm, pgrdf 0.6.19 and pgck 0.4.20 for a
# pg18/trixie build shipping 0.6.31/0.4.71 — and this script printed `ok`. A pin
# that nothing compares is decoration; comparing it is what makes it a pin.
yaml_ver() {
  grep -A4 -E "^[[:space:]]+$2:[[:space:]]*$" "$1" 2>/dev/null \
    | grep -m1 -E '^[[:space:]]*version:' \
    | sed -E 's/.*version:[[:space:]]*"?([^"#]+)"?.*/\1/' | tr -d ' '
}

WANT_PGRDF="$(val pgrdf)"
WANT_PGCK="$(val pgck)"
WANT_CKLIB="$(val cklib)"
# The pgRDF console is consumed as an IMAGE and pinned twice: a tag for the
# reader and an index digest for the build. Both halves are compared below.
WANT_CONSOLE="$(val pgrdf_console)"
WANT_CONSOLE_DIGEST="$(val pgrdf_console_digest)"

# `ahead:` — a bundle declared AHEAD of a canonical pin, with the exact version
# it carries (versions.yaml explains each entry). It is the opposite of
# `frozen:` and it is never a skip: the bundle is compared with the value
# written there. The entry fails this gate the moment the canonical pin reaches
# it (delete it then), when it is not newer than the canonical pin, or when it
# names a bundle that does not exist — so it cannot outlive its reason.
ahead_val() {
  awk -v b="$1" -v k="$2" '
    /^ahead:/ { f = 1; next }
    f && /^[a-zA-Z]/ { f = 0 }
    f && /^  [a-zA-Z0-9]/ { cur = $1; sub(/:.*$/, "", cur); next }
    f && cur == b && $1 == k ":" { if (match($0, /"[^"]+"/)) print substr($0, RSTART + 1, RLENGTH - 2); exit }
  ' versions.yaml
}
ahead_bundles=$(awk '/^ahead:/{f=1;next} f&&/^[a-zA-Z]/{f=0} f&&/^  [a-zA-Z0-9]/{gsub(/:.*/,"");gsub(/ /,"");print}' versions.yaml)
# True when $1 is a strictly newer version than $2.
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]; }

# Frozen bundles (skip drift-failure): everything indented under `frozen:`.
frozen_list=$(awk '/^frozen:/{f=1;next} f&&/^[a-zA-Z]/{f=0} f&&/^  [a-zA-Z]/{gsub(/:.*/,"");gsub(/ /,"");print}' versions.yaml)
is_frozen() { echo "$frozen_list" | grep -qx "$1"; }

echo "── canonical (versions.yaml): pgrdf=$WANT_PGRDF pgck=$WANT_PGCK cklib=$WANT_CKLIB console=${WANT_CONSOLE:-—} ──"
printf '%-40s %-12s %-12s %-10s %-10s %-12s %s\n' "bundle" "pgrdf" "pgck" "cklib" "console" "bundle.yaml" "status"
printf '%-40s %-12s %-12s %-10s %-10s %-12s %s\n' "──────" "─────" "────" "─────" "───────" "───────────" "──────"

# ── PROSE GATE ───────────────────────────────────────────────────────────────
# A bundle.yaml `description` is PUBLISHED — version_composition.py and
# render-latest-md.py read this file to build the composition table in
# LATEST.md — but nothing ever compared it, so it rotted: ck-allinone's spent
# ~85 pgCK releases advertising pgRDF 0.6.20 / pgCK 0.4.24 / cklib 1.5.5 while
# the structured fields beside it were current, because THOSE are gated.
#
# The fix is not to compare the prose (a description is not a manifest) but to
# forbid version numbers in it: a claim that cannot be made cannot go stale.
# Structured `version:` keys carry versions; the description carries meaning.
prose=0
prose_details=""
for df in bundles/*/bundle.yaml; do
  bundle=$(basename "$(dirname "$df")" | sed 's/^bundle-//')
  desc=$(grep -m1 '^description:' "$df" 2>/dev/null | sed 's/^description: *//')
  [ -n "$desc" ] || continue
  # A frozen bundle's prose is stale ON PURPOSE, exactly like its pins: it
  # describes the artifact that was actually cut. Reporting it as a risk would
  # train the reader to ignore this section.
  is_frozen "$bundle" && continue
  bad=$(printf '%s' "$desc" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+|v3\.[0-9]+|0\.[46]\.[0-9]+' | sort -u | tr '\n' ' ')
  if [ -n "$bad" ]; then
    prose=1
    prose_details="${prose_details}    ${bundle}: description carries version string(s): ${bad}— move them to the extensions:/components: blocks, which are gated\n"
  fi
done

drift=0
details=""
# EVERY bundle dir carrying a Dockerfile — not just `bundle-*`. The old glob
# silently skipped core-pg17{,-micro,-nats,-nats-micro}: four bundles that are
# in scripts/cut-plan.sh's wave and absent from `frozen:`, so they were neither
# checked nor excused. A gate whose coverage is a filename prefix is one rename
# away from lying.
for df in bundles/*/Dockerfile; do
  [ -f "$df" ] || continue
  dir=$(dirname "$df")
  bundle=$(basename "$dir" | sed 's/^bundle-//')
  got_pgrdf=$(grep -oE 'pgrdf-bundle:[0-9.]+' "$df" | head -1 | cut -d: -f2)
  got_pgck=$(grep -oE 'pgck:[0-9.]+' "$df" | head -1 | cut -d: -f2)
  got_cklib=$(grep -oE 'ck-lib-js:[0-9.]+' "$df" | head -1 | cut -d: -f2)

  mismatch=0

  # A Dockerfile may name pgRDF's bundle more than once (one reference per
  # architecture). The column above shows the first; they must all agree, or
  # the gate would be reading one architecture and building two.
  pgrdf_versions=$(grep -oE 'pgrdf-bundle:[0-9]+\.[0-9]+\.[0-9]+' "$df" | sort -u | wc -l | tr -d ' ')
  if [ "$pgrdf_versions" -gt 1 ]; then
    mismatch=1
    details="${details}    ${bundle}: Dockerfile names ${pgrdf_versions} different pgrdf-bundle versions\n"
  fi

  # pgRDF as THIS bundle is held to it: the canonical pin, unless versions.yaml
  # declares the bundle ahead of it (see ahead_val above).
  want_pgrdf="$WANT_PGRDF"
  ahead_note=""
  ahead_pgrdf="$(ahead_val "$bundle" carries_pgrdf)"
  if [ -n "$ahead_pgrdf" ]; then
    if [ "$ahead_pgrdf" = "$WANT_PGRDF" ]; then
      mismatch=1
      details="${details}    ${bundle}: versions.yaml \`ahead:\` still lists pgrdf ${ahead_pgrdf}, which IS the canonical pin now — delete the entry\n"
    elif ! newer "$ahead_pgrdf" "$WANT_PGRDF"; then
      mismatch=1
      details="${details}    ${bundle}: versions.yaml \`ahead:\` lists pgrdf ${ahead_pgrdf}, which is OLDER than the canonical ${WANT_PGRDF} — \`ahead:\` is for a newer version only\n"
    else
      want_pgrdf="$ahead_pgrdf"
      ahead_note=" (ahead: pgrdf ${ahead_pgrdf} > canonical ${WANT_PGRDF})"
      [ -n "$got_pgrdf" ] || { mismatch=1; details="${details}    ${bundle}: declared ahead on pgrdf, but its Dockerfile pins no pgrdf-bundle\n"; }
    fi
  fi

  # The console: a bundle whose Dockerfile consumes it MUST pin
  # ghcr.io/styk-tv/pgrdf-console:<version>@sha256:<index digest>, and both
  # halves must equal versions.yaml. No escape hatch: a console consumed by a
  # bare tag, or with no default at all, is a pin nothing can compare.
  got_console=""
  if grep -qE 'pgrdf-console|PGRDF_CONSOLE_IMAGE' "$df"; then
    console_ref=$(grep -oE 'ghcr\.io/styk-tv/pgrdf-console:[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}' "$df" | head -1)
    if [ -z "$console_ref" ]; then
      got_console="UNPINNED"
      mismatch=1
      details="${details}    ${bundle}: Dockerfile consumes the pgRDF console but pins no ghcr.io/styk-tv/pgrdf-console:<version>@sha256:<digest>\n"
    else
      got_console="${console_ref#*pgrdf-console:}"; got_console="${got_console%%@*}"
      got_console_digest="${console_ref##*@}"
      if [ "$got_console" != "$WANT_CONSOLE" ]; then
        mismatch=1
        details="${details}    ${bundle}: Dockerfile pins console ${got_console}, versions.yaml says ${WANT_CONSOLE:-<nothing>}\n"
      fi
      if [ -z "$WANT_CONSOLE_DIGEST" ] || [ "$got_console_digest" != "$WANT_CONSOLE_DIGEST" ]; then
        mismatch=1
        details="${details}    ${bundle}: Dockerfile pins console digest ${got_console_digest}, versions.yaml pgrdf_console_digest says ${WANT_CONSOLE_DIGEST:-<nothing>}\n"
      fi
    fi
  fi

  # The declared half — what bundle.yaml SAYS this bundle contains.
  yml="$dir/bundle.yaml"
  ymismatch=0
  ystatus="—"
  if [ -f "$yml" ]; then
    y_pgrdf=$(yaml_ver "$yml" pgrdf)
    y_pgck=$(yaml_ver "$yml" pgck)
    y_cklib=$(yaml_ver "$yml" cklib)
    y_console=$(yaml_ver "$yml" pgrdf-console)
    if [ -n "$got_console" ] && [ -z "$y_console" ]; then
      ymismatch=1
      details="${details}    ${bundle}: Dockerfile consumes the pgRDF console but bundle.yaml declares no components.pgrdf-console.version\n"
    fi
    for pair in "pgrdf:$y_pgrdf:$want_pgrdf" "pgck:$y_pgck:$WANT_PGCK" "cklib:$y_cklib:$WANT_CKLIB" "pgrdf-console:$y_console:$WANT_CONSOLE"; do
      n="${pair%%:*}"; rest="${pair#*:}"; got="${rest%%:*}"; want="${rest##*:}"
      if [ -n "$got" ] && [ "$got" != "$want" ]; then
        ymismatch=1
        details="${details}    ${bundle}: bundle.yaml declares ${n} ${got}, versions.yaml says ${want}\n"
      fi
    done
    [ "$ymismatch" = 1 ] && ystatus="DRIFT" || ystatus="ok"
  fi

  status="ok${ahead_note}"
  [ -n "$got_pgrdf" ] && [ "$got_pgrdf" != "$want_pgrdf" ] && mismatch=1
  [ -n "$got_pgck" ]  && [ "$got_pgck"  != "$WANT_PGCK"  ] && mismatch=1
  [ -n "$got_cklib" ] && [ "$got_cklib" != "$WANT_CKLIB" ] && mismatch=1
  [ "$ymismatch" = 1 ] && mismatch=1

  if is_frozen "$bundle"; then
    status="frozen"
  elif [ "$mismatch" = 1 ]; then
    status="DRIFT"
    drift=$((drift+1))
  fi
  printf '%-40s %-12s %-12s %-10s %-10s %-12s %s\n' \
    "$bundle" "${got_pgrdf:-—}" "${got_pgck:-—}" "${got_cklib:-—}" "${got_console:-—}" "$ystatus" "$status"
done

# An `ahead:` entry that names no bundle would be compared with nothing.
for b in $ahead_bundles; do
  if [ ! -f "bundles/bundle-$b/Dockerfile" ] && [ ! -f "bundles/$b/Dockerfile" ]; then
    drift=$((drift+1))
    details="${details}    versions.yaml \`ahead:\` names '${b}', which is not a bundle in this repo\n"
  fi
done

if [ -n "$details" ]; then
  echo ""
  echo "  mismatches:"
  printf "%b" "$details"
fi

# Bundles that FROM a derived base (ck-allinone, static-cklib) carry their
# components transitively via the base pin, not a direct pgrdf-bundle:/pgck:
# line — shown as "—" above; their components are whatever the base ships.
echo ""
if [ "$drift" -gt 0 ]; then
  echo "✗ $drift bundle(s) drift from versions.yaml. Bring them to the canonical pins (or add to frozen: with a reason)."
  [ "$REPORT_ONLY" = 1 ] && exit 0
  exit 1
fi
[ "$prose" = 0 ] || { printf "\n  PROSE DRIFT RISK (descriptions are published but ungated):\n"; printf "$prose_details"; echo "✗ version numbers in a bundle.yaml description"; exit 1; }
echo "✓ all non-frozen bundles match versions.yaml; no version strings in any description"
