// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: a duplicate peer TLP (same sequence number) is dropped and ACKed.

class smoke_dl_seq_dup_gen2_x4 extends rivet_dl_fault_base_test;
  `uvm_component_utils(smoke_dl_seq_dup_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    fault    = rivet_dl_fault_vseq::F_SEQ_DUP;
    ack_drop = 0;
  endfunction

  function void check_fault();
    if (peer_stat("peer_stat_seq_dup") != 1)
      `uvm_error(get_type_name(), "Peer did not send exactly one duplicate")
    // The MemRd, its duplicate (dropped) and the MemRd after it.
    if (env.scoreboard.pkt_n["cq"] != 2)
      `uvm_error(get_type_name(), $sformatf("CQ delivered %0d requests, expected exactly 2", env.scoreboard.pkt_n["cq"]))
    if (env.scoreboard.tlp_cc_matched != 2)
      `uvm_error(get_type_name(), $sformatf("CC completions matched=%0d, expected 2", env.scoreboard.tlp_cc_matched))
    if (env.scoreboard.dllp_dut_nak != 0)
      `uvm_error(get_type_name(), "DUT NAKed a duplicate; it must ACK and drop it")
    if (vseq.recovery_entries != 0)
      `uvm_error(get_type_name(), $sformatf("Unexpected Recovery entries=%0d", vseq.recovery_entries))
  endfunction
endclass : smoke_dl_seq_dup_gen2_x4
