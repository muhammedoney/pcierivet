// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Configuration space walk, done the way a host enumerates a device: Type 0
// CfgRd and CfgWr TLPs from the link partner, in the order Linux uses
// (pci_setup_device, pci_read_bases, the capability lists). Every request
// must get one successful completion whose Completer ID is the captured ID,
// with Byte Count 4 and Lower Address 0.

class rivet_cfg_walk_seq extends rivet_phy_vseq;
  `uvm_object_utils(rivet_cfg_walk_seq)

  int unsigned cpl_wait_cycles = 20_000;

  // Results the test reads after the sequence ends.
  int unsigned n_req;          // configuration requests sent
  int unsigned n_bad_cpl;      // missing or malformed completions
  bit [7:0]    cap_ids[$];     // capability IDs, in chain order
  bit          walk_done;

  rivet_pipe_ltssm_peer peer;
  bit [7:0]             next_tag = 8'h60;

  function new(string name = "rivet_cfg_walk_seq");
    super.new(name);
    // Bus 2, device 0, function 0: where a root port's first downstream
    // device sits.
    cfg_bdf    = 16'h0200;
    own_id_exp = 16'h0200;
  endfunction

  // One configuration request; rd is the completion data for a read.
  task cfg(bit wr, bit [9:0] dw, bit [3:0] be, bit [31:0] d, output bit [31:0] rd);
    int unsigned start;
    bit          got, go;
    bit [7:0]    tag;
    tag = next_tag;
    next_tag = (next_tag == 8'h7D) ? 8'h60 : next_tag + 8'd1;
    rd = 32'hFFFF_FFFF;
    start = peer.rx_tlps.size();
    uvm_config_db#(bit)::set(null, "*", "peer_cfg_rd", !wr);
    uvm_config_db#(bit [9:0])::set(null, "*", "peer_cfg_reg", dw);
    uvm_config_db#(bit [3:0])::set(null, "*", "peer_cfg_be", be);
    uvm_config_db#(bit [31:0])::set(null, "*", "peer_cfg_data", d);
    uvm_config_db#(bit [7:0])::set(null, "*", "peer_cfg_tag", tag);
    uvm_config_db#(bit [15:0])::set(null, "*", "peer_cfgwr_bdf", cfg_bdf);
    uvm_config_db#(bit)::set(null, "*", "peer_cfgwr_go", 1'b1);
    n_req++;
    got = 1'b0;
    for (int unsigned c = 0; (c < cpl_wait_cycles) && !got; c++) begin
      @(posedge status_vif.pclk);
      go = 1'b1;
      void'(uvm_config_db#(bit)::get(null, "*", "peer_cfgwr_go", go));
      if (go) continue;
      for (int unsigned k = start; k < peer.rx_tlps.size(); k++) begin
        rivet_pipe_ltssm_peer::tlp_bytes_t t;
        t = peer.rx_tlps[k];
        if ((t.size() < 12) || ((t[0] != 8'h4A) && (t[0] != 8'h0A)) || (t[10] != tag)) continue;
        got = 1'b1;
        check_cpl(t, wr, dw);
        if (!wr && (t.size() >= 16)) rd = {t[15], t[14], t[13], t[12]};
        break;
      end
    end
    if (!got) begin
      n_bad_cpl++;
      `uvm_error(get_type_name(), $sformatf("No completion for Cfg%s DW 0x%03h (tag 0x%02h) in %0d cycles",
                 wr ? "Wr" : "Rd", dw, tag, cpl_wait_cycles))
    end
  endtask

  function void check_cpl(rivet_pipe_ltssm_peer::tlp_bytes_t t, bit wr, bit [9:0] dw);
    bit [2:0]  status;
    bit [11:0] bcnt;
    bit [15:0] cpl_id, req_id;
    string     what;
    what   = $sformatf("Cfg%s DW 0x%03h", wr ? "Wr" : "Rd", dw);
    status = t[6][7:5];
    bcnt   = {t[6][3:0], t[7]};
    cpl_id = {t[4], t[5]};
    req_id = {t[8], t[9]};
    if (status != 3'b000) begin
      n_bad_cpl++;
      `uvm_error(get_type_name(), $sformatf("%s: completion status %0d, expected 0 (SC)", what, status))
    end else if (wr ? (t[0] != 8'h0A) : ((t[0] != 8'h4A) || (t.size() != 16))) begin
      n_bad_cpl++;
      `uvm_error(get_type_name(), $sformatf("%s: completion fmt/type 0x%02h, %0d bytes", what, t[0], t.size()))
    end
    if (cpl_id != own_id_exp) begin
      n_bad_cpl++;
      `uvm_error(get_type_name(), $sformatf("%s: Completer ID 0x%04h, expected 0x%04h", what, cpl_id, own_id_exp))
    end
    if (req_id != 16'h0100) begin
      n_bad_cpl++;
      `uvm_error(get_type_name(), $sformatf("%s: Requester ID 0x%04h, expected 0x0100", what, req_id))
    end
    if ((bcnt != 12'd4) || (t[11][6:0] != 7'd0)) begin
      n_bad_cpl++;
      `uvm_error(get_type_name(), $sformatf("%s: Byte Count %0d, Lower Address 0x%02h; expected 4 and 0",
                 what, bcnt, t[11][6:0]))
    end
  endfunction

  task rd32(bit [9:0] dw, output bit [31:0] v);
    cfg(1'b0, dw, 4'hF, 32'h0, v);
  endtask

  task wr32(bit [9:0] dw, bit [3:0] be, bit [31:0] d);
    bit [31:0] unused;
    cfg(1'b1, dw, be, d, unused);
  endtask

  task expect_dw(string what, bit [9:0] dw, bit [31:0] mask, bit [31:0] exp);
    bit [31:0] v;
    rd32(dw, v);
    if ((v & mask) !== (exp & mask))
      `uvm_error(get_type_name(), $sformatf("%s (DW 0x%03h) reads 0x%08h, expected 0x%08h under mask 0x%08h",
                 what, dw, v, exp, mask))
  endtask

  // Write all ones to a read-only field and check it did not change.
  task ro_check(string what, bit [9:0] dw, bit [31:0] ro_mask);
    bit [31:0] v_old, v_new;
    rd32(dw, v_old);
    wr32(dw, 4'hF, 32'hFFFF_FFFF);
    rd32(dw, v_new);
    if ((v_new & ro_mask) !== (v_old & ro_mask))
      `uvm_error(get_type_name(), $sformatf("%s (DW 0x%03h) changed on write: 0x%08h -> 0x%08h (read-only mask 0x%08h)",
                 what, dw, v_old, v_new, ro_mask))
    // Put the writable bits back.
    wr32(dw, 4'hF, v_old);
  endtask

  virtual task walk();
    bit [31:0] v, cmd, bar_orig;
    bit [7:0]  ptr;
    bit [7:0]  seen[bit [7:0]];
    bit [11:0] xptr;
    int unsigned hops;

    // pci_setup_device: ID, header type, class, then status.
    expect_dw("Vendor/Device ID", 10'd0, 32'hFFFF_FFFF, 32'hA5E0_10EE);
    rd32(10'd3, v);
    if (v[23:16] !== 8'h00)
      `uvm_error(get_type_name(), $sformatf("Header Type 0x%02h, expected 0x00 (Type 0, single function)", v[23:16]))
    expect_dw("Class code", 10'd2, 32'hFFFF_FF00, 32'h1200_0000);
    expect_dw("Subsystem IDs", 10'd11, 32'hFFFF_FFFF, 32'hA5E0_10EE);
    rd32(10'd1, v);
    if (!v[20])
      `uvm_error(get_type_name(), $sformatf("Status 0x%04h: Capabilities List (bit 4) clear", v[31:16]))

    // pci_read_bases: decode off (16-bit write), size each BAR, restore.
    rd32(10'd1, cmd);
    wr32(10'd1, 4'b0011, {16'h0, cmd[15:0] & ~16'h0003});
    for (int b = 0; b < 6; b++) begin
      bit [31:0] exp;
      exp = (b == 0) ? 32'hFFFF_0000 : 32'h0;
      rd32(10'd4 + b, bar_orig);
      wr32(10'd4 + b, 4'hF, 32'hFFFF_FFFF);
      expect_dw($sformatf("BAR%0d after all-ones write", b), 10'd4 + b, 32'hFFFF_FFFF, exp);
      wr32(10'd4 + b, 4'hF, bar_orig);
      expect_dw($sformatf("BAR%0d restored", b), 10'd4 + b, 32'hFFFF_FFFF, bar_orig & exp);
    end
    rd32(10'd12, bar_orig);
    wr32(10'd12, 4'hF, 32'hFFFF_F800);
    expect_dw("Expansion ROM BAR after sizing write", 10'd12, 32'hFFFF_FFFF, 32'h0);
    wr32(10'd12, 4'hF, bar_orig);
    wr32(10'd1, 4'b0011, {16'h0, cmd[15:0]});

    // The host assigns BAR0 and enables memory decode and bus mastering.
    wr32(10'd4, 4'hF, 32'hF7A0_0000);
    expect_dw("BAR0 assigned", 10'd4, 32'hFFFF_FFFF, 32'hF7A0_0000);
    wr32(10'd1, 4'b0011, 32'h0000_0006);
    expect_dw("Command after enable", 10'd1, 32'h0000_FFFF, 32'h0000_0006);

    // Capability list from 0x34.
    rd32(10'd13, v);
    ptr = v[7:0];
    hops = 0;
    while (ptr != 8'h00) begin
      if ((ptr[1:0] != 2'b00) || (ptr < 8'h40)) begin
        `uvm_error(get_type_name(), $sformatf("Capability pointer 0x%02h is not DW-aligned and >= 0x40", ptr))
        break;
      end
      if (seen.exists(ptr)) begin
        `uvm_error(get_type_name(), $sformatf("Capability at 0x%02h visited twice: the list loops", ptr))
        break;
      end
      if (++hops > 48) begin
        `uvm_error(get_type_name(), "Capability list longer than 48 entries")
        break;
      end
      rd32(ptr[7:2], v);
      seen[ptr] = v[7:0];
      cap_ids.push_back(v[7:0]);
      `uvm_info(get_type_name(), $sformatf("capability 0x%02h at 0x%02h, next 0x%02h", v[7:0], ptr, v[15:8]), UVM_LOW)
      if (v[7:0] == 8'h10) begin
        // PCI Express capability: version 2, Endpoint.
        if ((v[19:16] != 4'h2) || (v[23:20] != 4'h0))
          `uvm_error(get_type_name(), $sformatf("PCIe Capabilities 0x%04h: expected version 2, port type 0 (Endpoint)", v[31:16]))
      end
      // The ID and next pointer are read-only.
      ro_check($sformatf("Capability header at 0x%02h", ptr), ptr[7:2], 32'h0000_FFFF);
      ptr = v[15:8];
    end

    // Extended capability list from 0x100.
    rd32(10'd64, v);
    xptr = 12'h100;
    hops = 0;
    while (v != 32'h0) begin
      if (++hops > 64) begin
        `uvm_error(get_type_name(), "Extended capability list longer than 64 entries")
        break;
      end
      `uvm_info(get_type_name(), $sformatf("extended capability 0x%04h at 0x%03h, next 0x%03h", v[15:0], xptr, v[31:20]), UVM_LOW)
      xptr = v[31:20];
      if (xptr == 12'h0) break;
      if ((xptr[1:0] != 2'b00) || (xptr < 12'h100)) begin
        `uvm_error(get_type_name(), $sformatf("Extended capability pointer 0x%03h is not DW-aligned and >= 0x100", xptr))
        break;
      end
      rd32(xptr[11:2], v);
    end

    // A write to the extended space must not reach the header: 0x104 is
    // where Command would be if bits 11:8 of the address were dropped.
    wr32(10'd65, 4'hF, 32'hFFFF_FFFF);
    expect_dw("Command after a write to 0x104", 10'd1, 32'h0000_FFFF, 32'h0000_0006);
    expect_dw("Unimplemented DW at 0x104", 10'd65, 32'hFFFF_FFFF, 32'h0);

    // Read-only fields keep their value when written.
    ro_check("Vendor/Device ID", 10'd0, 32'hFFFF_FFFF);
    ro_check("Class code and revision", 10'd2, 32'hFFFF_FFFF);
    ro_check("Header Type", 10'd3, 32'hFFFF_0000);
    ro_check("Subsystem IDs", 10'd11, 32'hFFFF_FFFF);
    ro_check("Capabilities Pointer", 10'd13, 32'hFFFF_FFFF);
    walk_done = 1'b1;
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
      walk();
    join_any
    disable fork;
    `uvm_info(get_type_name(), $sformatf("walk: %0d requests, %0d bad completions, capabilities %p",
              n_req, n_bad_cpl, cap_ids), UVM_LOW)
  endtask
endclass : rivet_cfg_walk_seq
