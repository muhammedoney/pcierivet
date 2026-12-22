// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: a burst longer than the 16-TLP retry buffer with every ACK lost.
// The buffer fills in the middle of the burst. The TLP being sent must still
// finish, so the DUT can go idle, replay on its timer and complete the burst.

class smoke_dl_retry_full_gen2_x4 extends smoke_dl_ack_lost_gen2_x4;
  `uvm_component_utils(smoke_dl_retry_full_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    super.configure();
    burst_n  = 40;
    // Sized so the buffer fills before the replay timer runs out, in the middle
    // of a TLP.
    burst_dw = 5;
  endfunction
endclass : smoke_dl_retry_full_gen2_x4
