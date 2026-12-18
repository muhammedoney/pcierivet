// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Modes: idle smoke (default) | cfg_mgmt R/W | TLP CQ↔CC / RQ↔RC correlation.

class rivet_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(rivet_scoreboard)

  uvm_analysis_imp_pipe #(rivet_pipe_item, rivet_scoreboard)       pipe_imp;
  uvm_analysis_imp_axi  #(rivet_axi_st_item, rivet_scoreboard)     axi_imp;
  uvm_analysis_imp_cfg  #(rivet_cfg_mgmt_item, rivet_scoreboard)   cfg_imp;
  uvm_analysis_imp_comp #(rivet_companion_item, rivet_scoreboard)  comp_imp;
  uvm_analysis_imp_dllp #(rivet_dllp_item, rivet_scoreboard)       dllp_imp;

  int unsigned pipe_sample_count, mac_idle_ok;
  int unsigned axi_sample_count, axi_idle_ok, axi_unexpected;
  int unsigned cfg_sample_count, cfg_idle_ok, cfg_unexpected;
  int unsigned cfg_txn_count, cfg_complete_ok;
  int unsigned axi_xfer_count, axi_pkt_count;
  int unsigned tlp_cq_np_outstanding, tlp_rq_np_outstanding;
  int unsigned tlp_cc_matched, tlp_rc_matched, tlp_mismatch;
  int unsigned comp_sample_count, comp_idle_ok, comp_unexpected;
  bit pipe_checked, axi_checked, cfg_checked, comp_checked;
  bit ltssm_l0_mode;
  bit cfg_mgmt_mode;
  bit tlp_mode;
  bit dllp_fc_mode;
  bit companion_mode;
  bit tlp_require_cc;
  bit tlp_require_rc;
  bit gen3_block_mode;
  bit gen4_block_mode;
  bit gen3_ts_mode;
  bit [1:0] blk_hdrs[8];
  int unsigned blk_hdr_n;
  int unsigned dllp_dut_fc, dllp_peer_fc, dllp_dut_init1, dllp_dut_init2;
  int unsigned dllp_dut_update, dllp_crc_bad;
  int unsigned dllp_dut_ack, dllp_dut_nak;
  int unsigned pkt_n[string];   // completed AXI packets per channel (cq, cc, rq, rc)
  // RC payload check (rc_pattern_check): byte i of a completion's data is
  // tag ^ i, as the UVM link partner sends it. RC completions are matched by
  // tag alone: the PG213 RC descriptor carries the requester ID from the
  // wire, which is the core's own ID, not the one in the RQ descriptor.
  bit          rc_pattern_check;
  int unsigned rc_data_bytes, rc_data_err;
  logic [7:0]  rc_bytes[$];
  bit [7:0]    cq_tags[$];      // CQ request tags in arrival order
  bit [7:0]    rc_tags[$];      // RC completion tags in arrival order

  // Per-channel packet assembly (accepted beats only).
  bit             pkt_active[string];
  logic [127:0]   pkt_beat0[string];
  logic [127:0]   pkt_beat1[string];
  bit             pkt_wide[string];
  int unsigned    pkt_beats[string];
  bit [7:0]       pkt_tag[string];
  bit [15:0]      pkt_req_id[string];
  bit [3:0]       pkt_req_type[string];
  // Next RQ descriptor rode in bytes 16..31 of a split tlast.
  bit             rq_split_pending;
  bit [7:0]       rq_split_tag;
  bit [15:0]      rq_split_rid;
  bit [3:0]       rq_split_type;

  // Outstanding NP keys: {requester_id, tag}
  bit outstanding_cq[bit [23:0]];
  bit outstanding_rq[bit [23:0]];

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    void'(uvm_config_db#(bit)::get(this, "", "ltssm_l0_mode", ltssm_l0_mode));
    void'(uvm_config_db#(bit)::get(this, "", "cfg_mgmt_mode", cfg_mgmt_mode));
    void'(uvm_config_db#(bit)::get(this, "", "tlp_mode", tlp_mode));
    void'(uvm_config_db#(bit)::get(this, "", "dllp_fc_mode", dllp_fc_mode));
    void'(uvm_config_db#(bit)::get(this, "", "companion_mode", companion_mode));
    void'(uvm_config_db#(bit)::get(this, "", "tlp_require_cc", tlp_require_cc));
    void'(uvm_config_db#(bit)::get(this, "", "tlp_require_rc", tlp_require_rc));
    void'(uvm_config_db#(bit)::get(this, "", "rc_pattern_check", rc_pattern_check));
    void'(uvm_config_db#(bit)::get(this, "", "gen3_block_mode", gen3_block_mode));
    void'(uvm_config_db#(bit)::get(this, "", "gen4_block_mode", gen4_block_mode));
    void'(uvm_config_db#(bit)::get(this, "", "gen3_ts_mode", gen3_ts_mode));
    pipe_imp = new("pipe_imp", this);
    axi_imp  = new("axi_imp", this);
    cfg_imp  = new("cfg_imp", this);
    comp_imp = new("comp_imp", this);
    dllp_imp = new("dllp_imp", this);
  endfunction

  function void write_pipe(rivet_pipe_item t);
    pipe_sample_count++;
    if (gen3_block_mode || gen4_block_mode || gen3_ts_mode) begin
      pipe_checked = 1;
      if (t.txstart_block && (blk_hdr_n < 8)) begin
        blk_hdrs[blk_hdr_n] = t.txsync_header;
        blk_hdr_n++;
      end
      return;
    end
    if (ltssm_l0_mode || cfg_mgmt_mode || dllp_fc_mode) begin
      pipe_checked = 1;
      return;
    end
    if (pipe_sample_count < 5) return;
    if (t.txelecidle !== 1'b1)
      `uvm_error(get_type_name(), $sformatf("MAC txelecidle=%0b expected 1", t.txelecidle))
    else if (t.powerdown !== 2'b10)
      `uvm_error(get_type_name(), $sformatf("MAC powerdown=%0b expected P1", t.powerdown))
    else if (t.rate !== 3'd0)
      `uvm_error(get_type_name(), $sformatf("MAC rate=%0d expected Gen1 (train rate)", t.rate))
    else if (t.as_mac_in_detect !== 1'b1)
      `uvm_error(get_type_name(), $sformatf("as_mac_in_detect=%0b expected 1", t.as_mac_in_detect))
    else
      mac_idle_ok++;
    pipe_checked = 1;
  endfunction

  function void write_axi(rivet_axi_st_item t);
    bit accepted;
    axi_sample_count++;

    accepted = t.tvalid && ((t.tready & 4'hF) != 4'h0);

    if (tlp_mode || cfg_mgmt_mode || dllp_fc_mode || ltssm_l0_mode ||
        companion_mode || gen3_block_mode || gen4_block_mode || gen3_ts_mode) begin
      axi_checked = 1;
      if (accepted) begin
        axi_xfer_count++;
        tlp_observe_beat(t);
      end else if (!cfg_mgmt_mode && t.tvalid == 0)
        axi_idle_ok++;
      return;
    end

    if (axi_sample_count < 5) return;
    if (t.tvalid) begin
      axi_unexpected++;
      `uvm_error(get_type_name(), $sformatf("Unexpected AXI beat on %s", t.channel))
    end else
      axi_idle_ok++;
    axi_checked = 1;
  endfunction

  function void tlp_observe_beat(rivet_axi_st_item t);
    string ch;
    bit [23:0] key;
    logic [31:0] addr_u;
    logic [10:0] dcount;
    logic [3:0]  rtype;
    logic [7:0]  tag;
    logic [15:0] rid;

    ch = t.channel;
    if (!pkt_active.exists(ch) || !pkt_active[ch]) begin
      pkt_active[ch] = 1'b1;
      pkt_beats[ch]  = 0;
      pkt_beat0[ch]  = t.tdata;
      pkt_wide[ch]   = (t.tkeep[3:2] != 2'b00);
      // A packed MemWr left this header on the previous tlast. The beat
      // itself is payload, so do not decode it as a descriptor.
      if ((ch == "rq") && rq_split_pending) begin
        pkt_tag[ch]      = rq_split_tag;
        pkt_req_id[ch]   = rq_split_rid;
        pkt_req_type[ch] = rq_split_type;
        pkt_wide[ch]     = 1'b1;
        rq_split_pending = 1'b0;
      end else if ((ch == "rq") && pkt_wide[ch]) begin
        rivet_axi_tlp_util::unpack_mem_desc_2beat(
          t.tdata[63:0], t.tdata[127:64], addr_u, dcount, rtype, tag, rid);
        pkt_tag[ch]      = tag;
        pkt_req_id[ch]   = rid;
        pkt_req_type[ch] = rtype;
      end
      if ((ch == "cq") && pkt_wide[ch]) begin
        pkt_req_type[ch] = t.tdata[78:75];
        pkt_req_id[ch]   = t.tdata[95:80];
        pkt_tag[ch]      = t.tdata[103:96];
      end
      // PG213 RC: requester ID in DW1, tag in DW2 (in this beat above 64 bits).
      if (ch == "rc") begin
        pkt_req_id[ch] = t.tdata[63:48];
        if (pkt_wide[ch]) pkt_tag[ch] = t.tdata[71:64];
      end
    end
    if (ch == "rc") begin
      if (pkt_beats[ch] == 0) rc_bytes.delete();
      for (int d = 0; d < $bits(t.tkeep); d++)
        if (t.tkeep[d] && (d < ($bits(t.tdata) / 32)))
          for (int b = 0; b < 4; b++) rc_bytes.push_back(t.tdata[32*d + 8*b +: 8]);
    end
    pkt_beats[ch]++;

    if (pkt_beats[ch] == 2) begin
      pkt_beat1[ch] = t.tdata;
      if ((ch == "rq") && !(pkt_wide.exists(ch) && pkt_wide[ch])) begin
        rivet_axi_tlp_util::unpack_mem_desc_2beat(
          pkt_beat0[ch][63:0], t.tdata[63:0], addr_u, dcount, rtype, tag, rid);
        pkt_tag[ch]      = tag;
        pkt_req_id[ch]   = rid;
        pkt_req_type[ch] = rtype;
      end
      // PG213 CQ DW2/DW3: req type [14:11], requester ID [31:16], tag [39:32].
      if ((ch == "cq") && !pkt_wide[ch]) begin
        pkt_req_type[ch] = t.tdata[14:11];
        pkt_req_id[ch]   = t.tdata[31:16];
        pkt_tag[ch]      = t.tdata[39:32];
      end
      if ((ch == "rc") && !pkt_wide[ch])
        pkt_tag[ch] = t.tdata[7:0];
    end

    if (!t.tlast)
      return;

    axi_pkt_count++;
    if (pkt_n.exists(ch)) pkt_n[ch]++; else pkt_n[ch] = 1;
    pkt_active[ch] = 1'b0;

    if ((ch == "rc") && rc_pattern_check) begin
      // The PG213 RC descriptor is 3 DW (12 bytes); data starts in DW3.
      for (int i = 12; i < rc_bytes.size(); i++) begin
        rc_data_bytes++;
        if (rc_bytes[i] !== (pkt_tag[ch] ^ 8'(i - 12))) begin
          if (rc_data_err < 8)
            `uvm_error(get_type_name(), $sformatf("RC tag 0x%02h byte %0d = 0x%02h, expected 0x%02h",
                       pkt_tag[ch], i - 12, rc_bytes[i], pkt_tag[ch] ^ 8'(i - 12)))
          rc_data_err++;
        end
      end
    end
    if (ch == "cq") begin
      cq_tags.push_back(pkt_tag[ch]);
      uvm_config_db#(int unsigned)::set(null, "*", "sb_cq_pkts", cq_tags.size());
    end
    if (ch == "rc") rc_tags.push_back(pkt_tag[ch]);

    if (ch == "cq") begin
      if (pkt_req_type[ch] == rivet_pkg::RIVET_CQ_REQ_MEMRD) begin
        key = {pkt_req_id[ch], pkt_tag[ch]};
        outstanding_cq[key] = 1'b1;
        tlp_cq_np_outstanding++;
      end
    end else if (ch == "cc") begin
      // PG213 CC: requester ID in DW1, tag in DW2 (beat 2 at 64 bits).
      if (pkt_wide[ch] || (pkt_beats[ch] >= 2)) begin
        tag = pkt_wide[ch] ? pkt_beat0[ch][71:64] : pkt_beat1[ch][7:0];
        rid = pkt_beat0[ch][63:48];
        key = {rid, tag};
        if (outstanding_cq.exists(key) && outstanding_cq[key]) begin
          outstanding_cq.delete(key);
          tlp_cq_np_outstanding--;
          tlp_cc_matched++;
        end else begin
          tlp_mismatch++;
          `uvm_error(get_type_name(),
            $sformatf("CC completion unmatched tag=0x%02h req=0x%04h", tag, rid))
        end
      end
    end else if (ch == "rq") begin
      `uvm_info(get_type_name(),
        $sformatf("RQ tlast beats=%0d type=%0h tag=%02h rid=%04h",
                  pkt_beats[ch],
                  pkt_beats[ch] >= 2 ? pkt_req_type[ch] : 4'hX,
                  pkt_beats[ch] >= 2 ? pkt_tag[ch] : 8'h0,
                  pkt_beats[ch] >= 2 ? pkt_req_id[ch] : 16'h0), UVM_LOW)
      if (pkt_wide.exists(ch) && pkt_wide[ch]) begin
        if (pkt_req_type[ch] == rivet_pkg::RIVET_CQ_REQ_MEMRD) begin
          key = {16'h0, pkt_tag[ch]};
          outstanding_rq[key] = 1'b1;
          tlp_rq_np_outstanding++;
          `uvm_info(get_type_name(),
            $sformatf("RQ MemRd outstanding tag=0x%02h req=0x%04h",
                      pkt_tag[ch], pkt_req_id[ch]),
            UVM_LOW)
        end
      end else if (pkt_beats[ch] >= 2) begin
        rivet_axi_tlp_util::unpack_mem_desc_2beat(
          pkt_beat0[ch][63:0], pkt_beat1[ch][63:0], addr_u, dcount, rtype, tag, rid);
        if (rtype == rivet_pkg::RIVET_CQ_REQ_MEMRD) begin
          key = {16'h0, tag};
          outstanding_rq[key] = 1'b1;
          tlp_rq_np_outstanding++;
          `uvm_info(get_type_name(),
            $sformatf("RQ MemRd outstanding tag=0x%02h req=0x%04h", tag, rid),
            UVM_LOW)
        end
      end
      if (t.tuser[rivet_pkg::RIVET_RQ_TUSER_NEXT_SOP]) begin
        rivet_axi_tlp_util::unpack_mem_desc_2beat(
          t.tdata[191:128], t.tdata[255:192], addr_u, dcount, rtype, tag, rid);
        rq_split_tag     = tag;
        rq_split_rid     = rid;
        rq_split_type    = rtype;
        rq_split_pending = 1'b1;
      end
    end else if (ch == "rc") begin
      if (pkt_wide[ch] || (pkt_beats[ch] >= 2)) begin
        tag = pkt_tag[ch];
        rid = pkt_req_id[ch];
        key = {16'h0, tag};
        if (outstanding_rq.exists(key) && outstanding_rq[key]) begin
          outstanding_rq.delete(key);
          tlp_rq_np_outstanding--;
          tlp_rc_matched++;
        end else begin
          tlp_mismatch++;
          `uvm_error(get_type_name(),
            $sformatf("RC completion unmatched tag=0x%02h req=0x%04h", tag, rid))
        end
      end
    end
  endfunction

  function void write_cfg(rivet_cfg_mgmt_item t);
    cfg_sample_count++;

    if (cfg_mgmt_mode) begin
      cfg_checked = 1;
      if (t.txn_complete) begin
        cfg_txn_count++;
        cfg_complete_ok++;
      end
      return;
    end

    if (ltssm_l0_mode || dllp_fc_mode || gen3_block_mode || gen4_block_mode ||
        gen3_ts_mode) begin
      cfg_checked = 1;
      return;
    end

    if (cfg_sample_count < 5) return;
    if (t.read || t.write) begin
      cfg_unexpected++;
      `uvm_error(get_type_name(), "Unexpected cfg_mgmt access during idle smoke")
    end else if (t.read_write_done) begin
      cfg_unexpected++;
      `uvm_error(get_type_name(), "cfg_mgmt done asserted without request")
    end else
      cfg_idle_ok++;
    cfg_checked = 1;
  endfunction

  function void write_comp(rivet_companion_item t);
    comp_sample_count++;
    if (comp_sample_count < 5) return;
    if (ltssm_l0_mode || cfg_mgmt_mode || tlp_mode || dllp_fc_mode ||
        companion_mode || gen3_block_mode || gen4_block_mode || gen3_ts_mode) begin
      comp_checked = 1;
      return;
    end
    // Idle smoke: only pulse valids must stay quiet; tag_av/tfc may be non-zero.
    if (t.rq_seq_num_vld0 || t.rq_tag_vld0 || t.rq_tag_vld1) begin
      comp_unexpected++;
      `uvm_error(get_type_name(), "Companion RQ vld pulsed on idle smoke DUT")
    end else
      comp_idle_ok++;
    comp_checked = 1;
  endfunction


  function void write_dllp(rivet_dllp_item t);
    if (!t.crc_ok) begin
      dllp_crc_bad++;
      `uvm_error(get_type_name(), $sformatf("DLLP CRC fail: %s", t.convert2string()))
      return;
    end
    if (t.from_dut && t.is_ack) dllp_dut_ack++;
    if (t.from_dut && t.is_nak) dllp_dut_nak++;
    if (!t.is_fc) return;
    if (t.from_dut) begin
      dllp_dut_fc++;
      unique case (t.fc_kind)
        rivet_pkg::RIVET_DLLP_FC_INIT1_P,
        rivet_pkg::RIVET_DLLP_FC_INIT1_NP,
        rivet_pkg::RIVET_DLLP_FC_INIT1_CPL: dllp_dut_init1++;
        rivet_pkg::RIVET_DLLP_FC_INIT2_P,
        rivet_pkg::RIVET_DLLP_FC_INIT2_NP,
        rivet_pkg::RIVET_DLLP_FC_INIT2_CPL: dllp_dut_init2++;
        rivet_pkg::RIVET_DLLP_FC_UPDATE_P,
        rivet_pkg::RIVET_DLLP_FC_UPDATE_NP,
        rivet_pkg::RIVET_DLLP_FC_UPDATE_CPL: dllp_dut_update++;
        default: ;
      endcase
    end else
      dllp_peer_fc++;
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);

    if (gen3_ts_mode) begin
      rivet_link_status_vif status_vif;
      if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", status_vif))
        `uvm_fatal(get_type_name(), "gen3_ts mode: status_vif not set")
      if (status_vif.ts_link_num !== 8'h07)
        `uvm_error(get_type_name(),
          $sformatf("Gen3 link number %h, expected 07", status_vif.ts_link_num))
      if (status_vif.ts_rate_id !== 8'h0E)
        `uvm_error(get_type_name(),
          $sformatf("Gen3 rate id %h, expected 0E", status_vif.ts_rate_id))
      if (status_vif.ts_lane_num !== 32'h03020100)
        `uvm_error(get_type_name(),
          $sformatf("Gen3 lane numbers %h, expected 03020100", status_vif.ts_lane_num))
      else if ((status_vif.ts_link_num === 8'h07) && (status_vif.ts_rate_id === 8'h0E))
        `uvm_info(get_type_name(), "Gen3 TS lane numbers and rate id 0E", UVM_LOW)
      return;
    end

    if (gen3_block_mode) begin
      if ((blk_hdr_n < 2) || (blk_hdrs[0] !== 2'b10) || (blk_hdrs[1] !== 2'b01))
        `uvm_error(get_type_name(),
          $sformatf("Gen3 block headers missing: n=%0d h0=%b h1=%b",
                    blk_hdr_n, blk_hdrs[0], blk_hdrs[1]))
      else
        `uvm_info(get_type_name(), "Gen3 block headers 10 then 01 on TX", UVM_LOW)
      return;
    end

    if (gen4_block_mode) begin
      if ((blk_hdr_n < 2) || (blk_hdrs[0] !== 2'b10) || (blk_hdrs[1] !== 2'b01))
        `uvm_error(get_type_name(),
          $sformatf("Gen4 block headers missing: n=%0d h0=%b h1=%b",
                    blk_hdr_n, blk_hdrs[0], blk_hdrs[1]))
      else
        `uvm_info(get_type_name(), "Gen4 block headers 10 then 01 on TX", UVM_LOW)
      return;
    end

    if (dllp_fc_mode) begin
      if (dllp_peer_fc == 0)
        `uvm_error(get_type_name(), "dllp_fc mode: no peer FC DLLPs published")
      if (dllp_dut_init1 == 0)
        `uvm_error(get_type_name(), "dllp_fc mode: DUT did not send InitFC1")
      if (dllp_dut_init2 == 0)
        `uvm_error(get_type_name(), "dllp_fc mode: DUT did not send InitFC2")
      if (dllp_crc_bad != 0)
        `uvm_error(get_type_name(), $sformatf("dllp_fc mode: CRC errors=%0d", dllp_crc_bad))
      `uvm_info(get_type_name(),
        $sformatf("dllp_fc OK peer=%0d dut_fc=%0d init1=%0d init2=%0d upd=%0d",
                  dllp_peer_fc, dllp_dut_fc, dllp_dut_init1, dllp_dut_init2,
                  dllp_dut_update), UVM_LOW)
      return;
    end

    if (companion_mode && !tlp_mode) begin
      `uvm_info(get_type_name(), "Companion mode — checks owned by vseq", UVM_LOW)
      return;
    end

    if (cfg_mgmt_mode) begin
      if (cfg_complete_ok == 0)
        `uvm_error(get_type_name(), "cfg_mgmt mode: no completed transactions observed")
      else
        `uvm_info(get_type_name(),
          $sformatf("cfg_mgmt mode OK (%0d completed)", cfg_complete_ok), UVM_LOW)
      return;
    end

    if (tlp_mode) begin
      if (axi_pkt_count == 0)
        `uvm_error(get_type_name(), "TLP mode: no AXI-ST packets observed")
      if (tlp_mismatch != 0)
        `uvm_error(get_type_name(), $sformatf("TLP mismatches=%0d", tlp_mismatch))
      if (tlp_cq_np_outstanding != 0)
        `uvm_error(get_type_name(),
          $sformatf("Unmatched CQ NP outstanding=%0d", tlp_cq_np_outstanding))
      if (tlp_rq_np_outstanding != 0)
        `uvm_error(get_type_name(),
          $sformatf("Unmatched RQ NP outstanding=%0d", tlp_rq_np_outstanding))
      if (tlp_require_cc && (tlp_cc_matched == 0))
        `uvm_error(get_type_name(), "TLP mode: expected CQ↔CC match")
      if (tlp_require_rc && (tlp_rc_matched == 0))
        `uvm_error(get_type_name(), "TLP mode: expected RQ↔RC match")
      `uvm_info(get_type_name(),
        $sformatf("TLP mode OK: pkts=%0d cc_match=%0d rc_match=%0d",
                  axi_pkt_count, tlp_cc_matched, tlp_rc_matched), UVM_LOW)
      return;
    end


    if (ltssm_l0_mode) begin
      `uvm_info(get_type_name(), "LTSSM L0 mode — idle PIPE checks skipped (vseq owns L0)", UVM_LOW)
      return;
    end

    if (!pipe_checked || mac_idle_ok == 0)
      `uvm_error(get_type_name(), "No successful PIPE idle samples")
    else
      `uvm_info(get_type_name(), $sformatf("PIPE stub idle OK (%0d)", mac_idle_ok), UVM_LOW)

    if (!axi_checked || axi_idle_ok == 0 || axi_unexpected != 0)
      `uvm_error(get_type_name(), "AXI-ST idle check failed")
    else
      `uvm_info(get_type_name(), $sformatf("AXI-ST stub idle OK (%0d)", axi_idle_ok), UVM_LOW)

    if (!cfg_checked || cfg_idle_ok == 0 || cfg_unexpected != 0)
      `uvm_error(get_type_name(), "cfg_mgmt idle check failed")
    else
      `uvm_info(get_type_name(), $sformatf("cfg_mgmt idle OK (%0d)", cfg_idle_ok), UVM_LOW)

    if (!comp_checked || comp_idle_ok == 0 || comp_unexpected != 0)
      `uvm_error(get_type_name(), "Companion idle check failed")
    else
      `uvm_info(get_type_name(), $sformatf("Companion stub OK (%0d)", comp_idle_ok), UVM_LOW)
  endfunction
endclass : rivet_scoreboard
