// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4 with a slow user application: CQ and RC tready are low about half
// the time, in runs of up to 64 cycles. The partner sends 32 MemRd into BAR0,
// each answered on CC, and the DUT reads 32 times 16 DW from the partner.
// Every CQ request and RC completion must arrive exactly once, in order, with
// the right payload, and the link must not enter Recovery.

class smoke_backpressure_gen2_x4 extends rivet_phy_base_test;
  `uvm_component_utils(smoke_backpressure_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    burst_n  = 32;
    rdy_rand = 1'b1;
    cq_n     = 32;
  endfunction

  function void check_phy();
    if (vseq.recovery_entries != 0)
      `uvm_error(get_type_name(), $sformatf("Link entered Recovery %0d times under back-pressure",
                 vseq.recovery_entries))
  endfunction
endclass : smoke_backpressure_gen2_x4
