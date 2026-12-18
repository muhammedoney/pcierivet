// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Base for the physical-layer tests (rivet_pipe_channel + rivet_phy_vseq).
// Subclasses set channel knobs in configure() and add their own checks in
// check_phy(). Common checks: Gen2 x4 at L0; every MemWr accepted once with
// its payload intact; every MemRd completed once, in order, with the right
// data; every partner read answered once; every MSI seen once; no replay, no
// DUT NAK, no credit overrun, no Recovery after L0 at Gen2; after the
// partner's Type 0 CfgWr every DUT TLP carries the captured bus/device.

class rivet_phy_base_test extends rivet_base_test;
  `uvm_component_utils(rivet_phy_base_test)

  int unsigned soak_cycles = 0;
  int unsigned burst_n     = 8;
  bit          do_rd       = 1;
  bit          rdy_rand    = 0;   // random CQ and RC tready
  int unsigned cq_n        = 0;   // partner reads into BAR0
  bit          cq_every_round = 0; // partner reads in every round
  bit          rand_sizes  = 0;   // random TLP counts and sizes per round
  int unsigned msi_period  = 0;   // user clocks between MSIs; 0 = none
  rivet_phy_vseq vseq;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  virtual function void configure();
  endfunction

  function void build_phase(uvm_phase phase);
    lanes = 4;
    gen   = 2;
    // A real partner sends SKP ordered sets (1180 to 1538 symbol times).
    uvm_config_db#(int unsigned)::set(null, "*", "peer_skp_interval", 1180);
    configure();
    uvm_config_db#(int unsigned)::set(this, "*", "lanes", lanes);
    uvm_config_db#(int unsigned)::set(this, "*", "gen", gen);
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.pipe_agent", "is_active", UVM_PASSIVE);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "ltssm_peer_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "dllp_fc_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "speed_change_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.dllp_mon", "dllp_mon_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_mode", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "ltssm_l0_mode", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_require_rc", do_rd);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_require_cc", cq_n != 0);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "tlp_memrd_enable", cq_n != 0);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "rc_pattern_check", 1'b1);
    super.build_phase(phase);
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vseq = rivet_phy_vseq::type_id::create("phy_vseq");
    vseq.soak_cycles = soak_cycles;
    vseq.burst_n     = burst_n;
    vseq.do_rd       = do_rd;
    vseq.rdy_rand    = rdy_rand;
    vseq.cq_n        = cq_n;
    vseq.cq_every_round = cq_every_round;
    vseq.rand_sizes  = rand_sizes;
    vseq.msi_period  = msi_period;
    vseq.wr_wait_cycles = 200_000;
    vseq.start(env.vsqr);
    phase.drop_objection(this);
  endtask

  virtual function void check_phy();
  endfunction

  function int unsigned stat(string name);
    return vseq.stat(name);
  endfunction

  // Payloads of the DUT TLPs the partner accepted. A MemWr32 to BAR space
  // carries DW d = 0xA500_0000 + d (rivet_axi_rq_memwr_seq); a MemWr32 to
  // 0xFEE0_xxxx is an MSI. Partner read i (tag 0x80 + i) must be answered
  // by exactly one completion, in order. Its data is not checked: the
  // controller's CC port takes data in a third beat, not in the PG213 place,
  // and the bench sends PG213 beats. Wire byte order is ascending address.
  int unsigned wr_checked, msi_seen, cpl_checked, payload_err;
  int unsigned cfg_cpl_seen, id_err;
  function void check_payloads();
    foreach (env.ltssm_peer.rx_tlps[k]) begin
      rivet_pipe_ltssm_peer::tlp_bytes_t t;
      int unsigned dw;
      t  = env.ltssm_peer.rx_tlps[k];
      if (t.size() < 12) continue;
      dw = {t[2][1:0], t[3]};
      if (dw == 0) dw = 1024;
      // Bytes 4-5 are the Requester ID of a request and the Completer ID of
      // a completion: either way the ID the endpoint captured.
      if ({t[4], t[5]} !== vseq.own_id_exp) begin
        if (id_err < 8)
          `uvm_error(get_type_name(), $sformatf("DUT TLP %0d (type 0x%02h) carries ID 0x%02h%02h, expected 0x%04h",
                     k, t[0], t[4], t[5], vseq.own_id_exp))
        id_err++;
      end
      if ((t[0] == 8'h0A) && (t[10] == 8'h7E)) begin
        // The Cpl for the partner's CfgWr, to its ID 0x0100, status SC.
        if (({t[8], t[9]} !== 16'h0100) || (t[6][7:5] !== 3'b000))
          `uvm_error(get_type_name(), $sformatf("CfgWr Cpl: requester 0x%02h%02h, status %0d",
                     t[8], t[9], t[6][7:5]))
        cfg_cpl_seen++;
        continue;
      end
      if (t[0] == 8'h40) begin
        if ({t[8], t[9]} == 16'hFEE0) begin
          msi_seen++;
          continue;
        end
        if (t.size() != 12 + 4 * dw) begin
          payload_err++;
          `uvm_error(get_type_name(), $sformatf("MemWr %0d: %0d bytes for %0d DW", k, t.size(), dw))
          continue;
        end
        for (int unsigned d = 0; d < dw; d++) begin
          logic [31:0] got, exp;
          got = {t[12 + 4*d + 3], t[12 + 4*d + 2], t[12 + 4*d + 1], t[12 + 4*d]};
          exp = 32'hA500_0000 + d;
          if (got !== exp) begin
            if (payload_err < 8)
              `uvm_error(get_type_name(), $sformatf("MemWr %0d DW %0d = 0x%08h, expected 0x%08h", k, d, got, exp))
            payload_err++;
          end
        end
        wr_checked++;
      end else if ((t[0] == 8'h0A) || (t[0] == 8'h4A)) begin
        // The bench answers partner read k with one CplD: 1 DW of
        // 0xC0DE_0000 + k, lower address 0x10, to the partner's ID 0x0100.
        logic [31:0] got;
        if (t[10] !== (8'h80 + 8'(cpl_checked % 64))) begin
          payload_err++;
          `uvm_error(get_type_name(), $sformatf("Completion %0d has tag 0x%02h, expected 0x%02h",
                     cpl_checked, t[10], 8'h80 + 8'(cpl_checked % 64)))
        end
        if ((t[0] != 8'h4A) || (t.size() != 16) || (dw != 1)) begin
          payload_err++;
          `uvm_error(get_type_name(), $sformatf("Completion %0d: type 0x%02h, %0d bytes, %0d DW; expected a 1-DW CplD",
                     cpl_checked, t[0], t.size(), dw))
        end else begin
          got = {t[15], t[14], t[13], t[12]};
          if (({t[8], t[9]} !== 16'h0100) || (t[11] !== 8'h10) || ({t[6][3:0], t[7]} !== 12'd4) ||
              (got !== 32'hC0DE_0000 + cpl_checked)) begin
            payload_err++;
            `uvm_error(get_type_name(), $sformatf("Completion %0d: requester 0x%04h, lower address 0x%02h, byte count %0d, data 0x%08h; expected 0x0100, 0x10, 4, 0x%08h",
                       cpl_checked, {t[8], t[9]}, t[11], {t[6][3:0], t[7]}, got, 32'hC0DE_0000 + cpl_checked))
          end
        end
        cpl_checked++;
      end
    end
  endfunction

  function void check_phase(uvm_phase phase);
    int unsigned nw, nr, nq;
    super.check_phase(phase);
    nw = vseq.wr_total;
    nr = vseq.rd_total;
    nq = vseq.cq_done;
    if (!vseq.back_in_l0)
      `uvm_error(get_type_name(), "Link is not in L0 at the end of the test")
    if ((vseq.width_at_l0 != 4) || (vseq.rate_at_l0 != 3'd1))
      `uvm_error(get_type_name(), $sformatf("Link trained x%0d rate=%0d, expected x4 Gen2",
                 vseq.width_at_l0, vseq.rate_at_l0))
    if (nw == 0)
      `uvm_error(get_type_name(), "No MemWr ran")
    if (nq != (cq_every_round ? vseq.rounds * cq_n : cq_n))
      `uvm_error(get_type_name(), $sformatf("Partner reads answered %0d, expected %0d", nq,
                 cq_every_round ? vseq.rounds * cq_n : cq_n))
    if (vseq.msi_fail_n != 0)
      `uvm_error(get_type_name(), $sformatf("%0d MSIs reported msi_fail or no msi_sent", vseq.msi_fail_n))
    if ((msi_period != 0) && (vseq.msi_sent_n == 0))
      `uvm_error(get_type_name(), "No MSI was sent")
    // The partner accepts every DUT TLP: the Cpl for its CfgWr, the MemWr, the
    // MemRd, one completion per partner read, and one MemWr per MSI.
    if (stat("peer_stat_rx_accepted") != (1 + nw + nr + nq + vseq.msi_sent_n))
      `uvm_error(get_type_name(), $sformatf("Peer accepted %0d DUT TLPs, expected %0d",
                 stat("peer_stat_rx_accepted"),  1 + nw + nr + nq + vseq.msi_sent_n))
    // Exactly once and in order on both user receive channels.
    if (env.scoreboard.cq_tags.size() != nq)
      `uvm_error(get_type_name(), $sformatf("CQ delivered %0d requests, expected %0d",
                 env.scoreboard.cq_tags.size(), nq))
    foreach (env.scoreboard.cq_tags[i])
      if (env.scoreboard.cq_tags[i] != (8'h80 + 8'(i % 64)))
        `uvm_error(get_type_name(), $sformatf("CQ request %0d has tag 0x%02h, expected 0x%02h",
                   i, env.scoreboard.cq_tags[i], 8'h80 + 8'(i % 64)))
    if (env.scoreboard.tlp_cc_matched != nq)
      `uvm_error(get_type_name(), $sformatf("CC completions matched %0d, expected %0d",
                 env.scoreboard.tlp_cc_matched, nq))
    if (env.scoreboard.rc_tags.size() != vseq.exp_rc_tags.size())
      `uvm_error(get_type_name(), $sformatf("RC delivered %0d completions, expected %0d",
                 env.scoreboard.rc_tags.size(), vseq.exp_rc_tags.size()))
    foreach (env.scoreboard.rc_tags[i])
      if ((i < vseq.exp_rc_tags.size()) && (env.scoreboard.rc_tags[i] != vseq.exp_rc_tags[i]))
        `uvm_error(get_type_name(), $sformatf("RC completion %0d has tag 0x%02h, expected 0x%02h",
                   i, env.scoreboard.rc_tags[i], vseq.exp_rc_tags[i]))
    if (stat("peer_stat_dut_dup") != 0)
      `uvm_error(get_type_name(), $sformatf("DUT replayed %0d TLPs (lost ACKs?)",
                 stat("peer_stat_dut_dup")))
    if (env.scoreboard.tlp_rc_matched != nr)
      `uvm_error(get_type_name(), $sformatf("RC completions matched %0d, expected %0d",
                 env.scoreboard.tlp_rc_matched, nr))
    if (env.scoreboard.rc_data_bytes != vseq.rd_bytes_total)
      `uvm_error(get_type_name(), $sformatf("RC payload bytes checked %0d, expected %0d",
                 env.scoreboard.rc_data_bytes, vseq.rd_bytes_total))
    check_payloads();
    if (cfg_cpl_seen != 1)
      `uvm_error(get_type_name(), $sformatf("Partner saw %0d Cpl for its CfgWr, expected 1", cfg_cpl_seen))
    if (wr_checked != nw)
      `uvm_error(get_type_name(), $sformatf("Checked %0d MemWr payloads, expected %0d", wr_checked, nw))
    if (cpl_checked != nq)
      `uvm_error(get_type_name(), $sformatf("Checked %0d completions, expected %0d", cpl_checked, nq))
    if (msi_seen != vseq.msi_sent_n)
      `uvm_error(get_type_name(), $sformatf("Partner saw %0d MSI writes, user side sent %0d",
                 msi_seen, vseq.msi_sent_n))
    if (stat("peer_stat_fc_err") != 0)
      `uvm_error(get_type_name(), $sformatf("DUT sent %0d TLPs beyond its credits",
                 stat("peer_stat_fc_err")))
    if (env.scoreboard.dllp_dut_nak != 0)
      `uvm_error(get_type_name(), $sformatf("DUT sent %0d NAKs (received TLP corrupted)",
                 env.scoreboard.dllp_dut_nak))
    if (vseq.recovery_entries != 0)
      `uvm_error(get_type_name(), $sformatf("Recovery entered %0d times after L0",
                 vseq.recovery_entries))
    if (stat("peer_stat_skp_sent") == 0)
      `uvm_error(get_type_name(), "Peer sent no SKP ordered sets")
    check_phy();
  endfunction
endclass : rivet_phy_base_test
