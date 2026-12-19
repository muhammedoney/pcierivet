// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Requests whose length disagrees with their header are Malformed (2.2.2,
// 2.2.3): a Memory Write whose Length is one DW more than its payload, and a
// Memory Read with TD set and no TLP Digest. Each must be dropped with no
// Completion and reported as a Fatal error (Device Status, 6.2.7). The
// function works on afterwards. A Memory Write whose Length matches its payload
// is taken and not reported.

class rivet_malformed_seq extends rivet_ur_seq;
  `uvm_object_utils(rivet_malformed_seq)

  int unsigned n_malf;   // Malformed requests handled as expected

  function new(string name = "rivet_malformed_seq");
    super.new(name);
  endfunction

  // Send one 3-DW request with Length or TD overridden. No Completion may
  // come within the wait.
  task send_bad(string what, bit [7:0] b0, bit rd, bit [10:0] len, bit td);
    int unsigned start;
    bit          go;
    bit [7:0]    tag;
    tag = next_tag;
    next_tag = (next_tag == 8'h7D) ? 8'h60 : next_tag + 8'd1;
    start = peer.rx_tlps.size();
    uvm_config_db#(bit)::set(null, "*", "peer_cfg_rd", rd);
    uvm_config_db#(bit [9:0])::set(null, "*", "peer_cfg_reg", 10'h010);
    uvm_config_db#(bit [3:0])::set(null, "*", "peer_cfg_be", 4'hF);
    uvm_config_db#(bit [31:0])::set(null, "*", "peer_cfg_data", 32'hBAD0_0001);
    uvm_config_db#(bit [7:0])::set(null, "*", "peer_cfg_tag", tag);
    // Bytes 8-11 are the address: bdf F7A0 and reg 0x010 put it in BAR0.
    uvm_config_db#(bit [15:0])::set(null, "*", "peer_cfgwr_bdf", 16'hF7A0);
    uvm_config_db#(bit [8:0])::set(null, "*", "peer_cfg_b0", {1'b1, b0});
    uvm_config_db#(bit [10:0])::set(null, "*", "peer_cfg_len", len);
    uvm_config_db#(bit)::set(null, "*", "peer_cfg_td", td);
    uvm_config_db#(bit)::set(null, "*", "peer_cfgwr_go", 1'b1);
    n_req++;
    for (int unsigned c = 0; c < cpl_wait_cycles; c++) begin
      @(posedge status_vif.pclk);
      go = 1'b1;
      void'(uvm_config_db#(bit)::get(null, "*", "peer_cfgwr_go", go));
      if (go) continue;
      for (int unsigned k = start; k < peer.rx_tlps.size(); k++) begin
        rivet_pipe_ltssm_peer::tlp_bytes_t t;
        t = peer.rx_tlps[k];
        if ((t.size() >= 12) && ((t[0] == 8'h4A) || (t[0] == 8'h0A)) && (t[10] == tag))
          `uvm_error(get_type_name(), $sformatf("%s: a Completion (status %0d) for a Malformed request", what, t[6][7:5]))
      end
    end
    uvm_config_db#(bit [8:0])::set(null, "*", "peer_cfg_b0", 9'h000);
    uvm_config_db#(bit [10:0])::set(null, "*", "peer_cfg_len", 11'h000);
    uvm_config_db#(bit)::set(null, "*", "peer_cfg_td", 1'b0);
  endtask

  // Device Status bit 18 (Fatal Error Detected) set by the request just
  // sent, then cleared (RW1C) for the next one.
  task expect_fatal(string what, bit exp);
    bit [31:0] v;
    rd32(10'd30, v);
    if (v[18] !== exp)
      `uvm_error(get_type_name(), $sformatf("%s: Device Status 0x%04h, Fatal Error Detected %0d, expected %0d",
                 what, v[31:16], v[18], exp))
    else if (exp)
      n_malf++;
    wr32(10'd30, 4'hC, 32'h000F_0000);
  endtask

  virtual task ur_walk();
    wr32(10'd30, 4'hC, 32'h000F_0000);
    send_bad("MWr32, Length 2 with 1 DW of data", rivet_pkg::RIVET_TLP_B0_MEMWR32, 1'b0, {1'b1, 10'd2}, 1'b0);
    expect_fatal("MWr32, Length 2 with 1 DW of data", 1'b1);
    send_bad("MRd32 with TD 1 and no digest", rivet_pkg::RIVET_TLP_B0_MEMRD32, 1'b1, 11'h000, 1'b1);
    expect_fatal("MRd32 with TD 1 and no digest", 1'b1);
    // The same MWr32 with Length 1 matches its payload: taken, no error.
    send_bad("MWr32, Length 1 with 1 DW of data", rivet_pkg::RIVET_TLP_B0_MEMWR32, 1'b0, 11'h000, 1'b0);
    expect_fatal("MWr32, Length 1 with 1 DW of data", 1'b0);
    expect_dw("Vendor/Device ID after the Malformed requests", 10'd0, 32'hFFFF_FFFF, 32'hA5E0_10EE);
    ur_done = 1'b1;
  endtask
endclass : rivet_malformed_seq
