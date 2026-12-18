# Third-party RTL

Rivet uses a few small cells from these open-source projects for clock-domain crossing. They are git submodules; fetch them with:

```sh
git submodule update --init --recursive
```

| Path | Upstream | License | Used for |
|------|----------|---------|----------|
| `common_cells/` | [pulp-platform/common_cells](https://github.com/pulp-platform/common_cells) | Solderpad 0.51 | `cc_cdc_2phase`, `cc_rstgen` |
| `tech_cells_generic/` | [pulp-platform/tech_cells_generic](https://github.com/pulp-platform/tech_cells_generic) | Solderpad 0.51 | `tc_sync`, `tc_clk` |
| `verilog-axis/` | [alexforencich/verilog-axis](https://github.com/alexforencich/verilog-axis) | MIT | `axis_async_fifo` |

The Rivet wrappers are in [`rtl/pcie_ctrl/cdc/`](../../rtl/pcie_ctrl/cdc), and [`rtl/filelist_cdc.f`](../../rtl/filelist_cdc.f) lists the files that are compiled. Any other folder under `third_party/ref/` is a local, untracked clone.
