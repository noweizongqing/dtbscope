#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 韦宗庆

# Regenerates the checked-in device tree fixtures from their sources.
#
# Fixtures are compiled once and committed so that `moon test` runs without
# dtc. This script exists so that the committed bytes can be reproduced: CI
# runs it with --check and fails if the result differs from what is in the
# tree, which catches a fixture edited by hand or a dtc version change.
#
# The bytes are written by this project's own compiler, not by dtc. dtc is
# still required, but only as the second opinion: after the fixtures are
# reproduced it compiles every source too and the two outputs must match
# exactly. Generating with dtc would have made the fixtures reproducible
# without ever exercising the code they are meant to pin.
#
# Three kinds of source are handled, told apart by what the file contains
# rather than by its name, so that renaming one does not silently change how it
# is compiled:
#
#   /plugin/   a source of patches; needs --plugin so its own labels are
#              exported and its output is named .dtbo
#   labels     a base tree something overlays onto; needs -@ so __symbols__
#              exists, or no overlay can resolve against it
#   plain      everything else; no -@, because adding it writes a __symbols__
#              node neither tool would otherwise emit and the comparison fails

compile() { moon run cmd/main -- "$@"; }

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixtures="$here/../internal/fixtures"
mode="${1:-write}"

if ! command -v dtc >/dev/null 2>&1; then
  echo "dtc not found. Install it with: brew install dtc" >&2
  exit 1
fi

# Files that need -@ but are not plugins: their labels have to be exported for
# an overlay to refer to them.
base_trees="overlay-base overlay-labels"

compiled=0
failed=0

# `*.dts` already covers the `.pre.dts` files — a preprocessed source still
# ends in `.dts`. Listing both globs compiled the RealView fixture twice, which
# went unnoticed because the second pass compares and writes the same path.
for src in "$fixtures"/*.dts; do
  [ -e "$src" ] || continue
  # `.expected.dts` files are dtc's own output, checked in so the emitter test
  # can compare against it. Compiling them would produce a fixture nothing
  # reads.
  case "$src" in *.expected.dts) continue ;; esac
  base="${src%.pre.dts}"
  base="${base%.dts}"
  stem="$(basename "$base")"

  flags=()
  ext="dtb"
  if grep -q '^[[:space:]]*/plugin/' "$src"; then
    flags+=("-@")
    ext="dtbo"
  elif printf '%s\n' $base_trees | grep -qx "$stem"; then
    flags+=("-@")
  fi

  out="$base.$ext"
  tmp="$(mktemp)"
  ref="$(mktemp)"

  # What this project is given: --plugin for a plugin, -@ for the base trees
  # (dtc spells both of those -@).
  mine_flags=()
  if [ "$ext" = "dtbo" ]; then
    mine_flags+=("--plugin")
  elif [ ${#flags[@]} -ne 0 ]; then
    mine_flags+=("-@")
  fi

  ok=0
  compile "$src" ${mine_flags[@]+"${mine_flags[@]}"} -o "$tmp" || ok=1
  if [ "$ok" -ne 0 ]; then
    echo "dtbscope rejected $src" >&2
    failed=1
    rm -f "$tmp" "$ref"
    continue
  fi

  # The second opinion: dtc on the same source, with its own spelling.
  ok=0
  if [ ${#flags[@]} -eq 0 ]; then
    dtc -q -I dts -O dtb -o "$ref" "$src" 2>/dev/null || ok=1
  else
    dtc -q "${flags[@]}" -I dts -O dtb -o "$ref" "$src" 2>/dev/null || ok=1
  fi
  if [ "$ok" -ne 0 ]; then
    echo "dtc rejected $src" >&2
    failed=1
    rm -f "$tmp" "$ref"
    continue
  fi
  if ! cmp -s "$tmp" "$ref"; then
    echo "dtbscope and dtc disagree on $src" >&2
    failed=1
    rm -f "$tmp" "$ref"
    continue
  fi

  compiled=$((compiled + 1))
  if [ "$mode" = "--check" ]; then
    if ! cmp -s "$tmp" "$out"; then
      echo "fixture out of date: $out" >&2
      echo "run tools/gen-fixtures.sh to regenerate" >&2
      failed=1
    fi
  else
    mv "$tmp" "$out"
  fi
  rm -f "$tmp" "$ref"
done

echo "$compiled fixture(s) reproduced; dtc $(dtc --version | sed 's/Version: //') agrees on all of them"
exit "$failed"