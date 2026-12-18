# Copyright 2026 Rivet contributors
# QuestaSim UVM test runner. Requires a local Questa install with UVM.
# Usage: scripts/sim_questa.sh <test> [lanes] [mode]
# See docs/verification.md for the test list.

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -f scripts/local_paths.sh ]]; then
  # shellcheck disable=SC1091
  source scripts/local_paths.sh
fi

if ! command -v vsim >/dev/null 2>&1; then
  echo "ERROR: vsim not found. Install QuestaSim and set PATH / scripts/local_paths.sh"
  exit 1
fi

TESTNAME="${1:-smoke_gen2_x1}"
LANES="${2:-${RIVET_TB_LANES:-1}}"
MODE="${3:-0}"

# Gen3 tests elaborate a 32-bit pipe and the 128-bit requester.
# Gen4 tests elaborate a 64-bit pipe and the 256-bit requester.
# Everything else is Gen2 with a 16-bit pipe.
GEN=2
PIPE_W=16
GEN_DEFS=()
case "$TESTNAME" in
  *gen4*) GEN=4; PIPE_W=64; GEN_DEFS+=("+define+RIVET_RQ_G4") ;;
  *gen3*) GEN=3; PIPE_W=32; GEN_DEFS+=("+define+RIVET_RQ_WIDE") ;;
esac

UVM_INC=()
if [[ -n "${UVM_HOME:-}" && -d "${UVM_HOME}/src" ]]; then
  UVM_INC+=("+incdir+${UVM_HOME}/src")
fi

echo "Compiling Rivet UVM (test=${TESTNAME} lanes=${LANES} mode=${MODE} gen=${GEN})..."
vlog -sv -work work \
  "+define+RIVET_TB_LANES=${LANES}" \
  "+define+RIVET_TB_MODE=${MODE}" \
  "+define+RIVET_TB_GEN=${GEN}" \
  "+define+RIVET_TB_PIPE_W=${PIPE_W}" \
  ${GEN_DEFS[@]+"${GEN_DEFS[@]}"} \
  +incdir+tb/uvm \
  +incdir+rtl/interfaces \
  +incdir+rtl/pcie_ctrl \
  +incdir+third_party/ref/common_cells/include \
  ${UVM_INC[@]+"${UVM_INC[@]}"} \
  -f tb/uvm/filelist_uvm.f

echo "Running vsim ${TESTNAME}..."
vsim -c work.rivet_tb_top \
  -L mtiUvm \
  -suppress 7061 \
  "+UVM_TESTNAME=${TESTNAME}" \
  -do "run -all; quit -f"
