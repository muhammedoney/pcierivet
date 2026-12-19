// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// What openPCIE_BFM's RC model expects of Rivet's endpoint
// (tb/openpcie/rivet_openpcie_tb.sv), passed as -DA7RC_EP_EXPECT. IDs and BAR
// sizes as Rivet's Configuration Space reports them (rtl/pcie_ctrl/rivet_pkg.sv).

#define EP_VENDOR_ID          0x10ee
#define EP_DEVICE_ID          0xa5e0

// BAR0 64 KiB memory, 32-bit, not prefetchable (rivet_tl_pio_app RAM behind
// it); BAR1-BAR5 not implemented.
static const uint32_t ep_bar_size[FW_NUM_BARS] = {0xffff0000, 0x00000000, 0x00000000,
                                                  0x00000000, 0x00000000, 0x00000000};
