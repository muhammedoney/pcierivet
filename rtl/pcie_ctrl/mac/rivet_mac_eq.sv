// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Link equalization at 8.0 and 16.0 GT/s (4.2.3, 4.2.6.4.2): the fields of TS1
// Symbols 6 to 9, and the PHY's equalization ports (PG239). rivet_ltssm holds
// the phase and the timeouts.
//
//   Symbol 6  {Use Preset, Transmitter Preset[3:0], Reset EIEOS, EC[1:0]}
//   Symbol 7  {00, FS} in phase 1, else {00, Pre-cursor}
//   Symbol 8  {00, LF} in phase 1, else {00, Cursor}
//   Symbol 9  {Parity, Reject, Post-cursor}
//
// One side answers in phase 2 (Downstream Port) or phase 3 (Upstream Port): it
// applies what the partner asks for, or rejects it. In the other of the two it
// asks. Rivet asks for the preset the partner already uses, and gives the PHY
// time to adapt its receiver to it.
//
// Everything here is per logical Lane. Only the PHY ports are physical.

module rivet_mac_eq
  import rivet_pkg::*;
#(
  parameter int unsigned MODE  = 0,
  parameter int unsigned LANES = 1
) (
  input  logic                    pclk_i,
  input  logic                    rst_ni,

  // LTSSM
  input  rivet_ltssm_state_e      state_i,
  input  logic                    clr_i,        // the LTSSM changes state
  input  logic [LANES-1:0]        lane_en_i,
  input  logic                    apply_i,      // pulse: starting preset to the PHY
  output logic                    ready_o,      // no transmitter command is open
  output logic [3:0]              ec_all_o,     // every Lane: two TS1s in a row with EC = index
  output logic                    done_o,       // this side asks for nothing more

  // Received TS1s. A break is any TS that is not a valid TS1.
  input  logic [LANES-1:0]        rx_ts1_i,
  input  logic [LANES-1:0]        rx_break_i,
  input  logic [32*LANES-1:0]     rx_eq_i,      // Symbols 6 to 9, Symbol 6 lowest
  // Presets of the partner's EQ TS2s
  input  logic [LANES-1:0]        preset_vld_i,
  input  logic [4*LANES-1:0]      preset_i,

  output logic [32*LANES-1:0]     tx_eq_o,

  // PHY, physical Lanes
  input  logic [LANES-1:0][4:0]   map_phys_i,   // physical Lane of each logical Lane
  output logic [2*LANES-1:0]      pipe_txeq_ctrl_o,
  output logic [4*LANES-1:0]      pipe_txeq_preset_o,
  output logic [6*LANES-1:0]      pipe_txeq_coeff_o,
  input  logic [5:0]              pipe_txeq_fs_i,
  input  logic [5:0]              pipe_txeq_lf_i,
  input  logic [18*LANES-1:0]     pipe_txeq_new_coeff_i,
  input  logic [LANES-1:0]        pipe_txeq_done_i,
  output logic [2*LANES-1:0]      pipe_rxeq_ctrl_o,
  output logic [4*LANES-1:0]      pipe_rxeq_txpreset_o,
  input  logic [LANES-1:0]        pipe_rxeq_done_i
);

  localparam bit IS_DOWNSTREAM = (MODE == RIVET_MODE_RC) || (MODE == RIVET_MODE_DSP);

  // Used when the partner names no preset, or a reserved one.
  localparam logic [3:0] PRESET_DEFAULT = 4'd4;
  localparam logic [3:0] PRESET_MAX     = 4'd10;

  localparam logic [1:0] TXEQ_IDLE   = 2'b00;
  localparam logic [1:0] TXEQ_PRESET = 2'b01;
  localparam logic [1:0] TXEQ_COEFF  = 2'b10;
  localparam logic [1:0] RXEQ_IDLE   = 2'b00;
  localparam logic [1:0] RXEQ_ADAPT  = 2'b11;  // adapt to the partner's present setting

  typedef struct packed {
    logic       use_preset;
    logic [3:0] preset;
    logic [5:0] post;
    logic [5:0] main;
    logic [5:0] pre;
  } eq_set_t;

  wire st_answer = (state_i == (IS_DOWNSTREAM ? RIVET_LTSSM_RCVRY_EQ2 : RIVET_LTSSM_RCVRY_EQ3));
  wire st_ask    = (state_i == (IS_DOWNSTREAM ? RIVET_LTSSM_RCVRY_EQ3 : RIVET_LTSSM_RCVRY_EQ2));

  logic [1:0] ec;
  always_comb begin
    unique case (state_i)
      RIVET_LTSSM_RCVRY_EQ1: ec = 2'd1;
      RIVET_LTSSM_RCVRY_EQ2: ec = 2'd2;
      RIVET_LTSSM_RCVRY_EQ3: ec = 2'd3;
      default:               ec = 2'd0;
    endcase
  end

  logic [5:0] fs_q, lf_q;
  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fs_q <= '0;
      lf_q <= '0;
    end else begin
      fs_q <= pipe_txeq_fs_i;
      lf_q <= pipe_txeq_lf_i;
    end
  end

  // clr_i comes from the next-state logic of the LTSSM and is late. The clear
  // acts one cycle after the state entry; in that cycle the registers it clears
  // are masked. No TS1 is lost: rivet_mac_os_rx shows none then.
  logic clr_q;
  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) clr_q <= 1'b0;
    else         clr_q <= clr_i;
  end
`ifndef SYNTHESIS
  always_ff @(posedge pclk_i)
    if (rst_ni && clr_q && ((rx_ts1_i != '0) || (rx_break_i != '0)))
      $error("rivet_mac_eq: a TS in the first cycle of a state");
`endif

  logic [LANES-1:0]      tx_idle, ask_done, ec_run;
  logic [LANES-1:0][1:0] ec_rx;
  logic [LANES-1:0][1:0] txc, rxc;
  logic [LANES-1:0][3:0] txp, rxp;
  logic [LANES-1:0][5:0] txk;

  typedef enum logic [2:0] {T_IDLE, T_CHECK, T_PRESET, T_PRE, T_MAIN, T_POST, T_RELEASE} tx_st_e;
  typedef enum logic [1:0] {A_IDLE, A_ADAPT, A_RELEASE, A_DONE} ask_st_e;

  for (genvar l = 0; l < LANES; l++) begin : g_lane
    // -------------------------------------------------------------------------
    // Received fields: two TS1s in a row that agree
    // -------------------------------------------------------------------------
    logic [31:0] last_q;
    logic        seen_q, ec_run_q, same_q;
    wire         same = same_q && !clr_q;
    wire [31:0]  rx = rx_eq_i[32*l +: 32];

    always_ff @(posedge pclk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        last_q   <= '0;
        seen_q   <= 1'b0;
        ec_run_q <= 1'b0;
        same_q   <= 1'b0;
      end else if (clr_q || rx_break_i[l]) begin
        seen_q   <= 1'b0;
        ec_run_q <= 1'b0;
        same_q   <= 1'b0;
      end else if (rx_ts1_i[l]) begin
        last_q   <= rx;
        seen_q   <= 1'b1;
        ec_run_q <= seen_q && (rx[1:0] == last_q[1:0]);
        same_q   <= seen_q && (rx == last_q);
      end
    end

    assign ec_run[l] = ec_run_q;
    assign ec_rx[l]  = last_q[1:0];

    eq_set_t rx_set;
    assign rx_set = {last_q[7], last_q[6:3], last_q[29:24], last_q[21:16], last_q[13:8]};
    wire rx_reject = last_q[30];

    // -------------------------------------------------------------------------
    // PHY answers of this Lane
    // -------------------------------------------------------------------------
    logic        txdone_q, rxdone_q;
    logic [17:0] newk_q;
    always_ff @(posedge pclk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        txdone_q <= 1'b0;
        rxdone_q <= 1'b0;
        newk_q   <= '0;
      end else begin
        for (int unsigned p = 0; p < LANES; p++)
          if (map_phys_i[l] == 5'(p)) begin
            txdone_q <= pipe_txeq_done_i[p];
            rxdone_q <= pipe_rxeq_done_i[p];
            newk_q   <= pipe_txeq_new_coeff_i[18*p +: 18];
          end
      end
    end

    // -------------------------------------------------------------------------
    // Own transmitter: starting preset, then what the partner asks for
    // -------------------------------------------------------------------------
    tx_st_e  tx_q;
    eq_set_t cmd_q;        // open or last command
    eq_set_t now_q;        // setting in use
    eq_set_t ans_q;        // answer to the partner's last request
    logic    ini_q;        // the command is the starting preset
    logic    asked_q;      // cmd_q holds a request of this phase
    logic    ans_v_q, rej_q;

    // Coefficient rules (4.2.3.1)
    wire [7:0] k_side = {2'b00, cmd_q.pre} + {2'b00, cmd_q.post};
    wire k_ok = (cmd_q.pre <= {2'b00, fs_q[5:2]}) &&
                ((k_side + {2'b00, cmd_q.main}) == {2'b00, fs_q}) &&
                ({2'b00, cmd_q.main} >= (k_side + {2'b00, lf_q}));
    wire set_ok = cmd_q.use_preset ? (cmd_q.preset <= PRESET_MAX) : k_ok;
    wire [3:0] start = (preset_vld_i[l] && (preset_i[4*l +: 4] <= PRESET_MAX))
                       ? preset_i[4*l +: 4] : PRESET_DEFAULT;

    always_ff @(posedge pclk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        tx_q    <= T_IDLE;
        cmd_q   <= '0;
        now_q   <= '0;
        ans_q   <= '0;
        ini_q   <= 1'b0;
        asked_q <= 1'b0;
        ans_v_q <= 1'b0;
        rej_q   <= 1'b0;
      end else begin
        unique case (tx_q)
          T_IDLE:
            if (apply_i) begin
              cmd_q <= '{use_preset: 1'b1, preset: start, default: '0};
              ini_q <= 1'b1;
              tx_q  <= T_PRESET;
            end else if (st_answer && same && (last_q[1:0] == ec) &&
                         (!asked_q || (rx_set != cmd_q))) begin
              cmd_q   <= rx_set;
              ini_q   <= 1'b0;
              asked_q <= 1'b1;
              tx_q    <= T_CHECK;
            end
          T_CHECK:
            if (set_ok)
              tx_q <= cmd_q.use_preset ? T_PRESET : T_PRE;
            else begin
              ans_q   <= cmd_q;
              rej_q   <= 1'b1;
              ans_v_q <= 1'b1;
              tx_q    <= T_IDLE;
            end
          T_PRE:  tx_q <= T_MAIN;
          T_MAIN: tx_q <= T_POST;
          T_PRESET, T_POST:
            if (txdone_q) begin
              now_q <= cmd_q;
              if (cmd_q.use_preset)
                {now_q.post, now_q.main, now_q.pre} <= newk_q;
              else
                now_q.preset <= now_q.preset;
              if (!ini_q) begin
                ans_q   <= cmd_q;
                if (cmd_q.use_preset)
                  {ans_q.post, ans_q.main, ans_q.pre} <= newk_q;
                rej_q   <= 1'b0;
                ans_v_q <= 1'b1;
              end
              tx_q <= T_RELEASE;
            end
          T_RELEASE: if (!txdone_q) tx_q <= T_IDLE;
          default:   tx_q <= T_IDLE;
        endcase
        if (clr_q) begin
          asked_q <= 1'b0;
          ans_v_q <= 1'b0;
        end
      end
    end

    assign tx_idle[l] = (tx_q == T_IDLE);
    assign txp[l]     = cmd_q.preset;
    always_comb begin
      txc[l] = TXEQ_IDLE;
      txk[l] = '0;
      unique case (tx_q)
        T_PRESET: txc[l] = TXEQ_PRESET;
        T_PRE:    begin txc[l] = TXEQ_COEFF; txk[l] = cmd_q.pre;  end
        T_MAIN:   begin txc[l] = TXEQ_COEFF; txk[l] = cmd_q.main; end
        T_POST:   begin txc[l] = TXEQ_COEFF; txk[l] = cmd_q.post; end
        default:  ;
      endcase
    end

    // -------------------------------------------------------------------------
    // Partner's transmitter: keep its preset, let the PHY adapt
    // -------------------------------------------------------------------------
    ask_st_e    ask_q;
    logic [3:0] partner_q;    // the partner's preset, from its phase 1 TS1s

    always_ff @(posedge pclk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        ask_q     <= A_IDLE;
        partner_q <= PRESET_DEFAULT;
      end else begin
        if (same && (last_q[1:0] == 2'd1))
          partner_q <= (rx_set.preset <= PRESET_MAX) ? rx_set.preset : PRESET_DEFAULT;
        unique case (ask_q)
          A_IDLE:
            if (st_ask && same && (last_q[1:0] == ec) &&
                ((rx_set.preset == partner_q) || rx_reject))
              ask_q <= A_ADAPT;
          A_ADAPT:   if (rxdone_q || !st_ask) ask_q <= A_RELEASE;
          A_RELEASE: if (!rxdone_q) ask_q <= st_ask ? A_DONE : A_IDLE;
          default:   if (!st_ask) ask_q <= A_IDLE;
        endcase
      end
    end

    assign ask_done[l] = (ask_q == A_DONE);
    assign rxc[l]      = (ask_q == A_ADAPT) ? RXEQ_ADAPT : RXEQ_IDLE;
    assign rxp[l]      = partner_q;

    // -------------------------------------------------------------------------
    // Transmitted Symbols 6 to 9
    // -------------------------------------------------------------------------
    logic [30:0] f;
    always_comb begin
      f = {1'b0, now_q.post, 2'b00, now_q.main, 2'b00, now_q.pre, 1'b0, now_q.preset, 1'b0, ec};
      if (state_i == RIVET_LTSSM_RCVRY_EQ1)
        f[23:8] = {2'b00, lf_q, 2'b00, fs_q};
      else if (st_ask)
        f = {23'd0, 1'b1, partner_q, 1'b0, ec};
      else if (st_answer && ans_v_q && !clr_q)
        f = {rej_q, ans_q.post, 2'b00, ans_q.main, 2'b00, ans_q.pre,
             ans_q.use_preset, ans_q.preset, 1'b0, ec};
    end

    always_ff @(posedge pclk_i or negedge rst_ni) begin
      if (!rst_ni) tx_eq_o[32*l +: 32] <= '0;
      else         tx_eq_o[32*l +: 32] <= {^f, f};
    end
  end

  assign ready_o = &tx_idle;

  logic [3:0] ec_all_q;
  logic       done_q;
  assign ec_all_o = clr_q ? '0 : ec_all_q;
  assign done_o   = done_q && !clr_q;

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ec_all_q <= '0;
      done_q   <= 1'b0;
    end else begin
      for (int unsigned k = 0; k < 4; k++) begin
        logic all;
        all = (lane_en_i != '0) && !clr_q;
        for (int unsigned l = 0; l < LANES; l++)
          if (lane_en_i[l] && !(ec_run[l] && (ec_rx[l] == 2'(k)))) all = 1'b0;
        ec_all_q[k] <= all;
      end
      done_q <= st_ask && ((ask_done | ~lane_en_i) == {LANES{1'b1}});
    end
  end

  // Logical to physical. One register, so control, preset and coefficients of
  // a command stay together.
  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pipe_txeq_ctrl_o     <= '0;
      pipe_txeq_preset_o   <= '0;
      pipe_txeq_coeff_o    <= '0;
      pipe_rxeq_ctrl_o     <= '0;
      pipe_rxeq_txpreset_o <= '0;
    end else begin
      for (int unsigned p = 0; p < LANES; p++)
        for (int unsigned l = 0; l < LANES; l++)
          if (map_phys_i[l] == 5'(p)) begin
            pipe_txeq_ctrl_o[2*p +: 2]     <= txc[l];
            pipe_txeq_preset_o[4*p +: 4]   <= txp[l];
            pipe_txeq_coeff_o[6*p +: 6]    <= txk[l];
            pipe_rxeq_ctrl_o[2*p +: 2]     <= rxc[l];
            pipe_rxeq_txpreset_o[4*p +: 4] <= rxp[l];
          end
    end
  end

endmodule : rivet_mac_eq
