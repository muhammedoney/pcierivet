# Setting up the verification environment

This guide is for anyone who wants to run Rivet's tests on their own machine, or add new ones. It covers what each part of the environment checks, the tools it needs, how to install them, how to point the scripts at them, and how to check that everything works.

The test plan itself (which test checks which rule) is in [verification.md](verification.md).

## What the environment contains

Rivet is checked at five levels. You do not need all of them: pick the rows that match what you want to do.

| Level | What it checks | Tools | Free to use |
|---|---|---|---|
| Lint | The controller RTL, for each generation | Verilator | Yes |
| Unit benches (`tb/smoke/`, `tb/fpga/`) | One block at a time: CRCs, flow control, replay, TL blocks | Verilator | Yes |
| openPCIE_BFM cross-check (`tb/openpcie/`) | The Gen2 x4 Endpoint against an independent root-complex model and its rule checker | Verilator, gcc, make, git | Yes |
| UVM regression (`tb/uvm/`) | The whole controller: link training, data link layer, TLPs, faults, all generations and port modes | Siemens Questa with UVM | No (Questa license) |
| AMD reference runs (`tb/bfm/`) and gate-level runs | Rivet with the AMD PG239 PHY against the AMD PG213 Root Port model; post-synthesis and post-route netlists | Questa, Vivado 2024.2 | No (Questa and Vivado licenses) |

**With free tools only**, you can lint, run every unit bench, and run the openPCIE_BFM cross-check. The UVM regression needs Questa: the bench uses UVM features that open-source simulators do not support yet.

## What has been tested

The scripts are developed and run on this setup:

| Item | Version |
|---|---|
| Host | Windows 11 with Windows PowerShell 5.1 |
| Linux side | WSL 2, Ubuntu 22.04 (gcc 11.4, make 4.3, git 2.34, Python 3.10) |
| Verilator | 5.050, built from source inside WSL |
| Questa | 2024.1 (Windows), with its built-in UVM 1.1d |
| Vivado | 2024.2 (Windows), only for the AMD and gate-level runs |

A Linux machine works for the Verilator levels and for single Questa tests (`scripts/sim_questa.sh`). The batch runners (`run_regr.ps1` and the `sim_*.ps1` unit-bench scripts) are PowerShell scripts and are only tested on Windows.

## 1. Get the source

The CDC FIFOs come from git submodules, so clone with `--recursive`:

```sh
git clone --recursive https://github.com/muhammedoney/rivet.git
cd rivet
```

If you already cloned without it:

```sh
git submodule update --init --recursive
```

## 2. Install the tools

### Verilator (all levels except UVM)

Rivet needs Verilator 5 (`--binary` and the 4 KB TLP slot widths). Ubuntu 22.04's packaged Verilator is 4.x and too old, so build it from source.

On **Windows**, do this inside WSL. If you do not have WSL yet, run this in PowerShell as administrator and restart:

```powershell
wsl --install -d Ubuntu-22.04
```

Then, in the Ubuntu shell (or on a Linux machine):

```sh
sudo apt-get update
sudo apt-get install -y git make autoconf g++ flex bison help2man perl python3 \
                        libfl2 libfl-dev zlib1g zlib1g-dev ccache patch
git clone https://github.com/verilator/verilator.git
cd verilator
git checkout v5.050
autoconf
./configure
make -j"$(nproc)"
sudo make install
verilator --version        # Verilator 5.050 ...
```

On Windows, the PowerShell scripts look for `verilator` on the Windows `PATH` first. If it is not there, they run it inside WSL. So a Verilator inside WSL is all you need.

### Questa (UVM regression)

Install Siemens Questa (2024.1 is tested) and its license. Rivet uses Questa's precompiled UVM library (`mtiUvm`), so you do not need to compile UVM yourself.

### Vivado (AMD reference and gate-level runs only)

Install Vivado 2024.2 with support for Virtex UltraScale+ devices. These runs also need the AMD example designs and simulation libraries, which are AMD's material and are never committed here. [tb/bfm/README.md](../tb/bfm/README.md) and [tb/bfm/pg239_phy/README.md](../tb/bfm/pg239_phy/README.md) describe how to generate them.

## 3. Tell the scripts where your tools are

Tool locations go in a local file that git ignores. Start from the example for your shell:

```powershell
Copy-Item scripts\local_paths.example.ps1 scripts\local_paths.ps1     # Windows
```

```sh
cp scripts/local_paths.example.sh scripts/local_paths.sh               # Linux
```

Then remove the `#` in front of the lines you need and change the paths. The scripts load this file themselves. These are the variables they read:

| Variable | Needed for | Example |
|---|---|---|
| `QUESTA_HOME`, and its `win64` (Windows) or `bin` (Linux) folder on `PATH` | Every Questa run | `C:\questasim64_2024.1` |
| `UVM_HOME` | Optional: Questa's UVM sources, for the include path | `$env:QUESTA_HOME\verilog_src\uvm-1.1d` |
| Your Questa license variable (for example `SALT_LICENSE_SERVER`, `MGLS_LICENSE_FILE` or `LM_LICENSE_FILE`) | Every Questa run, unless already set system-wide | a license file or `port@server` |
| `XILINX_VIVADO` | AMD reference and gate-level runs | `C:\Xilinx\Vivado\2024.2` |
| `RIVET_PG213_EX`, `RIVET_PG239_EX` | AMD reference runs: the example design trees | `third_party\xilinx_ip\...` (the default) |
| `RIVET_QUESTA_SIMLIB` | AMD reference runs: Vivado's simulation libraries compiled for Questa | the `compile_simlib\questa` folder |
| `RIVET_PG213_EX_SRC`, `RIVET_PG239_EX_SRC` | `scripts\sync_xilinx_examples.ps1`: where Vivado generated the examples | `$HOME\vivado\pcie_phy_0_ex` |

Verilator needs no variable: it only has to be on the `PATH` (Windows or WSL).

## 4. Check the setup

Run these from the repository root, in this order. Each one prints a `PASS` line when it works.

**Lint** (Verilator):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\lint.ps1 -Gen 2      # also -Gen 3 and -Gen 4
```

```sh
scripts/lint.sh 2                # Linux; also 3 and 4
```

Expected: `PASS: Verilator lint (controller)`.

**One unit bench** (Verilator):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\sim_tl_cfg.ps1
```

Expected: `PASS: tl_cfg_tb`.

**One UVM test** (Questa):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\regr\run_regr.ps1 -Test ltssm_l0_gen2_x4
```

```sh
scripts/sim_questa.sh ltssm_l0_gen2_x4 4      # Linux: test name, lanes, optional mode
```

Expected from `run_regr.ps1`: `RESULT PASS ... ltssm_l0_gen2_x4` and `SUMMARY pass=1 fail=0`. From `sim_questa.sh`: a UVM report summary whose `UVM_ERROR` and `UVM_FATAL` counts are both 0. The first run compiles the bench and takes a few minutes; later `run_regr.ps1` runs reuse the compiled library.

**The openPCIE_BFM cross-check** (Verilator, in WSL or Linux):

```sh
bash scripts/sim_openpcie_bfm.sh --pipe-scramble RUN_US=12000
```

The first run clones the BFM from GitHub at a pinned commit into `build/openpcie_bfm/` and builds it, so it needs network access. Expected, at the end: `Checker: profile full: 114 rules, 0 violations` and `RC MODEL RESULT: PASS`.

## 5. Everyday use

### The UVM regression

```powershell
powershell -ExecutionPolicy Bypass -File scripts\regr\run_regr.ps1               # all 115 default tests
powershell -ExecutionPolicy Bypass -File scripts\regr\run_regr.ps1 -List         # print the test list
powershell -ExecutionPolicy Bypass -File scripts\regr\run_regr.ps1 -Test recovery    # names containing "recovery"
powershell -ExecutionPolicy Bypass -File scripts\regr\run_regr.ps1 -Gen 3 -Mode 1    # Gen3 Root Complex only
powershell -ExecutionPolicy Bypass -File scripts\regr\run_regr.ps1 -Group g4ep       # a named group
powershell -ExecutionPolicy Bypass -File scripts\regr\run_regr.ps1 -Perf             # add the throughput tests
powershell -ExecutionPolicy Bypass -File scripts\regr\run_regr.ps1 -Force            # recompile everything
```

Modes are 0 = Endpoint, 1 = Root Complex, 2 = Upstream Switch Port, 3 = Downstream Switch Port. The full default run takes about 12 minutes on a recent desktop.

Everything goes to `build/questa_regr/`:

| File | Content |
|---|---|
| `summary.txt` | One `RESULT PASS` or `RESULT FAIL` line per test, then `SUMMARY pass=... fail=...` |
| `results.csv` | The same, as a table |
| `<test>.log` | The simulator log of one test. Search it for `UVM_ERROR` and `UVM_FATAL` |
| `vlog_g<gen>_x<lanes>_m<mode>.log` | The compile log, when a run reports `COMPILE FAIL` |

Windows PowerShell writes the logs as UTF-16. An editor opens them normally. To search them from a shell, strip the zero bytes first, for example `tr -d '\000' < build/questa_regr/<test>.log | grep UVM_ERROR`.

### Unit benches

Each `scripts\sim_<name>.ps1` builds and runs one bench in `tb/smoke/` or `tb/fpga/` with Verilator, for example:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\sim_tl_cq_cc.ps1
powershell -ExecutionPolicy Bypass -File scripts\sim_dll_replay.ps1
```

`sim_questa.ps1`, `sim_bfm_*.ps1` and `sim_openpcie_bfm.sh` are not unit benches: they are the Questa, AMD and openPCIE_BFM runs described above.

### Before you send a change

The development loop in [CONTRIBUTING.md](../CONTRIBUTING.md) applies. In short: lint all three generations, run the unit benches for the blocks you touched, run the full UVM regression, and, if the change touches the physical layer, data link layer or TL receive path, run the openPCIE_BFM cross-check too. Put the `SUMMARY` and `RC MODEL RESULT` lines in your pull request.

## 6. How the UVM bench is organized

```text
tb/uvm/
  rivet_tb_top.sv        top level: the controller, its PIPE and user interfaces, clocks and resets
  rivet_uvm_pkg.sv       includes every class below; a new file must be added here
  filelist_uvm.f         what run_regr.ps1 and sim_questa compile
  env/                   environment, scoreboard, coverage, throughput monitor
  agents/                AXI4-Stream (CQ/CC/RQ/RC), cfg_mgmt, companion ports, and the PIPE agent
  seq/                   sequences and virtual sequences (fault injection, Recovery, AER, ...)
  tests/                 one class per test, named like smoke_<feature>_gen<g>_x<lanes>
```

The link partner is `agents/rivet_pipe_ltssm_peer.svh`. It plays the other end of the link at the PIPE: it trains the link, sends and checks DLLPs and TLPs, and injects faults (bad LCRC, duplicate sequence numbers, lost Acks, framing errors, Recovery entry, Hot Reset). Sequences control it through `uvm_config_db` knobs named `peer_*`, and it reports what it saw as `peer_stat_*` counters.

Generation, lane count and port mode are compile-time choices (`RIVET_TB_GEN`, `RIVET_TB_LANES`, `RIVET_TB_MODE`, `RIVET_TB_PIPE_W`). The regression runner compiles one library per combination and picks the right one for each test.

## 7. Adding a UVM test

1. Write the stimulus as a sequence or virtual sequence in `tb/uvm/seq/`. Extending a close existing sequence is usually the shortest path.
2. Write the test class in `tb/uvm/tests/`, following the naming above.
3. Include both files in `tb/uvm/rivet_uvm_pkg.sv`.
4. Add the test to the manifest at the top of `scripts/regr/run_regr.ps1`, with its generation, lanes, mode and group.
5. Run it alone with `-Test <name>`, and watch it **fail** first: either before the RTL change it covers, or by breaking that RTL on purpose. A test that has never failed has not shown that it checks anything.
6. Run the full regression.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `vsim missing` or `vsim not found` | Questa is not on the `PATH`. Check `QUESTA_HOME` and the `PATH` line in `scripts/local_paths.ps1` (or `.sh`) |
| Questa starts, then stops with a license error | Set your license variable in the local paths file, or system-wide |
| `COMPILE FAIL vlog ...` | Read `build/questa_regr/vlog_g*_x*_m*.log`. After switching branches, `-Force` rebuilds stale libraries |
| `verilator not found` | Verilator is not on the Windows `PATH` and not inside WSL. Check `wsl -e verilator --version` |
| A lint or unit bench hangs at `wsl` | Restart WSL with `wsl --shutdown`, then run the script again |
| `Cannot find include file` from Verilator | The submodules are missing: `git submodule update --init --recursive` |
| The openPCIE_BFM script fails at the clone | It needs network access and `git` on the first run. The build is cached in `~/.cache/openPCIE_BFM` |

## Licensing of third-party verification material

- **openPCIE_BFM** is GPL-3.0-or-later and BSD-3-Clause. `scripts/bfm_openpcie/fetch.sh` downloads it into `build/`, which git ignores; none of its files are committed to Rivet. Rivet's own bench and scripts are Apache-2.0 and only refer to it by path.
- **AMD example designs and simulation libraries** are AMD's proprietary material. They live in `third_party/xilinx_ip/` and other ignored folders, and must not be committed.
