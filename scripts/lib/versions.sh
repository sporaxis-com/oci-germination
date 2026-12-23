#!/usr/bin/env bash
# versions.sh — export the canonical component versions from versions.yaml,
# the SINGLE SOURCE OF TRUTH, so smoke scripts assert against it instead of
# hardcoding their own pins (which drift). Source this, then default each
# EXPECTED_* from the matching OCIGER_* export (env overrides still win):
#
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/versions.sh"
#   EXPECTED_PGRDF_VERSION="${PGRDF_EXPECTED_VERSION:-$OCIGER_PGRDF_VERSION}"
#
# Mirrors check-versions.sh's val() parser (portable BSD/macOS grep + sed, no
# yaml lib). FROZEN bundles (e.g. pg17-pgrdf-pgck-static-cklib) deliberately
# pin OLD versions and MUST NOT source this — they keep their own literals.
_ver_file="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/versions.yaml"
_ver_val() {
  grep -E "^[[:space:]]*$1:[[:space:]]" "$_ver_file" | head -1 | sed -E 's/^[^"]*"([^"]+)".*/\1/'
}
OCIGER_PGRDF_VERSION="$(_ver_val pgrdf)"
OCIGER_PGCK_VERSION="$(_ver_val pgck)"
OCIGER_PGCK_NATIVE="$(_ver_val pgck_native)"
OCIGER_CKLIB_VERSION="$(_ver_val cklib)"
OCIGER_NATS_VERSION="$(_ver_val nats)"
# The pgRDF console (bundle-pg18-pgrdf-console). The smoke compares the version
# with what the running console reports about itself; the digest is the index
# digest of the console's published image, the half of the pin the build uses.
OCIGER_PGRDF_CONSOLE_VERSION="$(_ver_val pgrdf_console)"
# `|| true`: the digest key exists only once a console release is pinned. A
# caller running under `set -eo pipefail` must get an empty value it can name
# in an error, not a silent exit from the lookup.
OCIGER_PGRDF_CONSOLE_DIGEST="$(_ver_val pgrdf_console_digest || true)"
# pgRDF as bundle-pg18-pgrdf-console carries it: the value versions.yaml
# declares under `ahead:` while that bundle is ahead of the canonical pin, else
# the canonical pin. Mirrors check-versions.sh's ahead_val().
_ver_ahead() {
  awk -v b="$1" -v k="$2" '
    /^ahead:/ { f = 1; next }
    f && /^[a-zA-Z]/ { f = 0 }
    f && /^  [a-zA-Z0-9]/ { cur = $1; sub(/:.*$/, "", cur); next }
    f && cur == b && $1 == k ":" { if (match($0, /"[^"]+"/)) print substr($0, RSTART + 1, RLENGTH - 2); exit }
  ' "$_ver_file"
}
OCIGER_PG18_PGRDF_CONSOLE_PGRDF_VERSION="$(_ver_ahead pg18-pgrdf-console carries_pgrdf)"
: "${OCIGER_PG18_PGRDF_CONSOLE_PGRDF_VERSION:=$OCIGER_PGRDF_VERSION}"
# The postgres pin is "<major>.<minor>-<distro>" (e.g. 18.7-trixie). The minor is
# load-bearing since pgRDF 0.6.41 (it does not load below 18.7), so the smokes
# compare the RUNNING server's version against it — a pin nothing consults is
# decorative, and the floating 18-trixie moved from 18.6 to 18.7 under an
# unchanged pin.
OCIGER_POSTGRES_IMAGE_TAG="$(_ver_val postgres)"
OCIGER_POSTGRES_SERVER_VERSION="${OCIGER_POSTGRES_IMAGE_TAG%%-*}"
# Ontology module byte-digests (versions.yaml `modules:`) — what the pgck
# artifact ships at /ontology/v3.11/, what init.sql's Adoptions seal, and what
# the ck-allinone smoke pin-ledger gate compares against the sealed rows.
OCIGER_WAVE_SHA256="$(_ver_val wave_sha256)"
OCIGER_LEXICON_SHA256="$(_ver_val lexicon_sha256)"
OCIGER_CORE_SHA256="$(_ver_val core_sha256)"
OCIGER_RECON_SHA256="$(_ver_val recon_sha256)"
# v3.12 FINAL tree (pgck 0.4.82+). No lexicon module in v3.12.
OCIGER_V312_CORE_SHA256="$(_ver_val v312_core_sha256)"
OCIGER_V312_WAVE_SHA256="$(_ver_val v312_wave_sha256)"
OCIGER_V312_RECON_SHA256="$(_ver_val v312_recon_sha256)"
export OCIGER_PGRDF_VERSION OCIGER_PGCK_VERSION OCIGER_PGCK_NATIVE OCIGER_CKLIB_VERSION OCIGER_NATS_VERSION \
  OCIGER_PGRDF_CONSOLE_VERSION OCIGER_PGRDF_CONSOLE_DIGEST OCIGER_PG18_PGRDF_CONSOLE_PGRDF_VERSION \
  OCIGER_POSTGRES_IMAGE_TAG OCIGER_POSTGRES_SERVER_VERSION \
  OCIGER_WAVE_SHA256 OCIGER_LEXICON_SHA256 OCIGER_CORE_SHA256 OCIGER_RECON_SHA256 \
  OCIGER_V312_CORE_SHA256 OCIGER_V312_WAVE_SHA256 OCIGER_V312_RECON_SHA256
