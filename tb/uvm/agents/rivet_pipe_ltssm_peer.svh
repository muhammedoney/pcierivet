// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Downstream Port PIPE peer: Detect ack + TS/Idle training against DUT TX.
// Mirrors tb/smoke/rivet_ltssm_smoke_tb.sv so Questa UVM can reach L0.
// Enable via config_db bit "ltssm_peer_enable"; use with pipe_agent PASSIVE.

class rivet_pipe_ltssm_peer extends uvm_component;
  `uvm_component_utils(rivet_pipe_ltssm_peer)

  rivet_pipe_vif vif;
  int unsigned   lanes = 1;
  bit            enable = 0;
  bit            dllp_fc_enable = 0;
  bit            tlp_memrd_enable = 0;
  // Every DUT TLP accepted in order, header and payload without the sequence
  // number and LCRC (Gen1/Gen2 receive path). Tests check payloads here.
  typedef logic [7:0] tlp_bytes_t[$];
  tlp_bytes_t    rx_tlps[$];
  logic [7:0]    cur_tlp[$];
  bit            tlp_memrd64_enable = 0; // MemRd64 instead of MemRd32 when set
  bit            tlp_cpld_enable = 0;
  bit            speed_change_enable = 0; // set TS rate-ID bit 7 in Recovery
  bit            hot_reset_enable = 0;    // set TS training-control Hot Reset
  // One Recovery without the speed-change bit: a plain retrain at the current
  // rate. Armed by peer_recovery_plain with peer_recovery_go, cleared at L0.
  bit            plain_rec = 0;
  bit            plain_rec_left_idle = 0;
  bit            disable_link_enable = 0; // set TS training-control Disable Link
  bit            gen3_block_only = 0;     // drive blocks, do not run the LTSSM
  bit            peer_gen3 = 0;           // advertise 8 GT/s and send blocks after Recovery.Speed
  bit            peer_gen4 = 0;           // advertise 16 GT/s, then a second EQ at Gen4
  // Upstream slave. Link# 00 and Lane# 0..n-1 match the numbers a downstream
  // DUT assigns, so the 8b/10b image is the echo. At 8 GT/s and 16 GT/s the
  // blocks wait for the master's 8'h0A, answer with one 8'h02 block, hold
  // 8'h0A until the master leaves EQ, then TS2 until the DUT sends TS2.
  // Leaving Gen3 L0 for Gen4 sends speed-change TS2 (phase 5) first.
  bit            peer_upstream = 0;
  logic [2:0]    rxstatus_err_code = 3'b100; // RxStatus injected by peer_rxstatus_err_go
  int unsigned   peer_lanes = 0;         // 0 = all DUT lanes; else narrower partner
  bit            peer_lane_reverse = 0;  // assign Lane# W-1..0 on phys 0..W-1
  uvm_analysis_port #(rivet_dllp_item) dllp_ap;

  bit [31:0] tlp_memrd_addr = 32'h0000_0010;
  bit [7:0]  tlp_memrd_tag  = 8'h23;
  bit [15:0] tlp_memrd_rid  = 16'h0001;
  bit [7:0]  tlp_cpld_tag   = 8'h11;
  bit [15:0] tlp_cpld_rid   = 16'h0100;
  // Tag byte of the DUT TLP currently being parsed, and one entry per END.
  bit [7:0]  seen_tag;
  bit [7:0]  seen_fmt;   // header byte 0 of the DUT TLP being parsed
  bit [7:0]  req_tag_q[$];
  bit [31:0] tlp_cpld_data  = 32'hCAFE_BABE;
  // Set before link-up. InitFC credit 0 means infinite.
  bit            perf_rc;

  // Data link behavior and fault injection. The peer ACKs every DUT TLP
  // (peer_ack_enable, default 1), as a real link partner does. One-shot
  // knobs, read through uvm_config_db and cleared by the peer when it acts:
  //   peer_lcrc_bad_go  next small TLP carries an inverted LCRC; the good
  //                     copy is resent after the DUT NAKs it
  //   peer_seq_dup_go   resend the last small TLP unchanged (a duplicate)
  //   peer_cfgwr_go     send one Type 0 configuration request to
  //                     peer_cfgwr_bdf (bit [15:0]). By default a CfgWr of
  //                     0x0B to Interrupt Line, tag 0x7E; peer_cfg_rd (bit),
  //                     peer_cfg_reg (bit [9:0], DW number), peer_cfg_be
  //                     (bit [3:0]), peer_cfg_data (bit [31:0]) and
  //                     peer_cfg_tag (bit [7:0]) override that
  //                     peer_cfg_b0 (bit [8:0]): bit 8 set replaces header
  //                     byte 0 with bits [7:0] (an IO or memory request
  //                     then reads bdf and reg as its address bytes 8-11)
  //                     peer_cfg_len (bit [10:0]): bit 10 set replaces the
  //                     Length field with bits [9:0]; peer_cfg_td (bit) sets
  //                     TD with no digest added (both make it Malformed)
  //   peer_nak_go       answer the next DUT TLP with a NAK instead of an ACK
  //   peer_ack_drop_n   withhold the next N ACKs (int unsigned)
  //   peer_ack_drop_until_dup  withhold ACKs until the DUT replays a TLP
  // Statistics are published as int unsigned peer_stat_* entries.
  bit              ack_enable = 1'b1;
  logic [8*32-1:0] last_frame;
  int unsigned     last_frame_n;
  logic [8*32-1:0] good_frame;
  int unsigned     good_frame_n;
  bit              resend_armed;
  logic [7:0]      dut_dllp_type;
  bit              dut_nak_seen;
  logic [11:0]     dut_next_seq;   // next sequence number the peer accepts
  logic [11:0]     dut_max_seq;    // highest sequence number seen
  bit              dut_seq_any;
  bit              stats_dirty;
  int unsigned     st_nak_rx, st_nak_tx, st_resent, st_dut_dup;
  int unsigned     st_err_cor, st_err_nf, st_err_fatal;  // DUT error Messages
  // peer_end_pad_go: the next TLP ends in PAD, not END. The DUT must discard
  // it (4.2.2.3.3): an Ack that covers its sequence number is an error.
  bit              end_pad_arm, end_pad_v;
  bit              null_arm;     // peer_nullify_go: next TLP ends in EDB
  logic [11:0]     end_pad_seq;
  logic [7:0]      dut_dllp_b2, dut_dllp_b3;
  // DUT replay timer (3.5.2.1): PCLK count, each TLP's END, the last Ack
  // that advanced, and whether a Nak asked for the replay.
  longint unsigned peer_cyc;
  longint unsigned dut_tx_cyc[4096];
  longint unsigned last_ack_cyc;
  longint unsigned last_train_cyc;  // last PCLK the link was training
  // REPLAY_NUM (3.5.2.1): replays since an Ack that advanced; the 4th rolls
  // it over, and the link retrains before that replay goes.
  int unsigned     rpl_noprog;
  logic [11:0]     rpl_prev_seq;  // the last TLP sequence number received
  bit              rpl_ts_since;
  logic [11:0]     last_ack_seq;
  bit              rpl_nak, rpl_run;
  int unsigned     st_rpl_timed;
  int unsigned     st_ack_dropped, st_lcrc_bad, st_seq_dup, st_rx_accepted;
  int unsigned     st_skp_sent, st_cpld_auto;

  // Flow control the peer advertises, index 0 P, 1 NP, 2 Cpl. Knobs
  // peer_fc_ph/pd/nph/npd/cplh/cpld set the InitFC values before link-up
  // (0 keeps the default: P 32/256, NP 16/128, Cpl infinite). UpdateFC
  // carries the credit limit, InitFC plus every credit returned so far.
  // The peer returns a TLP's credits peer_updatefc_delay cycles after it
  // accepts the TLP. With peer_credit_check (default 1) a DUT TLP that the
  // advertised limit does not cover is a uvm_error.
  int unsigned     fc_init_h [3] = '{8'h20, 8'h10, 0};
  int unsigned     fc_init_d [3] = '{12'h100, 12'h080, 0};
  int unsigned     fc_ret_delay;
  bit              fc_check = 1'b1;
  longint unsigned fc_ret_h [3], fc_ret_d [3];    // returned beyond InitFC
  longint unsigned fc_adv_h [3], fc_adv_d [3];    // limit last sent to the DUT
  longint unsigned fc_used_h [3], fc_used_d [3];  // used by accepted DUT TLPs
  longint unsigned fc_cyc;
  typedef struct {
    longint unsigned due;
    int unsigned     cls;
    int unsigned     h;
    int unsigned     d;
  } fc_ret_t;
  fc_ret_t         fc_ret_q[$];
  int unsigned     st_fc_err;
  bit [7:0]        seen_len_hi, seen_len_lo;   // header bytes 2 and 3
  // FC DLLPs seen from the DUT, per class: FC_INIT1 repeats until all
  // three InitFC1 (or any InitFC2) arrive, FC_INIT2 until an InitFC2 or
  // UpdateFC arrives, as a root port does.
  bit [2:0]        dut_fc1_seen, dut_fc2_seen;

  // The Gen3/Gen4 receive path does not decode DUT DLLPs: there the peer
  // repeats each InitFC set until it has sent it twice at the final rate.
  int unsigned fc_g3_r1, fc_g3_r2;   // full InitFC sets sent at 128b/130b

  // Called when an InitFC1 (or InitFC2) set is complete.
  function automatic bit fc_init1_hold(bit g3w);
    if (peer_gen3 || peer_gen4) begin
      if (g3w) fc_g3_r1++;
      return fc_g3_r1 < 2;
    end
    return (dut_fc1_seen != 3'b111) && (dut_fc2_seen == 3'b000);
  endfunction

  function automatic bit fc_init2_hold(bit g3w);
    if (peer_gen3 || peer_gen4) begin
      if (g3w) fc_g3_r2++;
      return fc_g3_r2 < 2;
    end
    return dut_fc2_seen == 3'b000;
  endfunction

  function void fc_note_dut_dllp(logic [7:0] t);
    int unsigned c;
    c = (t[5:4] == 2'b00) ? 0 : (t[5:4] == 2'b01) ? 1 : 2;
    if (t[5:4] == 2'b11) return;
    unique case (t[7:6])
      2'b01: dut_fc1_seen[c] = 1'b1;
      2'b10, 2'b11: dut_fc2_seen[c] = 1'b1;
      default: ;
    endcase
  endfunction

  function automatic int unsigned fc_cls_of(rivet_pkg::rivet_dllp_fc_kind_e kind);
    unique case (kind)
      rivet_pkg::RIVET_DLLP_FC_INIT1_P, rivet_pkg::RIVET_DLLP_FC_INIT2_P,
      rivet_pkg::RIVET_DLLP_FC_UPDATE_P: return 0;
      rivet_pkg::RIVET_DLLP_FC_INIT1_NP, rivet_pkg::RIVET_DLLP_FC_INIT2_NP,
      rivet_pkg::RIVET_DLLP_FC_UPDATE_NP: return 1;
      default: return 2;
    endcase
  endfunction

  function automatic bit fc_is_init(rivet_pkg::rivet_dllp_fc_kind_e kind);
    return (kind != rivet_pkg::RIVET_DLLP_FC_UPDATE_P) &&
           (kind != rivet_pkg::RIVET_DLLP_FC_UPDATE_NP) &&
           (kind != rivet_pkg::RIVET_DLLP_FC_UPDATE_CPL);
  endfunction

  // The link went down: the next InitFC starts the accounting over.
  function void fc_link_down();
    for (int c = 0; c < 3; c++) begin
      fc_ret_h[c] = 0; fc_ret_d[c] = 0;
      fc_adv_h[c] = 0; fc_adv_d[c] = 0;
      fc_used_h[c] = 0; fc_used_d[c] = 0;
    end
    fc_ret_q.delete();
  endfunction

  // An FC DLLP has gone out: the DUT may now use up to this limit.
  function void fc_note_sent(rivet_pkg::rivet_dllp_fc_kind_e kind);
    int unsigned c;
    c = fc_cls_of(kind);
    fc_adv_h[c] = fc_init_h[c] + (fc_is_init(kind) ? 0 : fc_ret_h[c]);
    fc_adv_d[c] = fc_init_d[c] + (fc_is_init(kind) ? 0 : fc_ret_d[c]);
  endfunction

  // The peer accepted a DUT TLP whose header bytes were captured.
  function void fc_consume();
    int unsigned c, h, d;
    unique case (rivet_pkg::rivet_tlp_fc_class(seen_fmt))
      rivet_pkg::RIVET_FC_CLS_P:  c = 0;
      rivet_pkg::RIVET_FC_CLS_NP: c = 1;
      default:                    c = 2;
    endcase
    h = 1;
    d = rivet_pkg::rivet_tlp_has_data(seen_fmt) ?
        rivet_pkg::rivet_tlp_data_credits({seen_len_hi[1:0], seen_len_lo}) : 0;
    fc_used_h[c] += h;
    fc_used_d[c] += d;
    if (fc_check && dllp_fc_enable && !perf_rc &&
        (((fc_init_h[c] != 0) && (fc_used_h[c] > fc_adv_h[c])) ||
         ((fc_init_d[c] != 0) && (fc_used_d[c] > fc_adv_d[c])))) begin
      st_fc_err++;
      `uvm_error(get_type_name(), $sformatf(
        "DUT TLP 0x%02h exceeds credits: class %0d used %0d/%0d hdr, %0d/%0d data",
        seen_fmt, c, fc_used_h[c], fc_adv_h[c], fc_used_d[c], fc_adv_d[c]))
    end
    fc_ret_q.push_back('{fc_cyc + fc_ret_delay, c, h, d});
  endfunction

  function void publish_stats();
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_nak_rx", st_nak_rx);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_nak_tx", st_nak_tx);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_resent", st_resent);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_dut_dup", st_dut_dup);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_rpl_timed", st_rpl_timed);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_ack_dropped", st_ack_dropped);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_lcrc_bad", st_lcrc_bad);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_seq_dup", st_seq_dup);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_rx_accepted", st_rx_accepted);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_skp_sent", st_skp_sent);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_cpld_auto", st_cpld_auto);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_fc_err", st_fc_err);
  endfunction

  // Called after each small TLP frame is packed: remember it for duplicates
  // and, if requested, corrupt its LCRC and keep the good copy for resend.
  function void post_pack_frame(inout logic [8*32-1:0] f, input int unsigned n);
    bit bad;
    bad = 1'b0;
    begin
      bit ep;
      ep = 1'b0;
      void'(uvm_config_db#(bit)::get(null, "*", "peer_end_pad_go", ep));
      if (ep) begin
        // This TLP goes out with PAD where its END belongs: a framing error.
        end_pad_arm = 1'b1;
        end_pad_seq = {f[3:0], f[15:8]};
        end_pad_v   = 1'b1;
        good_frame   = f;
        good_frame_n = n;
        resend_armed = 1'b1;
        dut_nak_seen = 1'b0;
        uvm_config_db#(bit)::set(null, "*", "peer_end_pad_go", 1'b0);
      end
    end
    last_frame   = f;
    last_frame_n = n;
    void'(uvm_config_db#(bit)::get(null, "*", "peer_lcrc_bad_go", bad));
    if (bad && (n >= 6)) begin
      good_frame   = f;
      good_frame_n = n;
      resend_armed = 1'b1;
      dut_nak_seen = 1'b0;
      f[8*(n-4) +: 32] = ~f[8*(n-4) +: 32];
      uvm_config_db#(bit)::set(null, "*", "peer_lcrc_bad_go", 1'b0);
      st_lcrc_bad++;
      stats_dirty = 1'b1;
    end
    begin
      bit nul;
      nul = 1'b0;
      void'(uvm_config_db#(bit)::get(null, "*", "peer_nullify_go", nul));
      if (nul && (n >= 6)) begin
        // Nullified (3.6.3.1): LCRC inverted, EDB for END. The good copy with
        // the same sequence number follows; no Nak is due.
        good_frame   = f;
        good_frame_n = n;
        resend_armed = 1'b1;
        dut_nak_seen = 1'b1;
        null_arm     = 1'b1;
        f[8*(n-4) +: 32] = ~f[8*(n-4) +: 32];
        uvm_config_db#(bit)::set(null, "*", "peer_nullify_go", 1'b0);
      end
    end
  endfunction

  localparam logic [7:0] SYM_COM    = 8'hBC;
  localparam logic [7:0] SYM_PAD    = 8'hF7;
  localparam logic [7:0] SYM_TS1_ID = 8'h4A;
  localparam logic [7:0] SYM_TS2_ID = 8'h45;
  localparam logic [7:0] PEER_LINK  = 8'h00;
  localparam logic [7:0] PEER_NFTS  = 8'h00;
  localparam logic [7:0] PEER_RATE  = 8'h06;
  localparam int unsigned PW = `RIVET_TB_PIPE_W;

  // Symbols 1 to 9 of a TS block; rivet_blk_enc adds the rest. In a TS1,
  // symbol 6 is {success, phase request} and symbol 7 is the preset.
  function automatic logic [7:0] gen3_ts_byte(
    input int unsigned idx,
    input bit          ts2,
    input logic [7:0]  lane_n,
    input logic [31:0] eq,        // Symbols 6 to 9 of a TS1, Symbol 6 lowest
    input logic [7:0]  rate_b,
    input logic [7:0]  train_b = 8'h00
  );
    case (idx[3:0])
      4'd0:    return ts2 ? 8'h2D : 8'h1E;
      4'd1:    return 8'h00;
      4'd2:    return lane_n;
      4'd4:    return rate_b;
      4'd5:    return train_b;
      4'd6:    return ts2 ? 8'h00 : eq[7:0];
      4'd7:    return ts2 ? SYM_TS2_ID : eq[15:8];
      4'd8:    return ts2 ? SYM_TS2_ID : eq[23:16];
      4'd9:    return ts2 ? SYM_TS2_ID : eq[31:24];
      default: return 8'h00;
    endcase
  endfunction

  typedef enum int unsigned {
    P_TS1_PAD,
    P_TS2_PAD,
    P_TS1_LINK,
    P_TS1_LANE,
    P_TS2_CFG,
    P_IDLE
  } peer_phase_e;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    dllp_ap = new("dllp_ap", this);
    void'(uvm_config_db#(bit)::get(this, "", "ltssm_peer_enable", enable));
    void'(uvm_config_db#(bit)::get(this, "", "dllp_fc_enable", dllp_fc_enable));
    begin
      string       kn [6] = '{"peer_fc_ph", "peer_fc_nph", "peer_fc_cplh",
                             "peer_fc_pd", "peer_fc_npd", "peer_fc_cpld"};
      int unsigned v;
      for (int i = 0; i < 6; i++) begin
        v = 0;
        void'(uvm_config_db#(int unsigned)::get(this, "", kn[i], v));
        if (v != 0) begin
          if (i < 3) fc_init_h[i] = v; else fc_init_d[i - 3] = v;
        end
      end
      void'(uvm_config_db#(int unsigned)::get(this, "", "peer_updatefc_delay", fc_ret_delay));
      void'(uvm_config_db#(bit)::get(this, "", "peer_credit_check", fc_check));
    end
    void'(uvm_config_db#(bit)::get(this, "", "tlp_memrd_enable", tlp_memrd_enable));
    void'(uvm_config_db#(bit)::get(this, "", "tlp_memrd64_enable", tlp_memrd64_enable));
    void'(uvm_config_db#(bit)::get(this, "", "tlp_cpld_enable", tlp_cpld_enable));
    void'(uvm_config_db#(bit)::get(this, "", "speed_change_enable", speed_change_enable));
    void'(uvm_config_db#(bit)::get(this, "", "hot_reset_enable", hot_reset_enable));
    void'(uvm_config_db#(bit)::get(this, "", "disable_link_enable", disable_link_enable));
    void'(uvm_config_db#(bit)::get(this, "", "gen3_block_only", gen3_block_only));
    void'(uvm_config_db#(bit)::get(this, "", "peer_gen3", peer_gen3));
    void'(uvm_config_db#(bit)::get(this, "", "peer_gen4", peer_gen4));
    void'(uvm_config_db#(bit)::get(this, "", "peer_upstream", peer_upstream));
    void'(uvm_config_db#(logic [2:0])::get(this, "", "rxstatus_err_code", rxstatus_err_code));
    void'(uvm_config_db#(int unsigned)::get(this, "", "lanes", lanes));
    void'(uvm_config_db#(int unsigned)::get(this, "", "peer_lanes", peer_lanes));
    void'(uvm_config_db#(bit)::get(this, "", "peer_lane_reverse", peer_lane_reverse));
    if (peer_lanes == 0 || peer_lanes > lanes)
      peer_lanes = lanes;
    if (peer_lanes <= 1)
      peer_lane_reverse = 1'b0;
    if (!enable) return;
    if (!uvm_config_db#(rivet_pipe_vif)::get(this, "", "vif", vif))
      `uvm_fatal(get_type_name(), "rivet_pipe_vif not set for LTSSM peer")
  endfunction

  // Symbol 6 of an EQ TS2: bit 7, Transmitter Preset 4, Receiver Preset Hint 0.
  // A Downstream Port sends these in Recovery.RcvrCfg at 2.5 or 5.0 GT/s when
  // the speed change is to 8.0 GT/s (4.2.6.4.4).
  localparam logic [7:0] PEER_EQ_TS2 = 8'hA0;

  function automatic logic [8:0] peer_sym(
      input logic [3:0] idx,
      input bit         ts2,
      input bit         link_pad,
      input bit         lane_pad,
      input logic [7:0] lane,
      input logic [7:0] rate_byte,
      input logic [7:0] train_byte,
      input bit         eq_ts2
  );
    case (idx)
      4'd0:    return {1'b1, SYM_COM};
      4'd1:    return link_pad ? {1'b1, SYM_PAD} : {1'b0, PEER_LINK};
      4'd2:    return lane_pad ? {1'b1, SYM_PAD} : {1'b0, lane};
      4'd3:    return {1'b0, PEER_NFTS};
      4'd4:    return {1'b0, rate_byte};
      4'd5:    return {1'b0, train_byte};
      4'd6:    return {1'b0, eq_ts2 ? PEER_EQ_TS2 : (ts2 ? SYM_TS2_ID : SYM_TS1_ID)};
      default: return ts2 ? {1'b0, SYM_TS2_ID} : {1'b0, SYM_TS1_ID};
    endcase
  endfunction

  function automatic logic [23:0] peer_lfsr_step(input logic [15:0] lfsr_in);
    return rivet_pkg::rivet_lfsr_step(lfsr_in);
  endfunction

  function automatic logic [7:0] peer_scramble(
      input  logic [7:0]  din,
      input  logic        is_k,
      input  logic        os_d,
      inout  logic [15:0] lfsr
  );
    logic [23:0] step;
    if (is_k && (din == SYM_COM)) begin
      lfsr = 16'hFFFF;
      return din;
    end
    if (is_k && (din == 8'h1C)) return din;
    step = peer_lfsr_step(lfsr);
    lfsr = step[23:8];
    if (!is_k && !os_d) return din ^ step[7:0];
    return din;
  endfunction

  // Match rivet_mac_scrambler: COM reloads the seed, SKP holds it, every
  // other symbol advances. Ordered-set data is not visible on PIPE, so this
  // is exact once L0 has no TS symbols.
  function automatic logic [7:0] dut_unscramble(
      input logic [7:0]  din,
      input logic        is_k,
      inout logic [15:0] lfsr
  );
    logic [23:0] step;
    if (is_k && (din == SYM_COM)) begin
      lfsr = 16'hFFFF;
      return din;
    end
    if (is_k && (din == 8'h1C))
      return din;
    step = peer_lfsr_step(lfsr);
    lfsr = step[23:8];
    if (!is_k)
      return din ^ step[7:0];
    return din;
  endfunction

  // The first TLP of a replay no Nak asked for: the DUT's replay timer ran
  // out. Timed from that TLP's END or the last Ack that advanced, whichever
  // was later, it is at least the limit and at most twice it (3.5.2.1,
  // -0%/+100%), plus the DUT's pipeline and the TLPs in progress. The limit
  // is three times the Ack latency limit (Tables 3-4/3-5, in Symbol Times),
  // here at 16-bit PIPE, two Symbols per PCLK. MPS from peer_dut_mps (128).
  function automatic void dut_replay_timed(input logic [11:0] rx_seq);
    int unsigned mps, ack_sym, lim, since;
    longint unsigned start;
    if (rpl_nak) begin
      rpl_nak = 1'b0;
      return;
    end
    mps = 128;
    void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_dut_mps", mps));
    if ((PW != 16) || (vif.rate > 3'd1) || !((peer_lanes == 1) || (peer_lanes == 4)) ||
        !((mps == 128) || (mps == 256)))
      return;
    //               x1 128, x1 256, x4 128, x4 256
    ack_sym = (vif.rate == 3'd1) ? ((peer_lanes == 1) ? ((mps == 128) ? 288 : 467)
                                                      : ((mps == 128) ? 124 : 169))
                                 : ((peer_lanes == 1) ? ((mps == 128) ? 237 : 416)
                                                      : ((mps == 128) ?  73 : 118));
    lim   = (3 * ack_sym) / 2;
    start = (dut_tx_cyc[rx_seq] > last_ack_cyc) ? dut_tx_cyc[rx_seq] : last_ack_cyc;
    since = int'(peer_cyc - start);
    st_rpl_timed++;
    // A retraining since then holds the timer: no upper bound.
    if ((since < lim) || ((since > 2 * lim + 200) && (last_train_cyc < start)))
      `uvm_error(get_type_name(),
                 $sformatf("DUT replayed TLP %0d %0d PCLKs after its END or the last Ack, no Nak; replay timer limit %0d (allowed %0d-%0d)",
                           rx_seq, since, lim, lim, 2 * lim + 200))
  endfunction

  // st: 0 hunt, 1 TLP, 2 DLLP. First two TLP bytes are the sequence number.
  function automatic void dut_note_sym(
      input logic [7:0] sym,
      input logic       is_k,
      inout int unsigned st,
      inout int unsigned n,
      inout logic [7:0]  b0,
      inout logic [7:0]  b1,
      inout bit          pending,
      inout logic [11:0] seq,
      inout int unsigned tlp_ends
  );
    if (is_k && (sym == rivet_pkg::RIVET_SYM_STP)) begin
      st = 1;
      n  = 0;
      cur_tlp.delete();
    end else if (is_k && (sym == rivet_pkg::RIVET_SYM_SDP)) begin
      st = 2;
      n  = 0;
    end else if (st == 1) begin
      if (is_k && (sym == rivet_pkg::RIVET_SYM_END)) begin
        logic [11:0] rx_seq;
        bit          acc;
        rx_seq = {b0[3:0], b1};
        acc = 1'b0;
        // Every TLP the DUT sends, replays too, carries a good LCRC (3.5.2.1).
        if ((cur_tlp.size() > 4) && (cur_tlp.size() <= 162)) begin
          logic [8*160-1:0] crc_in;
          logic [31:0]      lcrc_exp, lcrc_got;
          int unsigned      nb;
          nb     = cur_tlp.size() - 4;
          crc_in = '0;
          crc_in[7:0]  = b0;
          crc_in[15:8] = b1;
          for (int unsigned i = 0; i < nb; i++) crc_in[8*(2+i) +: 8] = cur_tlp[i];
          lcrc_exp = rivet_pkg::rivet_lcrc32_calc(crc_in, 2 + nb);
          lcrc_got = {cur_tlp[nb+3], cur_tlp[nb+2], cur_tlp[nb+1], cur_tlp[nb]};
          if ((lcrc_got !== lcrc_exp) && (rx_seq < rx_tlps.size()) && (rx_tlps[rx_seq].size() == nb)) begin
            for (int unsigned i = 0; i < nb; i++)
              if (rx_tlps[rx_seq][i] !== cur_tlp[i])
                `uvm_info(get_type_name(), $sformatf("DUT TLP %0d sent again, byte %0d: %02h, first sent %02h", rx_seq, i, cur_tlp[i], rx_tlps[rx_seq][i]), UVM_LOW)
          end
          if (lcrc_got !== lcrc_exp)
            `uvm_error(get_type_name(),
                       $sformatf("DUT TLP %0d (%s) with a bad LCRC %08h (expected %08h), %0d bytes", rx_seq,
                                 (dut_seq_any && (rx_seq <= dut_max_seq)) ? "a replay" : "first sent", lcrc_got, lcrc_exp, nb))
        end
        // A sequence number already seen is a replay. Only the next
        // expected number is accepted; the ACK names the last accepted one.
        if (dut_seq_any && (rx_seq <= dut_max_seq)) begin
          st_dut_dup++;
          // A replay starts again from the oldest TLP: a sequence number not
          // above the last one received starts another, even back to back.
          if (!rpl_run || (rx_seq <= rpl_prev_seq)) begin
            dut_replay_timed(rx_seq);
            if (++rpl_noprog == 4) begin
              rpl_noprog = 0;
              if (!rpl_ts_since)
                `uvm_error(get_type_name(),
                           $sformatf("DUT replayed TLP %0d, the 4th replay without an Ack that advanced, and no retraining before it", rx_seq))
            end
            rpl_ts_since = 1'b0;
          end
          dut_tx_cyc[rx_seq] = peer_cyc;
          rpl_run = 1'b1;
          // A replay was seen: stop withholding ACKs.
          uvm_config_db#(bit)::set(null, "*", "peer_ack_drop_until_dup", 1'b0);
        end else begin
          dut_tx_cyc[rx_seq] = peer_cyc;
          rpl_run = 1'b0;
        end
        rpl_prev_seq = rx_seq;
        if (!dut_seq_any || (rx_seq > dut_max_seq))
          dut_max_seq = rx_seq;
        dut_seq_any = 1'b1;
        if (rx_seq == dut_next_seq) begin
          dut_next_seq = dut_next_seq + 12'd1;
          acc = 1'b1;
          st_rx_accepted++;
          fc_consume();
          if (cur_tlp.size() > 4) begin
            tlp_bytes_t t;
            t = cur_tlp[0:$-4];
            rx_tlps.push_back(t);
          end
          // Error Messages, routed to the Root Complex (6.2.5): codes 30h, 31h, 33h.
          if ((cur_tlp.size() >= 16) && (cur_tlp[0] == 8'h30)) begin
            if (cur_tlp[7] == 8'h30)      st_err_cor++;
            else if (cur_tlp[7] == 8'h31) st_err_nf++;
            else if (cur_tlp[7] == 8'h33) st_err_fatal++;
            uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_err_cor", st_err_cor);
            uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_err_nf", st_err_nf);
            uvm_config_db#(int unsigned)::set(null, "*", "peer_stat_err_fatal", st_err_fatal);
          end
        end
        stats_dirty = 1'b1;
        seq     = dut_next_seq - 12'd1;
        pending = 1'b1;
        // Only reads are owed a completion: MemRd32 (0x00) or MemRd64 (0x20).
        // A Cpl from the DUT has no data either, but it answers the partner,
        // and an MSI or other MemWr is posted. A replayed copy of a read the
        // partner already took is not owed a second one.
        if (acc && ((seen_fmt == 8'h00) || (seen_fmt == 8'h20))) begin
          req_tag_q.push_back(seen_tag);
          tlp_ends++;
        end
        st      = 0;
      end else if (!is_k) begin
        if (n >= 2) cur_tlp.push_back(sym);
        if (n == 0) b0 = sym;
        else if (n == 1) b1 = sym;
        else if (n == 2) seen_fmt = sym;
        else if (n == 4) seen_len_hi = sym;
        else if (n == 5) seen_len_lo = sym;
        else if (n == 8) seen_tag = sym;
        n++;
      end else begin
        st = 0;
      end
    end else if (st == 2) begin
      if ((is_k && (sym == rivet_pkg::RIVET_SYM_END)) || !is_k) begin
        if (!is_k) begin
          if (n == 0) dut_dllp_type = sym;
          if (n == 2) dut_dllp_b2 = sym;
          if (n == 3) dut_dllp_b3 = sym;
          n++;
        end
        if (is_k || (n > 6)) begin
          fc_note_dut_dllp(dut_dllp_type);
          if ((dut_dllp_type == 8'h00) && end_pad_v && !end_pad_arm) begin
            logic [11:0] a;
            a = {dut_dllp_b2[3:0], dut_dllp_b3};
            if (12'(a - end_pad_seq) < 12'd2048) begin
              `uvm_error(get_type_name(), $sformatf("DUT Acked %0d, covering TLP %0d sent with its END as PAD (a framing error, 4.2.2.3.3)", a, end_pad_seq))
              end_pad_v = 1'b0;
            end
          end
          if (dut_dllp_type == rivet_pkg::RIVET_DLLP_TYPE_NAK) begin
            dut_nak_seen = 1'b1;
            st_nak_rx++;
            stats_dirty = 1'b1;
          end
          dut_dllp_type = 8'h00;
          st = 0;
        end
      end else begin
        st = 0;
      end
    end
  endfunction

  logic [31:0] g3_lcrc, g3_lcrc_got;
  bit          g3_eds;          // the last DW was EDS
  bit          g3_in_ds;        // the DUT is in a data stream
  logic [31:0] g3_dw;
  int unsigned g3_dw_n;
  // SKP ordered sets at a block rate, this many blocks apart (0 = none).
  int unsigned g3_skp_blocks, g3_skp_cnt;
  bit          g3_hold;         // no new packet: a SKP is due
  bit          g3_eds_sent, g3_skp_now;
  // peer_sdp_bad_go: one bad SDP token. The DUT must go to Recovery; the
  // partner follows once it sees the DUT's training sets.
  bit          g3_bad_arm, g3_rec, g3_dut_ts;

  // 128b/130b data stream, one DW at a time (Base 4.0, 4.2.2.3). A token
  // starts wherever the last packet ended; payload that looks like one is
  // data. st: 0 token, 3 TLP body, 4 second DW of a DLLP.
  function automatic void dut_note_g3(
      input logic [31:0] dw,
      inout int unsigned st,
      inout int unsigned n,
      inout int unsigned left,
      inout logic [7:0]  b0,
      inout logic [7:0]  b1,
      inout bit          pending,
      inout logic [11:0] seq,
      inout int unsigned tlp_ends
  );
    g3_eds = 1'b0;
    if (st == 0) begin
      if (dw == 32'h0) begin
        // Logical Idle
      end else if (dw == 32'h0090_801F) begin
        g3_eds = 1'b1;
      end else if (dw[15:0] == 16'hACF0) begin
        fc_note_dut_dllp(dw[23:16]);
        st = 4;
      end else if (dw[3:0] == 4'hF) begin
        int unsigned len;
        len = {dw[14:8], dw[7:4]};
        if ((dw !== rivet_axi_tlp_util::stp_token(len, {dw[19:16], dw[31:24]})) || (len < 5))
          `uvm_error(get_type_name(), $sformatf("DUT STP token %08h: bad parity, FCRC, or length %0d", dw, len))
        else begin
          // DLL bytes: the sequence number, then what follows the token.
          st      = 3;
          left    = 4 * len - 2;
          n       = 2;
          b0      = {4'h0, dw[19:16]};
          b1      = dw[31:24];
          g3_lcrc = rivet_pkg::rivet_crc32_fold(32'hFFFF_FFFF, {48'h0, b1, b0}, 4'd2);
        end
      end else
        `uvm_error(get_type_name(), $sformatf("DUT sent %08h where a framing token starts", dw))
    end else if (st == 3) begin
      for (int unsigned i = 0; i < 4; i++) begin
        logic [7:0] sym;
        sym = dw[8*i +: 8];
        if (n == 2) seen_fmt = sym;
        else if (n == 8) seen_tag = sym;
        if ((n + 4) < left) g3_lcrc = rivet_pkg::rivet_crc32_fold(g3_lcrc, {56'h0, sym}, 4'd1);
        else                g3_lcrc_got = {sym, g3_lcrc_got[31:8]};
        n++;
      end
      if (n >= left) begin
        logic [11:0] rx_seq;
        bit          dup;
        rx_seq = {b0[3:0], b1};
        st     = 0;
        // Every TLP the DUT sends, replays too, carries a good LCRC
        // (3.5.2.1). A bad one is not acknowledged.
        dup = dut_seq_any && (12'(dut_max_seq - rx_seq) < 12'd2048);
        if (g3_lcrc_got !== ~g3_lcrc) begin
          `uvm_error(get_type_name(),
                     $sformatf("DUT TLP %0d (%s) with a bad LCRC %08h (expected %08h), %0d bytes", rx_seq,
                               dup ? "a replay" : "first sent",
                               g3_lcrc_got, ~g3_lcrc, left))
        end else begin
          // Only the next expected number is accepted; one already seen is a
          // replay. The ACK names the last accepted one.
          bit acc;
          acc = (rx_seq == dut_next_seq);
          if (dup) begin
            st_dut_dup++;
            uvm_config_db#(bit)::set(null, "*", "peer_ack_drop_until_dup", 1'b0);
          end else begin
            dut_max_seq = rx_seq;
            dut_seq_any = 1'b1;
          end
          if (acc) begin
            dut_next_seq = dut_next_seq + 12'd1;
            st_rx_accepted++;
          end
          stats_dirty = 1'b1;
          seq     = dut_next_seq - 12'd1;
          pending = 1'b1;
          // Only reads are owed a completion: MemRd32 (0x00) or MemRd64 (0x20).
          // A Cpl from the DUT has no data either, but it answers the partner,
          // and an MSI or other MemWr is posted. A replayed copy of a read the
          // partner already took is not owed a second one.
          if (acc && ((seen_fmt == 8'h00) || (seen_fmt == 8'h20))) begin
            req_tag_q.push_back(seen_tag);
            tlp_ends++;
          end
        end
      end
    end else begin
      st = 0;
    end
  endfunction


  function automatic rivet_pkg::rivet_dllp_fc_kind_e fc_kind_at(input int unsigned idx);
    case (idx)
      0: return rivet_pkg::RIVET_DLLP_FC_INIT1_P;
      1: return rivet_pkg::RIVET_DLLP_FC_INIT1_NP;
      2: return rivet_pkg::RIVET_DLLP_FC_INIT1_CPL;
      3: return rivet_pkg::RIVET_DLLP_FC_INIT2_P;
      4: return rivet_pkg::RIVET_DLLP_FC_INIT2_NP;
      5: return rivet_pkg::RIVET_DLLP_FC_INIT2_CPL;
      6: return rivet_pkg::RIVET_DLLP_FC_UPDATE_P;
      7: return rivet_pkg::RIVET_DLLP_FC_UPDATE_NP;
      default: return rivet_pkg::RIVET_DLLP_FC_UPDATE_CPL;
    endcase
  endfunction

  function automatic void peer_fc_credits(
      input  rivet_pkg::rivet_dllp_fc_kind_e kind,
      output logic [7:0]  hdr,
      output logic [11:0] data);
    if (perf_rc) begin
      hdr  = 8'h00;
      data = 12'h000;
      return;
    end
    begin
      int unsigned     c;
      longint unsigned h, d;
      c = fc_cls_of(kind);
      h = fc_init_h[c];
      d = fc_init_d[c];
      // 0 stays 0: an infinite class never becomes finite.
      if (!fc_is_init(kind)) begin
        if (h != 0) h += fc_ret_h[c];
        if (d != 0) d += fc_ret_d[c];
      end
      hdr  = h[7:0];
      data = d[11:0];
    end
  endfunction

  function void publish_peer_fc(rivet_pkg::rivet_dllp_fc_kind_e kind,
                                logic [7:0] hdr, logic [11:0] data);
    rivet_dllp_item item;
    item = rivet_dllp_item::type_id::create("dllp_peer");
    item.from_dut = 1'b0;
    item.crc_ok   = 1'b1;
    item.is_fc    = 1'b1;
    item.fc_kind  = kind;
    item.vc       = 3'd0;
    item.hdr_fc   = hdr;
    item.data_fc  = data;
    item.type_byte = rivet_pkg::rivet_dllp_fc_type_byte(kind, 3'd0);
    dllp_ap.write(item);
  endfunction

  // One 16-byte Gen3 block on every lane. rxstart_block is 2'b01 on the first
  // word only. A bubble holds rxdata_valid low and must not enter the stream.
  // Gen2 tests must not call this.
  task automatic drive_gen3_block(
      input logic [1:0] sync_hdr,
      input bit         bubble,
      input logic [7:0] base,
      input logic [1:0] start_sel = 2'b01
  );
    int unsigned w, l, b;
    int unsigned nwords;
    logic [63:0] word;
    localparam int unsigned PW = `RIVET_TB_PIPE_W;
    nwords = 128 / PW;
    for (w = 0; w < nwords; w++) begin
      @(posedge vif.pclk);
      word = '0;
      for (b = 0; b < (PW/8); b++)
        word[8*b +: 8] = base + 8'(w*(PW/8) + b);
      for (l = 0; l < lanes; l++) begin
        vif.rxdata[l*PW +: PW]       <= word[PW-1:0];
        vif.rxdatak[l*2 +: 2]        <= 2'b00;
        vif.rxdata_valid[l]          <= 1'b1;
        vif.rxstart_block[l*2 +: 2]  <= (w == 0) ? start_sel : 2'b00;
        vif.rxsync_header[l*2 +: 2]  <= (w == 0) ? sync_hdr : 2'b00;
        vif.rxelecidle[l]            <= 1'b1;
        vif.rxvalid[l]               <= 1'b0;
      end
      if (bubble && (w == 0)) begin
        @(posedge vif.pclk);
        for (l = 0; l < lanes; l++) begin
          vif.rxdata_valid[l]         <= 1'b0;
          vif.rxdata[l*PW +: PW]      <= {PW{1'b1}};
          vif.rxstart_block[l*2 +: 2] <= 2'b00;
        end
      end
    end
    @(posedge vif.pclk);
    vif.rxdata_valid  <= '0;
    vif.rxstart_block <= '0;
    vif.rxsync_header <= '0;
  endtask

  // An EIEOS block, then n Gen3 TS1 blocks on every lane. Gen2 tests must not
  // call this.
  task automatic drive_gen3_ts1(
      input logic [7:0]  link_num,
      input logic [7:0]  rate_id,
      input int unsigned n
  );
    localparam int unsigned PW = `RIVET_TB_PIPE_W;
    rivet_blk_enc enc [];
    enc = new[lanes];
    foreach (enc[l]) enc[l] = new(l);
    for (int unsigned b = 0; b <= n; b++) begin
      for (int unsigned w = 0; w < 4; w++) begin
        @(posedge vif.pclk);
        for (int unsigned l = 0; l < lanes; l++) begin
          vif.rxdata[l*PW +: PW]      <= '0;
          for (int unsigned i = 0; i < 4; i++) begin
            logic [7:0] sym;
            sym = gen3_ts_byte(4*w + i, 1'b0, 8'(l), 32'h0, rate_id);
            if (4*w + i == 1) sym = link_num;
            vif.rxdata[l*PW + 8*i +: 8] <=
                enc[l].sym((b == 0) ? BLK_EIEOS : BLK_TS1, 4*w + i, sym, 1'b0);
          end
          vif.rxdatak[l*2 +: 2]       <= 2'b00;
          vif.rxdata_valid[l]         <= 1'b1;
          vif.rxstart_block[l*2 +: 2] <= (w == 0) ? 2'b01 : 2'b00;
          vif.rxsync_header[l*2 +: 2] <= (w == 0) ? HDR_OS : 2'b00;
          vif.rxelecidle[l]           <= 1'b1;
          vif.rxvalid[l]              <= 1'b0;
        end
      end
    end
    @(posedge vif.pclk);
    vif.rxdata_valid  <= '0;
    vif.rxstart_block <= '0;
    vif.rxsync_header <= '0;
  endtask

  task run_phase(uvm_phase phase);
    peer_phase_e phase_q;
    logic [4:0]  peer_ptr;
    logic [11:0] phase_sets;
    logic [7:0]  idle_seen;
    logic [3:0]  detect_cnt;
    logic        detect_ack;
    logic        txdetectrx_d;
    // The link has trained since the last receiver detection: a DUT
    // transmitter idle in P0 (Recovery.Speed) then resumes numbered TS1s.
    bit          peer_trained;
    logic        peer_active;
    logic [15:0] peer_lfsr[];
    logic        dut_tx_ts1, dut_tx_ts2, dut_tx_k, dut_tx_com, dut_tx_data_only;
    logic        dut_tx_ts1_all, dut_tx_ts2_all;   // identifier on every live lane, both symbols
    logic        send_ts2, send_link_pad, send_lane_pad, send_os;
    logic [8:0]  peer_tmp;
    logic [7:0]  peer_out;
    int unsigned l, s;
    int unsigned fc_idx, fc_sym, fc_gap_left;
    logic [47:0] fc_wire;
    logic [7:0]  fc_hdr;
    logic [11:0] fc_data;
    rivet_pkg::rivet_dllp_fc_kind_e fc_kind;
    bit          fc_sending;
    logic [8:0]  fc_sym9;
    bit          tlp_sending;
    bit          ack_inflight;
    bit          ack_pending;
    logic [11:0] ack_seq;
    logic [15:0] dut_lfsr[];
    int unsigned parse_st;
    int unsigned parse_n;
    int unsigned g3_left;
    logic [7:0]  seq_b0, seq_b1;
    int unsigned ack_n;
    bit          tlp_memrd_done;
    bit          tlp_cpld_done;
    int unsigned tlp_seq;
    bit          recovery_go;
    bit          recovery_pulse;
    logic [2:0]  last_rate;
    int unsigned rate_ack_left;
    logic [7:0]  peer_rate_byte;
    logic [7:0]  peer_train_byte;
    bit          hot_reset_go;
    bit          disable_go;
    bit          tc_hold;   // peer_tc_now: keep sending TS1s with the bit until Electrical Idle
    int unsigned dis_ei_cyc, dis_ei_left;  // peer_dis_ei_cyc: Electrical Idle time in Disabled
    bit          dis_ei_done;
    bit          rxstatus_err_go;
    int unsigned rxstatus_err_left;
    bit          tc_inject_active;
    int unsigned tlp_sym;
    int unsigned tlp_nbytes;
    logic [8*32-1:0] tlp_frame;
    logic [63:0] tlp_b0, tlp_b1;
    logic [8:0]  tlp_sym9;
    logic [7:0]  cpld_mem[0:4127];
    bit          tlp_large;
    int unsigned cpld_owed;
    int unsigned skp_interval;  // symbols between SKP ordered sets, 0 = none
    int unsigned dut_skp_gap;   // DUT TX symbol times since its last SKP (training)
    bit          dut_skp_err;
    int unsigned dut_eios_run;  // whole EIOSs the DUT sent in a row (lane 0)
    int unsigned dut_ts_pos;    // DUT TS on lane 0: Symbol index after COM
    logic [7:0]  dut_ts_rate;   // its Rate ID (Symbol 4)
    bit          dut_ts1_spd;   // a DUT TS1 with speed_change since L0
    logic [7:0]  dut_ts_tc;     // DUT TS on lane 0: Training Control
    int unsigned dut_dis_ts1;   // DUT TS1s in a row with Disable Link, lane 0
    int unsigned dut_ts1_run;   // DUT TS1s in a row, lane 0; published at its next TS2
    bit          dut_spd_err;
    int unsigned dut_eios_pos;  // symbols into the EIOS in progress, 0 outside
    bit          dut_ei_q;      // lane 0 TxElecIdle last cycle
    int unsigned skp_cnt;
    int unsigned skp_left;      // pclk cycles of SKP ordered set still to send
    int unsigned tlp_ends;
    bit          cpld_auto;
    int unsigned g3_off;
    int unsigned g3_sets;
    bit          g3_speed;
    int unsigned com_hold;
    // 128b/130b, both directions (tb/common/rivet_blk_model_pkg.sv). The
    // decoder checks every symbol the DUT sends against the standard.
    rivet_blk_enc g3_enc[];
    rivet_blk_dec g3_dec[];
    logic [7:0]  g3_dut[0:3][0:7];   // DUT symbols of this cycle, descrambled
    bit          g3_dut_v;           // and valid
    blk_kind_e   g3_kind;            // block this side is sending
    bit          g3_tx_ds;           // in a data stream
    bit          g3_eie_need;        // the next TS needs an EIEOS before it
    int unsigned g3_ts_run;          // TS sets since the last EIEOS
    bit          g3_stop;            // the data stream must end before the TSs
    logic [7:0]  g3_plain[0:3][0:7];
    bit          g3_frame_beat;
    rivet_blk_pace g3_pace;       // the PHY's side of the DUT transmitter
    int unsigned g3_rx_words;     // sent since the last pause, 64 at most
    bit          g3_pause;        // RxDataValid low in this cycle
    bit          g3_wire;
    int unsigned g3_ns;
    int unsigned g3_tx_off;
    int unsigned g3_up_ph;
    int unsigned g3_up_blk;
    bit          g3_saw_ts2;
    // Link equalization (tb/common/rivet_eq_model_pkg.sv): once after each
    // change to a new block rate, before the walk of TS1s, TS2s and data.
    rivet_eq_partner g3_eq;
    logic [2:0]  g3_eq_rate;         // the rate it was done for
    bit          g3_in_eq;
    bit          g3_eq_reqs;
    int          g3_eq_errs;
    logic [31:0] g3_dut_eq[0:3];     // Symbols 6 to 9 of the DUT's TS
    bit          g3_tx_is_ts;
    bit          g3_dir;
    int unsigned g3_dir_blk;
    logic [7:0]  g3_dut_id;

    if (!enable) return;

    if (gen3_block_only) begin
      wait (vif.preset_n === 1'b1);
      vif.rxdata        <= '0;
      vif.rxdatak       <= '0;
      vif.rxdata_valid  <= '0;
      vif.rxstart_block <= '0;
      vif.rxsync_header <= '0;
      vif.rxvalid       <= '0;
      vif.rxelecidle    <= '1;
      vif.rxstatus      <= '0;
      vif.phystatus     <= '0;
      return;
    end

    perf_rc = 1'b0;
    void'(uvm_config_db#(bit)::get(null, "*", "peer_perf_rc", perf_rc));
    void'(uvm_config_db#(bit)::get(this, "", "peer_ack_enable", ack_enable));
    last_frame = '0; last_frame_n = 0; good_frame = '0; good_frame_n = 0;
    resend_armed = 1'b0; dut_dllp_type = 8'h00; dut_nak_seen = 1'b0;
    dut_next_seq = '0; dut_max_seq = '0; dut_seq_any = 1'b0;
    st_nak_rx = 0; st_nak_tx = 0; st_resent = 0; st_dut_dup = 0;
    st_err_cor = 0; st_err_nf = 0; st_err_fatal = 0;
    peer_cyc = 0; last_ack_cyc = 0; last_train_cyc = 0; last_ack_seq = 12'hFFF;
    rpl_nak = 1'b0; rpl_run = 1'b0; st_rpl_timed = 0;
    rpl_noprog = 0; rpl_ts_since = 1'b0; rpl_prev_seq = 12'h000;
    st_ack_dropped = 0; st_lcrc_bad = 0; st_seq_dup = 0; st_rx_accepted = 0;
    publish_stats();
    stats_dirty = 1'b0;
    peer_lfsr = new[lanes];
    dut_lfsr  = new[lanes];
    g3_enc     = new[lanes];
    g3_dec     = new[lanes];
    for (l = 0; l < lanes; l++) begin
      automatic int num;
      num = (peer_lane_reverse && (l < peer_lanes)) ? (peer_lanes - 1 - l) : l;
      g3_enc[l] = new(num);
      g3_dec[l] = new(num);
    end
    g3_pace = new();
    g3_eq          = new();
    g3_eq.lanes    = peer_lanes;
    g3_eq.upstream = peer_upstream;
    g3_eq.dut_p    = int'(PEER_EQ_TS2[6:3]);
    g3_eq_reqs     = 1'b0;
    void'(uvm_config_db#(bit)::get(this, "", "peer_eq_reqs", g3_eq_reqs));
    if (g3_eq_reqs) begin
      // A preset, coefficients, coefficients and a preset to reject, a preset.
      g3_eq.reqs.push_back('{use_p: 1'b1, p: 4'd7,  k: '0});
      g3_eq.reqs.push_back('{use_p: 1'b0, p: 4'd0,  k: '{post: 6'd6, main: 6'd30, pre: 6'd4}});
      g3_eq.reqs.push_back('{use_p: 1'b0, p: 4'd0,  k: '{post: 6'd4, main: 6'd25, pre: 6'd11}});
      g3_eq.reqs.push_back('{use_p: 1'b1, p: 4'd12, k: '0});
      g3_eq.reqs.push_back('{use_p: 1'b1, p: 4'd8,  k: '0});
    end
    g3_eq.reset();
    g3_eq_rate = 3'd0;
    g3_eq_errs = 0;
    g3_in_eq   = 1'b0;
    g3_rx_words = 0;
    g3_pause    = 1'b0;
    wait (vif.preset_n === 1'b1);

    phase_q      = P_TS1_PAD;
    peer_ptr     = '0;
    phase_sets   = '0;
    idle_seen    = '0;
    detect_cnt   = '0;
    detect_ack   = 1'b0;
    txdetectrx_d = 1'b0;
    peer_active  = 1'b0;
    peer_trained = 1'b0;
    fc_idx = 0; fc_sym = 0; fc_gap_left = 0; fc_wire = '0; fc_sending = 1'b0;
    tlp_sending = 1'b0; tlp_memrd_done = 1'b0; tlp_cpld_done = 1'b0;
    tlp_seq = 0;
    tlp_sym = 0; tlp_nbytes = 0; tlp_frame = '0;
    recovery_go = 1'b0; recovery_pulse = 1'b0;
    last_rate = 3'd0; rate_ack_left = 0; peer_rate_byte = PEER_RATE;
    g3_off = 0; g3_sets = 0; g3_speed = 1'b0; com_hold = 0; g3_frame_beat = 1'b0;
    g3_kind = BLK_NONE; g3_tx_ds = 1'b0; g3_eie_need = 1'b1; g3_ts_run = 0;
    g3_stop = 1'b0; g3_dut_v = 1'b0;
    g3_tx_off = 0; g3_up_ph = 0; g3_up_blk = 0;
    g3_saw_ts2 = 1'b0;
    g3_tx_is_ts = 1'b0; g3_dir = 1'b0; g3_dir_blk = 0;
    g3_dut_eq = '{default: '0}; g3_dut_id = 8'h00;
    peer_train_byte = 8'h00; hot_reset_go = 1'b0; disable_go = 1'b0;
    tc_hold = 1'b0;
    dis_ei_cyc = 0; dis_ei_left = 0; dis_ei_done = 1'b0;
    tc_inject_active = 1'b0;
    rxstatus_err_go = 1'b0; rxstatus_err_left = 0;
    for (l = 0; l < lanes; l++) begin
      peer_lfsr[l] = 16'hFFFF;
      dut_lfsr[l]  = 16'hFFFF;
    end
    parse_st = 0; parse_n = 0; g3_left = 0; seq_b0 = '0; seq_b1 = '0;
    ack_pending = 1'b0; ack_inflight = 1'b0; ack_seq = '0; ack_n = 0;

    vif.rxdata        <= '0;
    vif.rxdatak       <= '0;
    vif.rxdata_valid  <= '0;
    vif.rxstart_block <= '0;
    vif.rxsync_header <= '0;
    vif.rxvalid       <= '0;
    vif.rxelecidle    <= '1;
    vif.rxstatus      <= '0;
    vif.phystatus     <= '0;
    vif.phystatus_rst <= '0;

    tlp_large = 1'b0;
    cpld_owed = 0;
    skp_interval = 0;
    dut_skp_gap  = 0;
    dut_skp_err  = 1'b0;
    dut_eios_run = 0;
    dut_eios_pos = 0;
    dut_ei_q     = 1'b1;
    dut_ts_pos = 0; dut_ts_rate = 8'h00; dut_ts1_spd = 1'b0; dut_spd_err = 1'b0;
    dut_ts_tc = 8'h00; dut_dis_ts1 = 0; dut_ts1_run = 0;
    void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_skp_interval", skp_interval));
    g3_skp_blocks = 370;        // 370 to 375 blocks apart (4.2.7.3)
    void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_g3_skp_blocks", g3_skp_blocks));
    g3_hold = 1'b0; g3_eds_sent = 1'b0; g3_skp_now = 1'b0; g3_skp_cnt = 0;
    g3_bad_arm = 1'b0; g3_rec = 1'b0; g3_dut_ts = 1'b0;
    g3_in_ds = 1'b0; g3_eds = 1'b0; g3_dw_n = 0;
    skp_cnt  = 0;
    skp_left = 0;
    st_skp_sent = 0;
    st_cpld_auto = 0;
    tlp_ends  = 0;

    forever begin
      peer_cyc++;
      if (phase_q != P_IDLE) begin
        last_train_cyc = peer_cyc;
        rpl_ts_since   = 1'b1;
      end
      @(posedge vif.pclk);
      // peer_dis_ei_cyc: a Downstream Port in Disabled. Once the DUT goes
      // electrically idle after the Disable bit, this side is idle too for
      // that many PCLKs, then leaves Electrical Idle for its own Detect and
      // Polling (4.2.6.9).
      if (tc_inject_active && disable_link_enable && !dis_ei_done &&
          (vif.txelecidle == '1) && (vif.powerdown != 2'b01)) begin
        void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_dis_ei_cyc", dis_ei_cyc));
        dis_ei_left = dis_ei_cyc;
        dis_ei_done = (dis_ei_cyc != 0);
      end
      if (dis_ei_left != 0) begin
        dis_ei_left--;
        vif.rxelecidle   <= '1;
        vif.rxvalid      <= '0;
        vif.rxdata       <= '0;
        vif.rxdatak      <= '0;
        vif.rxdata_valid <= '0;
        vif.rxstatus     <= '0;
        vif.phystatus    <= '0;
        continue;
      end
      g3_frame_beat = 1'b0;
      // Gen3 is four symbols. Gen4 is eight. Both use 128b/130b tokens.
      g3_wire = (peer_gen3 && (vif.rate == 3'd2)) ||
                (peer_gen4 && ((vif.rate == 3'd2) || (vif.rate == 3'd3)));
      g3_ns   = (vif.rate == 3'd3) ? 8 : (g3_wire ? 4 : 2);
      // The PHY has no word for the MAC in one of 65 cycles, as it takes none.
      g3_pause = g3_wire && (g3_rx_words == 64);
      if (!g3_wire || (vif.txelecidle == '1)) g3_pace.restart();
      else void'(g3_pace.cycle(vif.txdata_valid != '0));
      while (g3_pace.errs.size() != 0)
        `uvm_error(get_type_name(), {"DUT pacing: ", g3_pace.errs.pop_front()})
      for (l = 0; l < 4; l++)
        for (s = 0; s < 8; s++)
          g3_plain[l][s] = 8'h00;

      // DUT blocks: check and descramble them.
      g3_dut_v = 1'b0;
      if (g3_wire && (vif.txelecidle != '1) && (vif.txdata_valid != '0)) begin
        automatic logic [31:0] last_dw;
        g3_dut_v = 1'b1;
        for (l = 0; l < peer_lanes; l++)
          for (s = 0; s < g3_ns; s++)
            g3_dut[l][s] = g3_dec[l].sym((s == 0) && vif.txstart_block[l], vif.txsync_header[2*l +: 2],
                                         vif.txdata[l*PW + 8*s +: 8], vif.rate == 3'd3);
        for (int unsigned i = 0; i < 4; i++) begin
          automatic int unsigned n;
          n = g3_ns * peer_lanes - 4 + i;
          last_dw[8*i +: 8] = g3_dut[n % peer_lanes][n / peer_lanes];
        end
        for (l = 0; l < peer_lanes; l++) begin
          g3_dec[l].eds = (g3_dec[l].kind == BLK_DATA) && (g3_dec[l].idx == 16) &&
                          (last_dw == 32'h0090_801F);
          while (g3_dec[l].errs.size() != 0)
            `uvm_error(get_type_name(), {"DUT 128b/130b: ", g3_dec[l].errs.pop_front()})
        end
      end else if (!g3_wire || (vif.txelecidle == '1))
        for (l = 0; l < lanes; l++) g3_dec[l].restart();
      cpld_auto = 1'b0;
      void'(uvm_config_db#(bit)::get(null, "*", "peer_cpld_auto", cpld_auto));

      dut_tx_ts1 = 1'b0;
      dut_tx_ts2 = 1'b0;
      dut_tx_k   = 1'b0;
      dut_tx_com = 1'b0;
      // Only wire-live peer lanes; DUT EI on unused lanes after width narrow.
      // A scrambled TLP byte can equal the TS identifier. Recovery is COM
      // plus that identifier in the same cycle; a bare identifier is not.
      for (l = 0; l < peer_lanes; l++) begin
        if (vif.txelecidle[l]) continue;
        for (s = 0; s < 2; s++) begin
          if (vif.txdatak[2*l + s]) begin
            dut_tx_k = 1'b1;
            if (vif.txdata[l*PW + 8*s +: 8] == SYM_COM) dut_tx_com = 1'b1;
          end else begin
            if (vif.txdata[l*PW + 8*s +: 8] == SYM_TS1_ID) dut_tx_ts1 = 1'b1;
            if (vif.txdata[l*PW + 8*s +: 8] == SYM_TS2_ID) dut_tx_ts2 = 1'b1;
          end
        end
      end
      // A TS carries its identifier in ten unscrambled symbols on every lane,
      // so some cycle shows it in both symbols of all live lanes. Scrambled
      // TLP data matches that by chance about once in 2^64 cycles at x4.
      dut_tx_ts1_all = 1'b1;
      dut_tx_ts2_all = 1'b1;
      for (l = 0; l < peer_lanes; l++) begin
        if (vif.txelecidle[l]) continue;
        for (s = 0; s < 2; s++) begin
          if (vif.txdatak[2*l + s] || (vif.txdata[l*PW + 8*s +: 8] != SYM_TS1_ID)) dut_tx_ts1_all = 1'b0;
          if (vif.txdatak[2*l + s] || (vif.txdata[l*PW + 8*s +: 8] != SYM_TS2_ID)) dut_tx_ts2_all = 1'b0;
        end
      end
      dut_tx_data_only = !dut_tx_k && !dut_tx_ts1 && !dut_tx_ts2;
      if (dut_tx_data_only) begin
        for (l = 0; l < peer_lanes; l++) begin
          if (vif.txelecidle[l]) dut_tx_data_only = 1'b0;
        end
      end

      // The DUT schedules SKP every 1180-1538 Symbol Times while it trains
      // too (Base 4.2.7.3), a TS in progress finishing first. 8b/10b only;
      // L0 is left out, where a TLP in progress may delay a SKP further.
      if (g3_wire || (phase_q == P_IDLE) || vif.txelecidle[0]) begin
        dut_skp_gap = 0;
      end else begin
        for (s = 0; s < 2; s++) begin
          if (vif.txdatak[s] && (vif.txdata[8*s +: 8] == 8'h1C))
            dut_skp_gap = 0;
          else
            dut_skp_gap++;
        end
        if ((dut_skp_gap > 1538 + 16) && !dut_skp_err) begin
          dut_skp_err = 1'b1;
          `uvm_error(get_type_name(),
                     $sformatf("DUT sent no SKP for %0d Symbol Times while training (at most 1538)",
                               dut_skp_gap))
        end
      end

      // Electrical Idle follows whole EIOSs: one at 2.5 GT/s, two at
      // 5.0 GT/s (Base 4.2.4.2). 8b/10b, lane 0, 16-bit PIPE (two symbols).
      if (!g3_wire && (PW == 16)) begin
        if (!dut_ei_q && vif.txelecidle[0] && (phase_q != P_IDLE)) begin
          if (dut_eios_pos != 0)
            `uvm_error(get_type_name(), $sformatf("DUT cut an EIOS short after %0d symbols: Electrical Idle", dut_eios_pos))
          else if (dut_eios_run < ((vif.rate == 3'd1) ? 2 : 1))
            `uvm_error(get_type_name(), $sformatf("DUT sent %0d whole EIOS before Electrical Idle at rate %0d",
                                                  dut_eios_run, vif.rate))
        end
        if (!vif.txelecidle[0]) begin
          for (s = 0; s < 2; s++) begin
            if (vif.txdatak[s] && (vif.txdata[8*s +: 8] == SYM_COM)) begin
              if (dut_eios_pos != 0) dut_eios_run = 0;
              dut_eios_pos = 1;
            end else if (vif.txdatak[s] && (vif.txdata[8*s +: 8] == 8'h7C) &&
                         (dut_eios_pos != 0)) begin
              dut_eios_pos++;
              if (dut_eios_pos == 4) begin
                dut_eios_run++;
                dut_eios_pos = 0;
              end
            end else begin
              dut_eios_run = 0;
              dut_eios_pos = 0;
            end
          end
        end else begin
          dut_eios_run = 0;
          dut_eios_pos = 0;
        end
      end
      // A speed change starts in Recovery.RcvrLock: the DUT sets speed_change
      // in its TS1s before any TS2 carries it (4.2.6.4.1). 8b/10b, lane 0.
      if (!g3_wire && (PW == 16)) begin
        if (phase_q == P_IDLE) dut_ts1_spd = 1'b0;
        for (s = 0; s < 2; s++) begin
          if (vif.txdatak[s] && (vif.txdata[8*s +: 8] == SYM_COM)) begin
            dut_ts_pos = 0;
          end else if (dut_ts_pos < 15) begin
            dut_ts_pos++;
            if (dut_ts_pos == 4) dut_ts_rate = vif.txdata[8*s +: 8];
            if (dut_ts_pos == 5) dut_ts_tc = vif.txdata[8*s +: 8];
            if ((dut_ts_pos == 6) && !vif.txdatak[s] && (vif.txdata[8*s +: 8] == SYM_TS1_ID))
              dut_dis_ts1 = dut_ts_tc[1] ? dut_dis_ts1 + 1 : 0;
            if ((dut_ts_pos == 6) && !vif.txdatak[s]) begin
              if (vif.txdata[8*s +: 8] == SYM_TS1_ID)
                dut_ts1_run++;
              else if (vif.txdata[8*s +: 8] == SYM_TS2_ID) begin
                if (dut_ts1_run != 0)
                  uvm_config_db#(int unsigned)::set(null, "*", "peer_dut_ts1_run", dut_ts1_run);
                dut_ts1_run = 0;
              end
            end
            if ((dut_ts_pos == 6) && !vif.txdatak[s] && dut_ts_rate[7]) begin
              if (vif.txdata[8*s +: 8] == SYM_TS1_ID)
                dut_ts1_spd = 1'b1;
              else if ((vif.txdata[8*s +: 8] == SYM_TS2_ID) && !dut_ts1_spd && !dut_spd_err) begin
                dut_spd_err = 1'b1;
                `uvm_error(get_type_name(),
                           "DUT set speed_change in a TS2 and in none of its TS1s before it (4.2.6.4.1)")
              end
            end
          end
        end
      end
      // An Upstream Port in Disabled sends 16 to 32 TS1s with Disable Link,
      // then its EIOS (4.2.6.9). Checked where the DUT goes idle after the
      // partner's Disable bit.
      if (!g3_wire && (PW == 16) && !dut_ei_q && vif.txelecidle[0] &&
          (vif.powerdown != 2'b01)) begin
        if (tc_inject_active && disable_link_enable && !peer_upstream &&
            ((dut_dis_ts1 < 16) || (dut_dis_ts1 > 32)))
          `uvm_error(get_type_name(),
                     $sformatf("DUT sent %0d TS1s with Disable Link before Electrical Idle, 16 to 32 expected (4.2.6.9)", dut_dis_ts1))
        dut_dis_ts1 = 0;
      end
      dut_ei_q = vif.txelecidle[0];

      send_ts2      = (phase_q == P_TS2_PAD) || (phase_q == P_TS2_CFG);
      send_link_pad = (phase_q == P_TS1_PAD) || (phase_q == P_TS2_PAD);
      send_lane_pad = (phase_q != P_TS1_LANE) && (phase_q != P_TS2_CFG);
      send_os       = peer_active && (phase_q != P_IDLE);
      // Advertise Gen2, or 8 GT/s when peer_gen3. Speed-change bit in Recovery TS.
      peer_rate_byte = peer_gen4 ? 8'h1E : (peer_gen3 ? 8'h0E : PEER_RATE);
      // peer_adv_gen1: advertise 2.5 GT/s only (a downshift, 4.2.6.4.3).
      begin
        bit adv_g1;
        adv_g1 = 1'b0;
        void'(uvm_config_db#(bit)::get(null, "*", "peer_adv_gen1", adv_g1));
        if (adv_g1) peer_rate_byte = 8'h02;
      end
      if ((speed_change_enable || peer_gen3 || peer_gen4) && send_os && !send_link_pad && !plain_rec)
        peer_rate_byte = peer_rate_byte | 8'h80;
      peer_train_byte = 8'h00;
      if (tc_inject_active && send_os && !send_link_pad) begin
        if (hot_reset_enable)
          peer_train_byte[0] = 1'b1;
        if (disable_link_enable)
          peer_train_byte[1] = 1'b1;
      end

      vif.phystatus <= '0;
      vif.rxstatus  <= '0;

      // PIPE rate-change ack: pulse PhyStatus after MAC updates Rate.
      if (vif.rate !== last_rate) begin
        if (detect_ack && (vif.rate != 3'd0 || last_rate != 3'd0))
          rate_ack_left = 4;
        last_rate = vif.rate;
        // The DUT may start the speed change before this side acts on
        // peer_recovery_go. That Recovery is the one asked for.
        begin
          bit go;
          go = 1'b0;
          void'(uvm_config_db#(bit)::get(null, "*", "peer_recovery_go", go));
          if (go) begin
            uvm_config_db#(bit)::set(null, "*", "peer_recovery_go", 1'b0);
            uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b1);
          end
        end
      end
      if (rate_ack_left != 0) begin
        for (l = 0; l < lanes; l++) vif.phystatus[l] <= 1'b1;
        rate_ack_left = rate_ack_left - 1;
      end

      if (vif.txdetectrx && !txdetectrx_d) begin
        detect_cnt = '0;
        detect_ack = 1'b0;
      end else if (vif.txdetectrx && (vif.powerdown == 2'b10) && !detect_ack) begin
        detect_cnt = detect_cnt + 4'd1;
        if (detect_cnt == 4'd4) begin
          detect_ack    = 1'b1;
          // Receiver detect: the link went down. Data link state starts over.
          fc_idx       = 0;
          tlp_seq      = 0;
          dut_fc1_seen = '0; dut_fc2_seen = '0;
          fc_g3_r1 = 0; fc_g3_r2 = 0;
          dut_next_seq = '0; dut_max_seq = '0; dut_seq_any = 1'b0;
          fc_link_down();
          vif.phystatus <= '1;
          for (l = 0; l < lanes; l++) vif.rxstatus[3*l +: 3] <= 3'b011;
        end
      end
      txdetectrx_d = vif.txdetectrx;
      if (vif.txdetectrx)     peer_trained = 1'b0;
      else if (phase_q == P_IDLE) peer_trained = 1'b1;

      if (detect_ack) begin
        peer_active    = 1'b1;
        // One-cycle RxValid drop forces DUT L0 → Recovery.RcvrLock.
        // Hot Reset / Disable Link: same pulse, then set TS training-control bits.
        recovery_go = 1'b0;
        hot_reset_go = 1'b0;
        disable_go = 1'b0;
        void'(uvm_config_db#(bit)::get(null, "*", "peer_recovery_go", recovery_go));
        void'(uvm_config_db#(bit)::get(null, "*", "peer_hot_reset_go", hot_reset_go));
        void'(uvm_config_db#(bit)::get(null, "*", "peer_disable_go", disable_go));
        // A host enters Recovery by sending TS1s (Base 4.2.6.5): no RxValid
        // drop. The peer rejoins numbered training; the DUT must leave L0 on
        // the TS alone.
        begin
          bit ts_go;
          ts_go = 1'b0;
          void'(uvm_config_db#(bit)::get(null, "*", "peer_rec_ts_go", ts_go));
          if (ts_go && (phase_q == P_IDLE) && !tlp_sending && !fc_sending) begin
            phase_q    = P_TS1_LANE;
            phase_sets = '0;
            peer_ptr   = '0;
            idle_seen  = '0;
            uvm_config_db#(bit)::set(null, "*", "peer_rec_ts_go", 1'b0);
            uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b1);
          end
        end
        // peer_tc_now: send TS1s with the Hot Reset or Disable bit at once,
        // wherever training stands: a Downstream Port directed while the
        // partner is already in Recovery.Idle (4.2.6.4.5).
        begin
          bit tc_now;
          tc_now = 1'b0;
          void'(uvm_config_db#(bit)::get(null, "*", "peer_tc_now", tc_now));
          if (tc_now && !tlp_sending && !fc_sending) begin
            tc_inject_active = 1'b1;
            tc_hold          = 1'b1;
            phase_q    = P_TS1_LANE;
            phase_sets = '0;
            peer_ptr   = '0;
            idle_seen  = '0;
            uvm_config_db#(bit)::set(null, "*", "peer_tc_now", 1'b0);
            uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b1);
          end
        end
        if ((recovery_go || hot_reset_go || disable_go) &&
            (phase_q == P_IDLE) && !recovery_pulse && (!g3_wire || g3_tx_ds)) begin
          vif.rxvalid     <= '0;
          recovery_pulse  = 1'b1;
          // Hot Reset / Disable, or a downstream port that asked for a TS
          // reply, at 8 or 16 GT/s. Byte 5 carries the peer's bit. A plain
          // speed-change recovery does not take this path.
          begin
            bit dir_ts;
            dir_ts = 1'b0;
            void'(uvm_config_db#(bit)::get(null, "*", "peer_dir_ts", dir_ts));
            if ((hot_reset_go || disable_go || dir_ts) &&
                (peer_gen3 || peer_gen4) &&
                ((vif.rate == 3'd2) || (vif.rate == 3'd3))) begin
              g3_dir     = 1'b1;
              g3_dir_blk = 0;
              g3_speed   = 1'b0;
              g3_sets    = 0;
              g3_up_ph   = 0;
              g3_up_blk  = 0;
              g3_saw_ts2 = 1'b0;
              if (dir_ts)
                uvm_config_db#(bit)::set(null, "*", "peer_dir_ts", 1'b0);
            end else if (peer_gen4 && (vif.rate == 3'd2)) begin
            // Gen3 L0 is already 128b/130b, so a DUT ordered set is not a COM.
            // Restart EQ TS with the speed-change bit for the Gen4 recovery.
            g3_speed = 1'b1;
            g3_sets  = 0;
            // Upstream slave was in logical idle at Gen3 L0. Recovery needs
            // TS2 with the speed-change bit before the rate pin becomes Gen4.
            if (peer_upstream) begin
              g3_up_ph   = 5;
              g3_up_blk  = 0;
              g3_saw_ts2 = 1'b0;
            end
            end
          end
          if (hot_reset_go || disable_go)
            tc_inject_active = 1'b1;
          begin
            bit plain;
            plain = 1'b0;
            void'(uvm_config_db#(bit)::get(null, "*", "peer_recovery_plain", plain));
            if (plain && recovery_go) begin
              plain_rec           = 1'b1;
              plain_rec_left_idle = 1'b0;
              uvm_config_db#(bit)::set(null, "*", "peer_recovery_plain", 1'b0);
            end
          end
          uvm_config_db#(bit)::set(null, "*", "peer_recovery_go", 1'b0);
          uvm_config_db#(bit)::set(null, "*", "peer_hot_reset_go", 1'b0);
          uvm_config_db#(bit)::set(null, "*", "peer_disable_go", 1'b0);
          uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b1);
        end else begin
          vif.rxvalid    <= '1;
          recovery_pulse = 1'b0;
        end
        vif.rxelecidle <= '0;

        // RxStatus error inject in L0: brief error code on lane 0 with RxValid
        // held high; the DUT must enter Recovery (no RxValid drop).
        rxstatus_err_go = 1'b0;
        void'(uvm_config_db#(bit)::get(null, "*", "peer_rxstatus_err_go", rxstatus_err_go));
        if (rxstatus_err_go && (phase_q == P_IDLE) && (rxstatus_err_left == 0)) begin
          rxstatus_err_left = 2;
          uvm_config_db#(bit)::set(null, "*", "peer_rxstatus_err_go", 1'b0);
          uvm_config_db#(bit)::set(null, "*", "peer_rxstatus_err_fired", 1'b1);
        end
        if (rxstatus_err_left != 0) begin
          vif.rxstatus[2:0] <= rxstatus_err_code;
          rxstatus_err_left = rxstatus_err_left - 1;
        end
      end


      // Descramble DUT TX (same LFSR rules as rivet_mac_scrambler) and ACK each
      // finished TLP. Cumulative: the latest seq retires every earlier one.
      // Each END still owes one completion; one ACK must not merge that count.
      begin
        automatic int unsigned ends_before;
        ends_before = tlp_ends;
      // Lanes outside a narrower link stay in Electrical Idle.
      if (perf_rc && peer_active && !vif.txelecidle[0] &&
          (vif.txdata_valid != '0) &&
          (((peer_gen3 || peer_gen4) && (vif.rate == 3'd2)) ||
           (peer_gen4 && (vif.rate == 3'd3)))) begin
        if (vif.txstart_block[0]) begin
          g3_in_ds  = (g3_dec[0].kind == BLK_DATA);
          g3_dut_ts = !g3_in_ds && (g3_dec[0].kind != BLK_SKP);
          if (!g3_in_ds) begin
            parse_st = 0;
            g3_eds   = 1'b0;
          end
          g3_dw_n = 0;
        end
        if (g3_in_ds) begin
          for (s = 0; s < g3_ns; s++) begin
            for (l = 0; l < peer_lanes; l++) begin
              g3_dw = {g3_dut[l][s], g3_dw[31:8]};
              g3_dw_n++;
              if ((g3_dw_n % 4) == 0)
                dut_note_g3(g3_dw, parse_st, parse_n, g3_left, seq_b0, seq_b1,
                            ack_pending, ack_seq, tlp_ends);
            end
          end
          // Payload can look like an EDS: the parser knows better.
          for (l = 0; l < peer_lanes; l++) g3_dec[l].eds = g3_dec[l].eds && g3_eds;
        end
      end else if ((perf_rc || ack_enable) && peer_active && (vif.txelecidle != '1)) begin
        for (s = 0; s < 2; s++) begin
          for (l = 0; l < peer_lanes; l++) begin
            automatic logic [7:0] raw, sym;
            automatic logic        is_k;
            automatic logic [15:0] lfsr;
            raw  = vif.txdata[l*PW + 8*s +: 8];
            is_k = vif.txdatak[2*l + s];
            lfsr = dut_lfsr[l];
            sym  = dut_unscramble(raw, is_k, lfsr);
            dut_lfsr[l] = lfsr;
            if (phase_q == P_IDLE)
              dut_note_sym(sym, is_k, parse_st, parse_n, seq_b0, seq_b1,
                           ack_pending, ack_seq, tlp_ends);
          end
        end
      end
      if (cpld_auto)
        cpld_owed += tlp_ends - ends_before;
      end
      if ((phase_q != P_IDLE) && !g3_wire) begin
        parse_st = 0;
        g3_left  = 0;
      end
      if (vif.txelecidle == '1) begin
        g3_in_ds = 1'b0;
        g3_eds   = 1'b0;
      end

      fc_cyc++;
      while ((fc_ret_q.size() != 0) && (fc_ret_q[0].due <= fc_cyc)) begin
        fc_ret_h[fc_ret_q[0].cls] += fc_ret_q[0].h;
        fc_ret_d[fc_ret_q[0].cls] += fc_ret_q[0].d;
        void'(fc_ret_q.pop_front());
      end

      // FC DLLP inject in L0: stripe SDP+6+END across peer_lanes (enabled width).
      // A performance RC answers TLPs before it spends the link on UpdateFC,
      // and it does not send UpdateFC after infinite InitFC.
      if ((perf_rc || ack_enable) && ack_pending && peer_active && (phase_q == P_IDLE) &&
          !fc_sending && !tlp_sending && !g3_hold && (!g3_wire || g3_tx_ds)) begin
        int unsigned drop_n;
        bit          nak_go;
        drop_n = 0;
        nak_go = 1'b0;
        void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_ack_drop_n", drop_n));
        begin
          bit until_dup;
          until_dup = 1'b0;
          void'(uvm_config_db#(bit)::get(null, "*", "peer_ack_drop_until_dup", until_dup));
          if (until_dup && (drop_n == 0)) drop_n = 1;
        end
        void'(uvm_config_db#(bit)::get(null, "*", "peer_nak_go", nak_go));
        if (nak_go) begin
          bit nak_own;
          nak_own = 1'b0;
          void'(uvm_config_db#(bit)::get(null, "*", "peer_nak_own", nak_own));
          if (nak_own) begin
            // peer_nak_own: a Nak naming the TLP just accepted. It
            // acknowledges every TLP and leaves nothing to replay.
            fc_wire = rivet_dllp_util::pack_nak_wire(ack_seq);
          end else begin
            // Reject the TLP just received: roll the accept point back to it
            // and NAK the one before, so the DUT replays from that TLP.
            dut_next_seq = ack_seq;
            if (st_rx_accepted != 0) st_rx_accepted--;
            fc_wire = rivet_dllp_util::pack_nak_wire(ack_seq - 12'd1);
          end
          uvm_config_db#(bit)::set(null, "*", "peer_nak_go", 1'b0);
          st_nak_tx++;
          rpl_nak = 1'b1;
          stats_dirty  = 1'b1;
          fc_sym       = 0;
          fc_sending   = 1'b1;
          ack_inflight = 1'b1;
          ack_pending  = 1'b0;
        end else if (drop_n != 0) begin
          int unsigned left;
          left = 0;
          void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_ack_drop_n", left));
          if (left != 0)
            uvm_config_db#(int unsigned)::set(null, "*", "peer_ack_drop_n", left - 1);
          st_ack_dropped++;
          stats_dirty = 1'b1;
          ack_pending = 1'b0;
          // peer_ack_stale: send the last Ack again in place of the dropped
          // one; it acknowledges nothing new.
          begin
            bit stale;
            stale = 1'b0;
            void'(uvm_config_db#(bit)::get(null, "*", "peer_ack_stale", stale));
            if (stale) begin
              fc_wire      = rivet_dllp_util::pack_ack_wire(last_ack_seq);
              fc_sym       = 0;
              fc_sending   = 1'b1;
              ack_inflight = 1'b1;
            end
          end
        end else begin
          fc_wire      = rivet_dllp_util::pack_ack_wire(ack_seq);
          if (ack_seq != last_ack_seq) begin
            last_ack_seq = ack_seq;
            last_ack_cyc = peer_cyc;
            rpl_noprog   = 0;
          end
          fc_sym       = 0;
          fc_sending   = 1'b1;
          ack_inflight = 1'b1;
          ack_pending  = 1'b0;
          ack_n++;
        end
      end else if (dllp_fc_enable && peer_active && (phase_q == P_IDLE) &&
                   !fc_sending && !g3_hold && (!g3_wire || g3_tx_ds) &&
                   !(perf_rc && (fc_idx >= 6))) begin
        if (fc_gap_left != 0) begin
          fc_gap_left--;
        end else begin
          fc_kind = fc_kind_at(fc_idx);
          peer_fc_credits(fc_kind, fc_hdr, fc_data);
          fc_wire    = rivet_dllp_util::pack_fc_wire(fc_kind, 3'd0, fc_hdr, fc_data);
          fc_sym     = 0;
          fc_sending = 1'b1;
          publish_peer_fc(fc_kind, fc_hdr, fc_data);
          fc_note_sent(fc_kind);
        end
      end else if (phase_q != P_IDLE) begin
        // Training or Recovery: stop sending, but keep the flow-control
        // state. The data link stays up through Recovery, so a root port
        // goes on with UpdateFC afterwards and never repeats InitFC.
        fc_sym = 0; fc_gap_left = 64; fc_wire = '0; fc_sending = 1'b0;
        tlp_sending = 1'b0; tlp_sym = 0;
      end

      // TLP inject after InitFC2 (fc_idx >= 6), between FC gaps.
      // One-shot by default. perf tests set peer_*_rearm to allow another inject.
      if (peer_active && (phase_q == P_IDLE) && !fc_sending && !tlp_sending && !g3_hold &&
          (!g3_wire || g3_tx_ds) && (fc_idx >= 6) && (fc_gap_left > 4)) begin
        bit rearm_m, rearm_c;
        bit memrd_go_now;
        bit cfgwr_go_now;
        bit [15:0] cfgwr_bdf;
        rearm_m = 1'b0;
        rearm_c = 1'b0;
        memrd_go_now = 1'b0;
        cfgwr_go_now = 1'b0;
        cfgwr_bdf    = 16'h0000;
        void'(uvm_config_db#(bit)::get(null, "*", "peer_cfgwr_go", cfgwr_go_now));
        void'(uvm_config_db#(bit)::get(null, "*", "peer_memrd_go", memrd_go_now));
        // Dropping go lets a later rising go inject another MemRd. This is
        // bookkeeping only: it must not take the slot from a CplD below.
        if (tlp_memrd_enable && !memrd_go_now && tlp_memrd_done) begin
          tlp_memrd_done = 1'b0;
          uvm_config_db#(bit)::set(null, "*", "peer_tlp_memrd_done", 1'b0);
        end
        void'(uvm_config_db#(bit)::get(null, "*", "peer_memrd_rearm", rearm_m));
        void'(uvm_config_db#(bit)::get(null, "*", "peer_cpld_rearm", rearm_c));
        begin
          bit dup_go;
          dup_go = 1'b0;
          void'(uvm_config_db#(bit)::get(null, "*", "peer_seq_dup_go", dup_go));
          if (resend_armed && dut_nak_seen) begin
            // The DUT NAKed the frame sent with a bad LCRC: resend the good
            // copy with the same sequence number.
            tlp_frame  = good_frame;
            tlp_nbytes = good_frame_n;
            tlp_sym = 0; tlp_sending = 1'b1; tlp_large = 1'b0;
            resend_armed = 1'b0;
            dut_nak_seen = 1'b0;
            st_resent++;
            end_pad_v    = 1'b0;  // the resent copy may be Acked
            stats_dirty = 1'b1;
          end else if (dup_go && (last_frame_n != 0)) begin
            tlp_frame  = last_frame;
            tlp_nbytes = last_frame_n;
            tlp_sym = 0; tlp_sending = 1'b1; tlp_large = 1'b0;
            uvm_config_db#(bit)::set(null, "*", "peer_seq_dup_go", 1'b0);
            st_seq_dup++;
            stats_dirty = 1'b1;
          end
        end
        if (tlp_sending) begin
          // Slot taken by a resend or duplicate above.
        end else if (rearm_m) begin
          tlp_memrd_done = 1'b0;
          uvm_config_db#(bit)::set(null, "*", "peer_memrd_rearm", 1'b0);
          uvm_config_db#(bit)::set(null, "*", "peer_memrd_go", 1'b0);
          uvm_config_db#(bit)::set(null, "*", "peer_tlp_memrd_done", 1'b0);
        end else if (rearm_c) begin
          tlp_cpld_done = 1'b0;
          uvm_config_db#(bit)::set(null, "*", "peer_cpld_rearm", 1'b0);
          uvm_config_db#(bit)::set(null, "*", "peer_cpld_go", 1'b0);
          uvm_config_db#(bit)::set(null, "*", "peer_tlp_cpld_done", 1'b0);
        end else if (cfgwr_go_now) begin
          // One Type 0 configuration request from the partner's ID 0x0100.
          // By default a CfgWr to Interrupt Line (DW 0x0F, byte 0), tag 0x7E.
          // The target bus and device are what the endpoint captures as its
          // own ID.
          bit        c_rd;
          bit [9:0]  c_reg;
          bit [3:0]  c_be;
          bit [31:0] c_data;
          bit [7:0]  c_tag;
          bit [8:0]  c_b0;
          c_rd = 1'b0; c_reg = 10'h00F; c_be = 4'h1; c_data = 32'h0000_000B; c_tag = 8'h7E;
          c_b0 = 9'h000;
          void'(uvm_config_db#(bit [8:0])::get(null, "*", "peer_cfg_b0", c_b0));
          void'(uvm_config_db#(bit [15:0])::get(null, "*", "peer_cfgwr_bdf", cfgwr_bdf));
          void'(uvm_config_db#(bit)::get(null, "*", "peer_cfg_rd", c_rd));
          void'(uvm_config_db#(bit [9:0])::get(null, "*", "peer_cfg_reg", c_reg));
          void'(uvm_config_db#(bit [3:0])::get(null, "*", "peer_cfg_be", c_be));
          void'(uvm_config_db#(bit [31:0])::get(null, "*", "peer_cfg_data", c_data));
          void'(uvm_config_db#(bit [7:0])::get(null, "*", "peer_cfg_tag", c_tag));
          rivet_axi_tlp_util::pack_cfgwr0_tl_beats(
              cfgwr_bdf, c_reg, c_be, c_data, 16'h0100, c_tag, tlp_b0, tlp_b1);
          if (c_rd) tlp_b0[7:0] = rivet_pkg::RIVET_TLP_B0_CFGRD0;
          if (c_b0[8]) tlp_b0[7:0] = c_b0[7:0];
          begin
            bit [10:0] c_len;
            bit        c_td;
            c_len = '0;
            c_td  = 1'b0;
            void'(uvm_config_db#(bit [10:0])::get(null, "*", "peer_cfg_len", c_len));
            void'(uvm_config_db#(bit)::get(null, "*", "peer_cfg_td", c_td));
            // Byte 2 [1:0] and byte 3 are the Length, byte 2 bit 7 is TD.
            if (c_len[10]) begin
              tlp_b0[17:16] = c_len[9:8];
              tlp_b0[31:24] = c_len[7:0];
            end
            if (c_td) tlp_b0[23] = 1'b1;
          end
          rivet_axi_tlp_util::pack_dll_tlp_frame(
              tlp_seq[11:0], tlp_b0, tlp_b1, c_rd ? 12 : 16, tlp_frame, tlp_nbytes);
          post_pack_frame(tlp_frame, tlp_nbytes);
          tlp_seq++;
          tlp_sym = 0; tlp_sending = 1'b1; tlp_large = 1'b0;
          uvm_config_db#(bit)::set(null, "*", "peer_cfgwr_go", 1'b0);
        end else if (tlp_memrd_enable && memrd_go_now && !tlp_memrd_done) begin
          begin
            void'(uvm_config_db#(bit [7:0])::get(null, "*", "peer_memrd_tag", tlp_memrd_tag));
            if (tlp_memrd64_enable)
              rivet_axi_tlp_util::pack_memrd64_tl_beats(
                  {32'h0, tlp_memrd_addr}, tlp_memrd_tag, tlp_memrd_rid, 4'hF,
                  tlp_b0, tlp_b1);
            else
              rivet_axi_tlp_util::pack_memrd32_tl_beats(
                  tlp_memrd_addr, tlp_memrd_tag, tlp_memrd_rid, 4'hF, tlp_b0, tlp_b1);
            begin
              int unsigned dw;
              dw = 1;
              void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_memrd_dw", dw));
              if (dw > 1) begin
                tlp_b0[31:24] = 8'(dw);   // Length
                tlp_b0[63:60] = 4'hF;     // Last DW Byte Enables
              end
            end
            rivet_axi_tlp_util::pack_dll_tlp_frame(
                tlp_seq[11:0], tlp_b0, tlp_b1, tlp_memrd64_enable ? 16 : 12, tlp_frame, tlp_nbytes);
            post_pack_frame(tlp_frame, tlp_nbytes);
            tlp_seq++;
            tlp_sym = 0; tlp_sending = 1'b1; tlp_memrd_done = 1'b1; tlp_large = 1'b0;
            uvm_config_db#(bit)::set(null, "*", "peer_tlp_memrd_done", 1'b1);
          end
        end else if (cpld_auto && (cpld_owed != 0)) begin
          int unsigned dw;
          dw = 1;
          void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_cpld_dw", dw));
          if (dw == 0) dw = 1;
          if (dw > 1024) dw = 1024;
          if (req_tag_q.size() != 0)
            tlp_cpld_tag = req_tag_q.pop_front();
          rivet_axi_tlp_util::pack_cpld_mem(
              tlp_seq[11:0], tlp_cpld_tag, tlp_cpld_rid, dw, cpld_mem, tlp_nbytes);
          tlp_seq++;
          tlp_sym = 0; tlp_sending = 1'b1; tlp_large = 1'b1;
          cpld_owed--;
          st_cpld_auto++;
          stats_dirty = 1'b1;
        end else if (tlp_cpld_enable && !tlp_cpld_done) begin
          bit go_c;
          go_c = 1'b0;
          void'(uvm_config_db#(bit)::get(null, "*", "peer_cpld_go", go_c));
          if (go_c) begin
            void'(uvm_config_db#(bit [7:0])::get(null, "*", "peer_cpld_tag", tlp_cpld_tag));
            rivet_axi_tlp_util::pack_cpld_tl_beats(
                tlp_cpld_rid, tlp_cpld_tag, tlp_cpld_data, tlp_b0, tlp_b1);
            rivet_axi_tlp_util::pack_dll_tlp_frame(
                tlp_seq[11:0], tlp_b0, tlp_b1, 16, tlp_frame, tlp_nbytes);
            post_pack_frame(tlp_frame, tlp_nbytes);
            tlp_seq++;
            tlp_sym = 0; tlp_sending = 1'b1; tlp_cpld_done = 1'b1; tlp_large = 1'b0;
            uvm_config_db#(bit)::set(null, "*", "peer_tlp_cpld_done", 1'b1);
          end
        end
      end

      if (stats_dirty) begin
        publish_stats();
        stats_dirty = 1'b0;
      end

      vif.rxdata  <= '0;
      vif.rxdatak <= '0;
      if (peer_active && !g3_pause) begin
        // Gen1/Gen2 clock compensation: COM + three SKP on every lane, only
        // between packets in L0 (two symbols per lane per pclk).
        if (phase_q == P_IDLE) skp_cnt += 2;
        if ((skp_left == 0) && (skp_interval != 0) && !g3_wire && (phase_q == P_IDLE) &&
            !tlp_sending && !fc_sending && (skp_cnt >= skp_interval)) begin
          skp_left = 2;
          skp_cnt  = 0;
        end
        if (skp_left != 0) begin
          for (l = 0; l < lanes; l++) begin
            automatic logic [15:0] lfsr = peer_lfsr[l];
            for (s = 0; s < 2; s++) begin
              peer_tmp = ((skp_left == 2) && (s == 0)) ? {1'b1, SYM_COM} : {1'b1, 8'h1C};
              peer_out = peer_scramble(peer_tmp[7:0], peer_tmp[8], 1'b0, lfsr);
              vif.rxdata[l*PW + 8*s +: 8] <= peer_out;
              vif.rxdatak[2*l + s]        <= 1'b1;
            end
            peer_lfsr[l] = lfsr;
          end
          skp_left--;
          if (skp_left == 0) begin
            st_skp_sent++;
            stats_dirty = 1'b1;
          end
        end else         if (tlp_sending) begin
          automatic int unsigned ns;
          // Gen3 uses four symbols. Gen4 uses eight.
          ns = g3_ns;
          for (l = 0; l < peer_lanes; l++) begin
            automatic int unsigned phys;
            automatic logic [15:0] lfsr;
            phys = peer_lane_reverse ? (peer_lanes - 1 - l) : l;
            lfsr = peer_lfsr[phys];
            begin
              for (s = 0; s < ns; s++) begin
                automatic int unsigned stream_idx = tlp_sym + s * peer_lanes + l;
                automatic int unsigned framed_len;
                automatic bit          g3_tlp;
                g3_tlp = g3_wire;
                // At a block rate the sequence number, DLL bytes 0 and 1, is
                // in the 4-byte STP token, and there is no END.
                framed_len = tlp_nbytes + 2;
                if (g3_tlp) begin
                  if (stream_idx < 4) begin
                    automatic logic [31:0] tok;
                    tok = rivet_axi_tlp_util::stp_token(framed_len / 4,
                        tlp_large ? {cpld_mem[0][3:0], cpld_mem[1]}
                                  : {tlp_frame[3:0], tlp_frame[15:8]});
                    tlp_sym9 = {1'b0, tok[8*(stream_idx % 4) +: 8]};
                  end else if (stream_idx < framed_len) begin
                    if (tlp_large)
                      tlp_sym9 = {1'b0, cpld_mem[stream_idx - 2]};
                    else
                      tlp_sym9 = rivet_axi_tlp_util::framed_tlp_sym(
                          stream_idx - 1, tlp_frame, tlp_nbytes);
                  end else if (null_arm && (stream_idx < framed_len + 4))
                    tlp_sym9 = {1'b0, 8'hC0};      // EDB token
                  else
                    tlp_sym9 = {1'b0, 8'h00};
                end else if (stream_idx < framed_len) begin
                  if (tlp_large) begin
                    if (stream_idx == 0)
                      tlp_sym9 = {1'b1, rivet_pkg::RIVET_SYM_STP};
                    else if (stream_idx == tlp_nbytes + 1)
                      tlp_sym9 = {1'b1, rivet_pkg::RIVET_SYM_END};
                    else
                      tlp_sym9 = {1'b0, cpld_mem[stream_idx - 1]};
                  end else
                    tlp_sym9 = rivet_axi_tlp_util::framed_tlp_sym(
                        stream_idx, tlp_frame, tlp_nbytes);
                end else
                  tlp_sym9 = {1'b0, 8'h00};
                if (end_pad_arm && !g3_tlp && (tlp_sym9 == {1'b1, rivet_pkg::RIVET_SYM_END})) begin
                  tlp_sym9    = {1'b1, SYM_PAD};
                  end_pad_arm = 1'b0;
                end
                if (null_arm && !g3_tlp && (tlp_sym9 == {1'b1, rivet_pkg::RIVET_SYM_END})) begin
                  tlp_sym9 = {1'b1, rivet_pkg::RIVET_SYM_EDB};
                  null_arm = 1'b0;
                end
                peer_tmp = tlp_sym9;
                if (g3_tlp) begin
                  if (phys < 4)
                    g3_plain[phys][s] = peer_tmp[7:0];
                  g3_frame_beat = 1'b1;
                end else begin
                  peer_out = peer_scramble(peer_tmp[7:0], peer_tmp[8], 1'b0, lfsr);
                  vif.rxdata[phys*PW + 8*s +: 8] <= peer_out;
                  vif.rxdatak[2*phys + s]        <= peer_tmp[8];
                end
              end
            end
            peer_lfsr[phys] = lfsr;
          end
          tlp_sym += peer_lanes * ns;
          if (tlp_sym >= (tlp_nbytes + 2 + ((g3_wire && null_arm) ? 4 : 0))) begin
            tlp_sending = 1'b0;
            if (g3_wire) null_arm = 1'b0;
          end
        end else if (fc_sending) begin
          for (l = 0; l < peer_lanes; l++) begin
            automatic int unsigned phys;
            automatic logic [15:0] lfsr;
            phys = peer_lane_reverse ? (peer_lanes - 1 - l) : l;
            lfsr = peer_lfsr[phys];
            begin
              automatic int unsigned ns;
              ns = g3_ns;
              for (s = 0; s < ns; s++) begin
                automatic int unsigned stream_idx = fc_sym + s * peer_lanes + l;
                if (stream_idx < 8) begin
                  fc_sym9  = rivet_dllp_util::framed_sym(stream_idx, fc_wire);
                  if (g3_wire)
                    fc_sym9 = {1'b0, (stream_idx == 0) ? 8'hF0 :
                                     (stream_idx == 1) ? 8'hAC :
                                     fc_wire[8*((stream_idx - 2) % 6) +: 8]};
                  if (g3_wire && (stream_idx == 1)) begin
                    if (!g3_bad_arm && !g3_rec) begin
                      void'(uvm_config_db#(bit)::get(null, "*", "peer_sdp_bad_go", g3_bad_arm));
                      if (g3_bad_arm) uvm_config_db#(bit)::set(null, "*", "peer_sdp_bad_go", 1'b0);
                    end
                    if (g3_bad_arm) begin
                      fc_sym9    = {1'b0, 8'hAD};
                      g3_bad_arm = 1'b0;
                      g3_rec     = 1'b1;
                    end
                  end
                  peer_tmp = fc_sym9;
                end else
                  peer_tmp = {1'b0, 8'h00};
                if (g3_wire) begin
                  if (phys < 4)
                    g3_plain[phys][s] = peer_tmp[7:0];
                  g3_frame_beat = 1'b1;
                end else begin
                  peer_out = peer_scramble(peer_tmp[7:0], peer_tmp[8], 1'b0, lfsr);
                  vif.rxdata[phys*PW + 8*s +: 8] <= peer_out;
                  vif.rxdatak[2*phys + s]        <= peer_tmp[8];
                end
              end
            end
            peer_lfsr[phys] = lfsr;
          end
          fc_sym += peer_lanes * g3_ns;
          if (fc_sym >= 8) begin
            fc_sending = 1'b0;
            if (ack_inflight) begin
              ack_inflight = 1'b0;
            end else if ((fc_idx == 2) && fc_init1_hold(peer_gen4 ? (vif.rate == 3'd3) : g3_wire)) begin
              fc_idx = 0; fc_gap_left = 8;      // FC_INIT1 again
            end else if (fc_idx < 5) begin
              fc_idx++; fc_gap_left = 8;
            end else if ((fc_idx == 5) && fc_init2_hold(peer_gen4 ? (vif.rate == 3'd3) : g3_wire)) begin
              fc_idx = 3; fc_gap_left = 8;      // FC_INIT2 again
            end else if (fc_idx == 5) begin
              fc_idx = 6; fc_gap_left = 16;
            end else begin
              if (fc_idx >= 8) fc_idx = 6; else fc_idx++;
              fc_gap_left = 32;
            end
          end
        end else begin
          for (l = 0; l < lanes; l++) begin
            automatic logic [15:0] lfsr = peer_lfsr[l];
            automatic logic [7:0]  lane_n;
            lane_n = (peer_lane_reverse && (l < peer_lanes))
                   ? 8'(peer_lanes - 1 - l) : 8'(l);
            for (s = 0; s < 2; s++) begin
              peer_tmp = send_os ? peer_sym(4'(peer_ptr + 5'(s)), send_ts2,
                                            send_link_pad || (l >= peer_lanes),
                                            send_lane_pad || (l >= peer_lanes), lane_n,
                                            peer_rate_byte, peer_train_byte,
                                            (peer_gen3 || peer_gen4) && !peer_upstream &&
                                            send_ts2 && peer_rate_byte[7] && peer_rate_byte[3])
                                 : {1'b0, 8'h00};
              peer_out = peer_scramble(peer_tmp[7:0], peer_tmp[8],
                                       send_os && !peer_tmp[8], lfsr);
              vif.rxdata[l*PW + 8*s +: 8] <= peer_out;
              vif.rxdatak[2*l + s]        <= peer_tmp[8];
            end
            peer_lfsr[l] = lfsr;
          end

          if (send_os) begin
            if (peer_ptr >= 5'd14) begin
              peer_ptr   = '0;
              phase_sets = phase_sets + 12'd1;
            end else
              peer_ptr = peer_ptr + 5'd2;
          end
        end
      end

      // DUT TX in EI restarts training, except Tx_L0s (P0s): the link stays
      // trained and the peer keeps sending Idle.
      if ((vif.txelecidle == '1) && (vif.powerdown != 2'b01)) begin
        // Recovery.Speed keeps the Link and Lane numbers (4.2.6.4.1).
        phase_q    = (peer_trained && (vif.powerdown == 2'b00)) ? P_TS1_LANE : P_TS1_PAD;
        phase_sets = '0;
        peer_ptr   = '0;
        idle_seen  = '0;
        tc_inject_active = 1'b0;
        tc_hold    = 1'b0;
        for (l = 0; l < lanes; l++) begin
          peer_lfsr[l] = 16'hFFFF;
          dut_lfsr[l]  = 16'hFFFF;
        end
        parse_st = 0; g3_left = 0; ack_pending = 1'b0;
        com_hold = 0;
      end else begin
        case (phase_q)
          P_TS1_PAD: if (dut_tx_ts2) begin
            phase_q = P_TS2_PAD; phase_sets = '0; peer_ptr = '0;
          end
          P_TS2_PAD: if (dut_tx_ts1) begin
            phase_q = P_TS1_LINK; phase_sets = '0; peer_ptr = '0;
          end
          P_TS1_LINK: if (phase_sets >= 12'd16) begin
            phase_q = P_TS1_LANE; phase_sets = '0; peer_ptr = '0;
          end
          P_TS1_LANE: if (dut_tx_ts2 && !tc_hold) begin
            phase_q = P_TS2_CFG; phase_sets = '0; peer_ptr = '0;
          end
          P_TS2_CFG: begin
            if (dut_tx_data_only) idle_seen = idle_seen + 8'd1;
            else                  idle_seen = '0;
            if (idle_seen >= 8'd4) phase_q = P_IDLE;
          end
          P_IDLE: begin
            // DUT entered Recovery (TS1/TS2 again) — rejoin numbered training.
            // COM and the TS identifier are several symbols apart, so hold COM
            // for one ordered set. A bare identifier is still not enough: after a
            // SKP set, scrambled TLP bytes can equal it, so the identifier must
            // fill a whole cycle on every live lane.
            if (dut_tx_com)
              com_hold = 8;
            else if (com_hold != 0)
              com_hold = com_hold - 1;
            if ((com_hold != 0) && (dut_tx_ts1_all || dut_tx_ts2_all)) begin
              phase_q    = dut_tx_ts2_all ? P_TS2_CFG : P_TS1_LANE;
              phase_sets = '0;
              peer_ptr   = '0;
              idle_seen  = '0;
              com_hold   = 0;
            end
          end
          default: ;
        endcase
      end

      if (plain_rec) begin
        if (phase_q != P_IDLE)
          plain_rec_left_idle = 1'b1;
        else if (plain_rec_left_idle)
          plain_rec = 1'b0;
      end

      // After the PIPE rate is 8 GT/s or 16 GT/s, replace the 8b/10b symbols
      // with 16-byte blocks: link equalization, then TS1, TS2 and data
      // blocks. peer_gen4
      // repeats that walk at Gen4, and sets the speed-change bit when the
      // DUT leaves Gen3 L0.
      if (((peer_gen3 && (vif.rate == 3'd2)) ||
           (peer_gen4 && ((vif.rate == 3'd2) || (vif.rate == 3'd3)))) &&
          peer_active && (vif.txelecidle != '1)) begin
        bit          ts2;
        bit          data_blk;
        logic [7:0]  rate_b, train_b;
        int unsigned nsym;
        nsym     = (vif.rate == 3'd3) ? 8 : 4;
        train_b  = 8'h00;
        // Symbols 6 to 9 of the DUT's TS1s. A block is 16 bytes: four per
        // cycle at Gen3, eight at Gen4.
        if (g3_dut_v) begin
          if (vif.txstart_block[0]) begin
            g3_tx_off   = 0;
            g3_tx_is_ts = g3_dec[0].kind inside {BLK_TS1, BLK_TS2};
            if (g3_tx_is_ts)
              g3_dut_id = vif.txdata[7:0];
          end
          if (g3_tx_is_ts) begin
            for (l = 0; l < peer_lanes; l++)
              for (s = 0; s < nsym; s++)
                if (((g3_tx_off + s) >= 6) && ((g3_tx_off + s) <= 9))
                  g3_dut_eq[l][8*(g3_tx_off + s - 6) +: 8] = g3_dut[l][s];
          end
          g3_tx_off = g3_tx_off + nsym;
          if (g3_tx_off >= 16) begin
            if (g3_tx_is_ts) begin
              if (g3_dut_id == 8'h2D)
                g3_saw_ts2 = 1'b1;
              else
                for (l = 0; l < peer_lanes; l++) g3_eq.rx_ts1(l, g3_dut_eq[l]);
            end
            g3_tx_off   = 0;
            g3_tx_is_ts = 1'b0;
          end
        end
        if (g3_eq.errors != g3_eq_errs) begin
          g3_eq_errs = g3_eq.errors;
          `uvm_error(get_type_name(), {"DUT equalization: ", g3_eq.msg})
        end
        if (g3_eq.done() && (g3_eq_rate != vif.rate)) begin
          g3_eq_rate = vif.rate;
          uvm_config_db#(int)::set(null, "*", "peer_eq_req_ok", g3_eq.n_ok);
          `uvm_info(get_type_name(), $sformatf("Equalization done at rate %0d: phases 2 and 3 %0b, %0d requests answered",
                                               vif.rate, g3_eq.full, g3_eq.n_ok), UVM_LOW)
        end
        g3_in_eq = (g3_eq_rate != vif.rate);
        if (peer_upstream) begin
          data_blk = (g3_up_ph == 4);
          ts2      = (g3_up_ph == 3) || (g3_up_ph == 5);
          if (vif.rate == 3'd3)
            rate_b = 8'h1E;
          else if (g3_up_ph == 5)
            rate_b = 8'h9E;
          else
            rate_b = 8'h0E;
        end else begin
          ts2      = (g3_sets >= 24) && (g3_sets < 40);
          data_blk = (g3_sets >= 40);
          if (vif.rate == 3'd3)
            rate_b = 8'h1E;
          else if (g3_speed)
            rate_b = 8'h8E;
          else
            rate_b = 8'h0E;
        end
        // Directed Hot Reset / Link Disable. TS1 for eight blocks, then TS2.
        // Byte 5 is set here: the 8b/10b train byte stays zero while phase
        // is logical idle, which is where a block-rate L0 sits.
        if (g3_dir) begin
          data_blk = 1'b0;
          ts2      = (g3_dir_blk >= 8);
          train_b  = 8'h00;
          if (tc_inject_active && hot_reset_enable)
            train_b[0] = 1'b1;
          if (tc_inject_active && disable_link_enable)
            train_b[1] = 1'b1;
          rate_b   = (vif.rate == 3'd3) ? 8'h1E : 8'h0E;
        end
        if (g3_pause) begin
          vif.rxdata_valid  <= '0;
          vif.rxstart_block <= '0;
          g3_rx_words = 0;
          continue;
        end
        g3_rx_words++;
        // TSs wanted in the middle of a data stream: it ends first, with the
        // packet in progress, an EDS and the EIEOS.
        g3_stop = g3_tx_ds && !data_blk && !g3_rec;
        if (g3_stop && (g3_off == 0) && g3_eds_sent) begin
          g3_stop     = 1'b0;
          g3_eds_sent = 1'b0;
        end
        // SKP: hold packets back, close a data block with EDS, send one block.
        if (g3_stop) begin
          data_blk = 1'b1;
          g3_hold  = 1'b1;
          if (g3_off == 0) g3_skp_now = 1'b0;
        end else if (g3_rec && g3_dir) begin
          // Eight TS1, 32 TS2, then a new data stream.
          g3_hold     = 1'b1;
          g3_eds_sent = 1'b0;
          if ((g3_off == 0) && (g3_dir_blk >= 40)) begin
            g3_dir     = 1'b0;
            g3_rec     = 1'b0;
            g3_hold    = 1'b0;
            g3_skp_cnt = 0;
            data_blk   = 1'b1;
          end
        end else if (g3_rec && (g3_off == 0) && g3_eds_sent) begin
          g3_dir      = 1'b1;
          g3_dir_blk  = 0;
          g3_eds_sent = 1'b0;
          data_blk    = 1'b0;
          ts2         = 1'b0;
          train_b     = 8'h00;
          rate_b      = (vif.rate == 3'd3) ? 8'h1E : 8'h0E;
        end else if (g3_rec) begin
          g3_hold = g3_dut_ts;
        end else if (!data_blk || g3_dir) begin
          g3_hold     = 1'b0;
          g3_eds_sent = 1'b0;
          g3_skp_now  = 1'b0;
          g3_skp_cnt  = 0;
        end else if (g3_off == 0) begin
          g3_skp_now  = g3_eds_sent;
          g3_eds_sent = 1'b0;
          if (g3_skp_now) begin
            g3_skp_cnt = 0;
            st_skp_sent++;
            stats_dirty = 1'b1;
          end else begin
            g3_skp_cnt++;
            if ((g3_skp_blocks != 0) && (g3_skp_cnt >= g3_skp_blocks)) g3_hold = 1'b1;
          end
        end
        // What this block is. EIEOS and SDS go in between, and the walk of
        // TS counts and phases waits for them.
        if (g3_off == 0) begin
          if (!data_blk && g3_tx_ds) begin
            g3_tx_ds    = 1'b0;
            g3_eie_need = 1'b1;
          end
          if (data_blk && g3_skp_now)                               g3_kind = BLK_SKP;
          else if (data_blk && !g3_tx_ds)                           g3_kind = BLK_SDS;
          else if (data_blk)                                        g3_kind = BLK_DATA;
          else if (g3_eie_need || (g3_ts_run >= 32))                g3_kind = BLK_EIEOS;
          else                                                      g3_kind = ts2 ? BLK_TS2 : BLK_TS1;
          if (g3_kind == BLK_EIEOS) begin g3_eie_need = 1'b0; g3_ts_run = 0; end
          if (g3_kind inside {BLK_TS1, BLK_TS2}) g3_ts_run++;
        end
        // The hold ends with the last beat of the SKP block.
        if (g3_skp_now && !g3_stop && ((g3_off + nsym) >= 16)) g3_hold = 1'b0;
        // Hold is one cycle old here at least, so nothing new has started.
        if (g3_hold && (g3_kind == BLK_DATA) && !tlp_sending && !fc_sending && !g3_frame_beat &&
            ((g3_off + nsym) >= 16)) begin
          for (int unsigned i = nsym * peer_lanes - 4; i < nsym * peer_lanes; i++) begin
            automatic int unsigned ln;
            automatic logic [31:0] eds;
            eds = 32'h0090_801F;
            ln  = i % peer_lanes;
            if (peer_lane_reverse) ln = peer_lanes - 1 - ln;
            g3_plain[ln][i / peer_lanes] = eds[8*(i % 4) +: 8];
          end
          g3_frame_beat = 1'b1;
          g3_eds_sent   = 1'b1;
        end
        vif.rxdatak       <= '0;
        vif.rxdata_valid  <= '1;
        for (l = 0; l < lanes; l++) begin
          vif.rxdata[l*PW +: PW] <= '0;
          vif.rxstart_block[2*l +: 2] <= (g3_off == 0) ? 2'b01 : 2'b00;
          vif.rxsync_header[2*l +: 2] <= (g3_kind == BLK_DATA) ? HDR_DATA : HDR_OS;
          for (s = 0; s < nsym; s++) begin
            automatic logic [7:0] plain;
            if (g3_kind inside {BLK_TS1, BLK_TS2})
              plain = gen3_ts_byte(g3_off + s, g3_kind == BLK_TS2, 8'(g3_enc[l].lane), g3_eq.tx(l),
                                   rate_b, train_b);
            else if (g3_frame_beat && (s < 8))
              plain = g3_plain[l][s];
            else
              plain = 8'h00;
            vif.rxdata[l*PW + 8*s +: 8] <= g3_enc[l].sym(g3_kind, g3_off + s, plain, vif.rate == 3'd3);
          end
        end
        g3_frame_beat = 1'b0;
        g3_off = g3_off + nsym;
        if (g3_off >= 16) begin
          g3_off     = 0;
          g3_skp_now = 1'b0;
          if (g3_kind == BLK_SDS) g3_tx_ds = 1'b1;
          if ((g3_kind inside {BLK_EIEOS, BLK_SDS}) || g3_stop) begin
            // The walk waits.
          end else if (g3_dir)
            g3_dir_blk = g3_dir_blk + 1;
          else if (g3_in_eq) begin
            // The walk starts after equalization.
          end
          else if (peer_upstream &&
              ((vif.rate == 3'd2) || (vif.rate == 3'd3))) begin
            case (g3_up_ph)
              0: begin
                   g3_up_blk = g3_up_blk + 1;
                   if (g3_up_blk >= 8) begin
                     g3_up_ph  = 3;
                     g3_up_blk = 0;
                   end
                 end
              3: begin
                   // RcvrLock consumes the first TS2s. Count 16 only after
                   // the DUT itself is sending TS2 (Recovery.RcvrCfg).
                   if (g3_saw_ts2)
                     g3_up_blk = g3_up_blk + 1;
                   if (g3_saw_ts2 && (g3_up_blk >= 16)) begin
                     g3_up_ph = 4;
                     phase_q  = P_IDLE;
                   end
                 end
              5: begin
                   // Hold speed-change TS2 until TxElecIdle resets this walk.
                 end
              default: phase_q = P_IDLE;
            endcase
          end else
            g3_sets = g3_sets + 1;
        end
        if (data_blk && g3_tx_ds)
          phase_q = P_IDLE;
      end else if (peer_gen3 || peer_gen4) begin
        g3_off   = 0;
        g3_rx_words = 0;
        g3_sets  = 0;
        g3_speed = 1'b0;
        g3_tx_off = 0;
        g3_up_ph = 0;
        g3_up_blk = 0;
        g3_saw_ts2 = 1'b0;
        g3_dir = 1'b0;
        g3_dir_blk = 0;
        g3_hold = 1'b0; g3_eds_sent = 1'b0; g3_skp_now = 1'b0; g3_skp_cnt = 0;
        g3_tx_is_ts = 1'b0;
        // The DUT is in Electrical Idle: the next block rate is equalized
        // if it is a new one.
        if (vif.rate inside {3'd0, 3'd1}) g3_eq_rate = 3'd0;
        if (vif.rate != g3_eq_rate) g3_eq.reset();
        g3_dut_id = 8'h00;
        g3_kind = BLK_NONE; g3_tx_ds = 1'b0; g3_eie_need = 1'b1; g3_ts_run = 0; g3_stop = 1'b0;
        for (l = 0; l < lanes; l++) g3_enc[l].restart();
        vif.rxdata_valid  <= '0;
        vif.rxstart_block <= '0;
        vif.rxsync_header <= '0;
      end
    end
  endtask
endclass : rivet_pipe_ltssm_peer
