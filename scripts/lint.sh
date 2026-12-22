#!/usr/bin/env bash
# Copyright 2026 Rivet contributors
# Verilator lint of rivet_pcie_ctrl. Same checks as scripts/lint.ps1.
#
#   scripts/lint.sh [2|3|4]    generation, default 2

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

GEN="${1:-2}"
case "$GEN" in
  2|3|4) ;;
  *) echo "usage: scripts/lint.sh [2|3|4]"; exit 1 ;;
esac

if ! command -v verilator >/dev/null 2>&1; then
  echo "ERROR: verilator not found in PATH"
  exit 1
fi

# Keep this list the same as $Warn in scripts/lint.ps1.
WARN="-Wall -Wno-DECLFILENAME -Wno-UNUSED -Wno-PINCONNECTEMPTY -Wno-UNOPTFLAT -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-BLKSEQ -Wno-SYNCASYNCNET -Wno-TIMESCALEMOD -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY"

# 4 KB TLP slots are 33024 bits. The default replication limit is 8192.
lint() {
  verilator --lint-only --replication-limit 65536 $WARN \
    +incdir+rtl/pcie_ctrl \
    +incdir+third_party/ref/common_cells/include \
    -f rtl/filelist_core.f "$@"
}

lint --top-module rivet_pcie_ctrl
echo "PASS: Verilator lint (controller)"
if [ "$GEN" != 2 ]; then
  lint "tb/lint/rivet_gen${GEN}_lint_top.sv" --top-module "rivet_gen${GEN}_lint_top"
  echo "PASS: Verilator lint (Gen$GEN x4)"
fi
