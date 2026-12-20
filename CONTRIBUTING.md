# Contributing to Rivet

Thanks for your interest. Bug reports, protocol review, and patches are all welcome.

## Ground rules

- **English** for code, comments, commits, issues, and docs.
- **No vendor primitives in `rtl/pcie_ctrl/`.** The controller stays vendor-neutral; transceiver-specific code goes under `rtl/phy/` or `fpga/`.
- **No proprietary material.** Do not commit specification text or PDFs, encrypted IP, generated vendor IP, Vivado/Quartus project caches, or simulator binaries. Cite documents by name and section instead.
- **Tests come with features.** A behavior change needs a test that fails without it.

## Development loop

Set up the tools first: [docs/verification-setup.md](docs/verification-setup.md).

1. Make the RTL or testbench change.
2. Lint: `scripts/lint.sh` (or `scripts\lint.ps1` on Windows).
3. Run the relevant Questa tests with `scripts/sim_questa.sh <test> <lanes> [mode]`. The test list is in [docs/verification.md](docs/verification.md).
4. If you changed a datapath, also run the Gen3 and Gen4 versions of the test.

## Commit style

[Conventional commits](https://www.conventionalcommits.org):

```text
feat|fix|perf|test|docs|build|chore|refactor(scope): short summary
```

Examples:

```text
fix(dll): retire an accepted Gen2 RX beat during playback stall
test(uvm): add Gen4 RC config smoke
```

## Coding style

[docs/rtl-style.md](docs/rtl-style.md) is the RTL style (adapted from the lowRISC guide). In short:

- `lower_snake_case` for modules and signals; ports use `_i` / `_o` suffixes inside the controller.
- Packages: `rivet_pkg` for RTL, `rivet_uvm_pkg` for the testbench.
- Top-level parameters are `MODE`, `GEN`, and `LANES`.
- The user interface stays AXI4-Stream CQ/CC/RQ/RC plus `cfg_mgmt`, following AMD PG213 naming.

## Pull requests

- Keep each PR to one topic.
- Say which lint and simulation runs you did, and paste the pass lines.
