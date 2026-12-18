// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: peer CplD with a bad LCRC is NAKed, resent, and delivered once.

class smoke_dl_lcrc_err_gen2_x4 extends rivet_dl_fault_base_test;
  `uvm_component_utils(smoke_dl_lcrc_err_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    fault    = rivet_dl_fault_vseq::F_LCRC;
    ack_drop = 0;
  endfunction

  function void check_fault();
    if (env.scoreboard.dllp_dut_nak < 1)
      `uvm_error(get_type_name(), "DUT did not NAK the bad TLP")
    if (peer_stat("peer_stat_resent") != 1)
      `uvm_error(get_type_name(), $sformatf("Peer resent %0d times, expected 1", peer_stat("peer_stat_resent")))
    if (env.scoreboard.tlp_rc_matched != 1)
      `uvm_error(get_type_name(), $sformatf("RC completions matched=%0d, expected exactly 1", env.scoreboard.tlp_rc_matched))
    if (vseq.recovery_entries != 0)
      `uvm_error(get_type_name(), $sformatf("Unexpected Recovery entries=%0d", vseq.recovery_entries))
  endfunction
endclass : smoke_dl_lcrc_err_gen2_x4
