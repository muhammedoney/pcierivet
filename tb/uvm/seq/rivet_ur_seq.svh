// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Requests a host sends that the endpoint does not support, as an
// enumeration and a driver probe meet them: Type 0 configuration requests to
// functions 1-7 of this single-function device (7.3.1), IO requests (no IO
// BAR), and memory requests outside BAR0. Each non-posted one must get one
// Completion with status UR (2.3.1): Completer ID the captured ID, the
// request's Requester ID and tag, no data; Byte Count 4 and Lower Address 0
// for IO and configuration requests (2.2.9). A posted one is dropped. The
// function must work on afterwards, its captured ID unchanged.

class rivet_ur_seq extends rivet_cfg_walk_seq;
  `uvm_object_utils(rivet_ur_seq)

  int unsigned n_ur;           // UR completions received as expected
  bit          ur_done;

  function new(string name = "rivet_ur_seq");
    super.new(name);
  endfunction

  // One 3-DW request through the peer's configuration path, header byte 0
  // replaced by b0 (bytes 8-11 carry bdf and reg as the address for IO and
  // memory requests). Returns the completion, or an empty queue.
  task req(string what, bit [7:0] b0, bit rd, bit [15:0] bdf, bit [9:0] dw, bit [3:0] be,
           bit [31:0] d, output rivet_pipe_ltssm_peer::tlp_bytes_t cpl);
    int unsigned start;
    bit          go;
    bit [7:0]    tag;
    tag = next_tag;
    next_tag = (next_tag == 8'h7D) ? 8'h60 : next_tag + 8'd1;
    cpl = {};
    start = peer.rx_tlps.size();
    uvm_config_db#(bit)::set(null, "*", "peer_cfg_rd", rd);
    uvm_config_db#(bit [9:0])::set(null, "*", "peer_cfg_reg", dw);
    uvm_config_db#(bit [3:0])::set(null, "*", "peer_cfg_be", be);
    uvm_config_db#(bit [31:0])::set(null, "*", "peer_cfg_data", d);
    uvm_config_db#(bit [7:0])::set(null, "*", "peer_cfg_tag", tag);
    uvm_config_db#(bit [15:0])::set(null, "*", "peer_cfgwr_bdf", bdf);
    uvm_config_db#(bit [8:0])::set(null, "*", "peer_cfg_b0", {1'b1, b0});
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
        if ((t.size() >= 12) && ((t[0] == 8'h4A) || (t[0] == 8'h0A)) && (t[10] == tag)) begin
          cpl = t;
          break;
        end
      end
      if (cpl.size() != 0) break;
    end
    uvm_config_db#(bit [8:0])::set(null, "*", "peer_cfg_b0", 9'h000);
    if (cpl.size() == 0)
      `uvm_error(get_type_name(), $sformatf("%s: no completion (tag 0x%02h) in %0d cycles",
                 what, tag, cpl_wait_cycles))
  endtask

  // A non-posted request the endpoint must complete with UR.
  task expect_ur(string what, bit [7:0] b0, bit rd, bit [15:0] bdf, bit [9:0] dw, bit fields_4_0);
    rivet_pipe_ltssm_peer::tlp_bytes_t t;
    bit [11:0] bcnt;
    req(what, b0, rd, bdf, dw, 4'hF, 32'h1234_5678, t);
    if (t.size() == 0) return;
    bcnt = {t[6][3:0], t[7]};
    if ((t[0] != 8'h0A) || (t.size() != 12))
      `uvm_error(get_type_name(), $sformatf("%s: completion fmt/type 0x%02h, %0d bytes; expected Cpl without data",
                 what, t[0], t.size()))
    else if (t[6][7:5] != 3'b001)
      `uvm_error(get_type_name(), $sformatf("%s: completion status %0d, expected 1 (UR)", what, t[6][7:5]))
    else if ({t[4], t[5]} != own_id_exp)
      `uvm_error(get_type_name(), $sformatf("%s: Completer ID 0x%04h, expected 0x%04h", what, {t[4], t[5]}, own_id_exp))
    else if ({t[8], t[9]} != 16'h0100)
      `uvm_error(get_type_name(), $sformatf("%s: Requester ID 0x%04h, expected 0x0100", what, {t[8], t[9]}))
    else if (fields_4_0 && ((bcnt != 12'd4) || (t[11][6:0] != 7'd0)))
      `uvm_error(get_type_name(), $sformatf("%s: Byte Count %0d, Lower Address 0x%02h; expected 4 and 0",
                 what, bcnt, t[11][6:0]))
    else
      n_ur++;
  endtask

  virtual task ur_walk();
    bit [31:0] v;
    // Function 1 and 7 of device 0: an enumeration probes them unless the
    // Header Type says multi-function. A CfgWr there must not move the
    // captured bus and device either.
    expect_ur("CfgRd0 to function 1", rivet_pkg::RIVET_TLP_B0_CFGRD0, 1'b1, cfg_bdf | 16'h0001, 10'd0, 1'b1);
    expect_ur("CfgRd0 to function 7", rivet_pkg::RIVET_TLP_B0_CFGRD0, 1'b1, cfg_bdf | 16'h0007, 10'd0, 1'b1);
    expect_ur("CfgWr0 to function 1 of another bus", rivet_pkg::RIVET_TLP_B0_CFGWR0, 1'b0, 16'h3301, 10'd15, 1'b1);
    // Address 0x0000_0100 (bytes 8-11 = 00 00 01 00): no IO BAR.
    expect_ur("IO read", rivet_pkg::RIVET_TLP_B0_IORD, 1'b1, 16'h0000, 10'h040, 1'b1);
    expect_ur("IO write", rivet_pkg::RIVET_TLP_B0_IOWR, 1'b0, 16'h0000, 10'h040, 1'b1);
    // Memory read at 0x1000_0000, outside BAR0 (F7A0_0000, 64 KiB).
    expect_ur("MemRd32 outside BAR0", rivet_pkg::RIVET_TLP_B0_MEMRD32, 1'b1, 16'h1000, 10'h000, 1'b0);
    // The function works on, with the same captured ID.
    expect_dw("Vendor/Device ID after the URs", 10'd0, 32'hFFFF_FFFF, 32'hA5E0_10EE);
    expect_dw("Command after the URs", 10'd1, 32'h0000_0007, 32'h0000_0006);
    // Device Status: every UR above answered a non-posted request, so with
    // Role-Based Error Reporting each is Advisory Non-Fatal: UR Detected and
    // Correctable Error Detected, not Non-Fatal or Fatal (6.2.3.2.4).
    expect_dw("Device Status after the URs", 10'd30, 32'h000F_0000, 32'h0009_0000);
    ur_done = 1'b1;
  endtask

  task body();
    rivet_axi_st_idle_seq     cq_idle, rc_idle, cc_idle;
    rivet_companion_grant_seq comp_grant;

    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", status_vif))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")
    if (!$cast(peer, uvm_top.find("uvm_test_top.env.ltssm_peer")))
      `uvm_fatal(get_type_name(), "ltssm_peer not found")

    bring_up();

    cq_idle    = rivet_axi_st_idle_seq::type_id::create("cq_idle");
    rc_idle    = rivet_axi_st_idle_seq::type_id::create("rc_idle");
    cc_idle    = rivet_axi_st_idle_seq::type_id::create("cc_idle");
    comp_grant = rivet_companion_grant_seq::type_id::create("comp_grant");
    cq_idle.cycles    = 4_000_000;
    rc_idle.cycles    = 4_000_000;
    cc_idle.cycles    = 4_000_000;
    comp_grant.cycles = 4_000_000;

    fork
      cq_idle.start(p_sequencer.cq_sqr);
      rc_idle.start(p_sequencer.rc_sqr);
      cc_idle.start(p_sequencer.cc_sqr);
      comp_grant.start(p_sequencer.comp_sqr);
      begin
        walk();
        ur_walk();
      end
    join_any
    disable fork;
    `uvm_info(get_type_name(), $sformatf("ur: %0d requests, %0d UR completions as expected", n_req, n_ur), UVM_LOW)
  endtask
endclass : rivet_ur_seq
