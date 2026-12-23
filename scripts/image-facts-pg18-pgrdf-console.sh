#!/usr/bin/env bash
# image-facts-pg18-pgrdf-console.sh — the facts about one architecture's image
# that must be THE SAME on every architecture of a release.
#
#   bash scripts/image-facts-pg18-pgrdf-console.sh <rootfs dir>
#
# <rootfs dir> is the image's file system as written by
# `scripts/image-content-manifest.sh <image> --rootfs <dir>`.
#
# Prints three lines, with nothing architecture-specific in them, so the
# release workflow compares the two architectures with a plain `diff`:
#
#   libc                   the C library the image ships (its own release line)
#   extension_glibc_floor  the newest glibc any PostgreSQL extension library needs
#   console_glibc_floor    the newest glibc the console binary needs
#
# Why these: each has differed across architectures in a published bundle of
# this repo before, with the source revision identical on both — an upstream
# built its two architectures on different bases. A revision label cannot show
# that; the bytes can.
set -euo pipefail

ROOTFS="${1:?usage: image-facts-pg18-pgrdf-console.sh <rootfs dir>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="$ROOT/tools/elf-glibc-floor.py"

libc_files=("$ROOTFS"/lib/*-linux-gnu/libc.so.6)
[ -f "${libc_files[0]}" ] || { echo "no libc.so.6 under $ROOTFS/lib/<arch>-linux-gnu/" >&2; exit 1; }
[ "${#libc_files[@]}" = 1 ] || { echo "more than one libc.so.6 under $ROOTFS/lib/" >&2; exit 1; }

libc="$(python3 "$TOOL" --libc-release "${libc_files[0]}")"
ext="$(python3 "$TOOL" "$ROOTFS"/usr/lib/postgresql/18/lib/*.so)"
console="$(python3 "$TOOL" "$ROOTFS/usr/local/bin/pgrdf-console")"
[ -n "$libc" ] && [ -n "$ext" ] && [ -n "$console" ] || { echo "could not read all three facts (libc='$libc' extension='$ext' console='$console')" >&2; exit 1; }

echo "libc=$libc"
echo "extension_glibc_floor=$ext"
echo "console_glibc_floor=$console"
