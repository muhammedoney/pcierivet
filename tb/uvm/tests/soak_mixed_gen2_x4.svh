// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4 mixed traffic for about 200 us of link time (50,000 PIPE clocks
// after L0). Each round sends 1 to 8 MemWr of 1 to 256 DW and the same number
// of MemRd of 1 to 128 DW, while the partner reads BAR0 twice through CQ/CC.
// An MSI goes out every 10 us. The base test checks every write payload at
// the partner, every read completion's order and data at RC, one answer per
// partner read, and one MemWr per MSI. Run under seeds 1 to 5.

class soak_mixed_gen2_x4 extends rivet_phy_base_test;
  `uvm_component_utils(soak_mixed_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    soak_cycles    = 50_000;
    rand_sizes     = 1'b1;
    cq_n           = 2;
    cq_every_round = 1'b1;
    msi_period     = 2_500;   // 10 us of 4 ns user clocks
  endfunction

  function void check_phy();
    if (vseq.rounds < 4)
      `uvm_error(get_type_name(), $sformatf("Only %0d rounds ran", vseq.rounds))
    `uvm_info(get_type_name(), $sformatf("soak: rounds=%0d memwr=%0d memrd=%0d rc_bytes=%0d partner_reads=%0d msi=%0d",
              vseq.rounds, vseq.wr_total, vseq.rd_total, vseq.rd_bytes_total, vseq.cq_done,
              vseq.msi_sent_n), UVM_LOW)
  endfunction
endclass : soak_mixed_gen2_x4
