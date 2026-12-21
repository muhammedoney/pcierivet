// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Debug register page for the bring-up image, read from BAR0 0x8000-0x80FF
// through rivet_tl_pio_app (DBG_EN=1). Link state, LTSSM history and the
// event counters live in pclk. A read request crosses to pclk, the addressed
// register is captured there in one cycle, and the value crosses back, so a
// read never mixes two updates. Counters are 32-bit and saturate.
//
// DW index (byte offset 0x8000 + 4 * index):
//   0 ID "RIVT"            6 CNT_RECOVERY     11 CNT_REPLAY
//   1 BUILD_ID             7 CNT_RXERR        12 CNT_REPLAY_ROLL
//   2 BUILD_DATE           8 CNT_LCRC_ERR     13 CNT_LINK_DOWN
//   3 LINK                 9 CNT_NAK_TX       15 CLEAR (write any value)
//   4 LTSSM_HIST0         10 CNT_NAK_RX       others read 0
//   5 LTSSM_HIST1

module rivet_dbg_regs #(
  parameter logic [31:0] BUILD_ID   = 32'h0,
  parameter logic [31:0] BUILD_DATE = 32'h0
) (
  // PIPE clock domain: what is observed.
  input  logic        pclk_i,
  input  logic        prst_ni,
  input  logic [5:0]  ltssm_i,
  input  logic        link_up_i,
  input  logic [2:0]  rate_i,
  input  logic [11:0] rxstatus_i,   // 3 bits per lane, lanes 0-3
  input  logic [3:0]  rxvalid_i,
  input  logic [4:0]  dl_event_i,   // rivet_pcie_ctrl dbg_dl_event_o

  // User clock domain: the BAR0 read port.
  input  logic        uclk_i,
  input  logic        urst_ni,
  input  logic [5:0]  rd_addr_i,    // DW index in the page
  input  logic        rd_req_i,     // one cycle; ignored while a read is open
  output logic [31:0] rd_data_o,
  output logic        rd_valid_o,   // one cycle
  input  logic        clr_i,        // one cycle: clear counters and history

  // PIPE clock domain: CNT_RECOVERY for the image's ILA.
  output logic [31:0] cnt_recovery_o
);

  localparam int unsigned N_CNT = 8;
  localparam logic [5:0]  ST_RCVRLOCK = 6'h0B;

  // -------------------------------------------------------------------------
  // pclk: observation
  // -------------------------------------------------------------------------
  logic [31:0] cnt_q [N_CNT];  // RECOVERY, RXERR, LCRC, NAK_TX, NAK_RX, REPLAY, ROLL, LINK_DOWN
  logic [5:0]  hist_q [8];     // [0] is the current state
  logic        link_up_q;
  logic        clr_p;

  logic [N_CNT-1:0] inc;
  logic             rx_err;

  assign cnt_recovery_o = cnt_q[0];

  always_comb begin
    rx_err = 1'b0;
    for (int l = 0; l < 4; l++)
      if (rxvalid_i[l] && rxstatus_i[3*l+2]) rx_err = 1'b1;   // 3'b100-3'b111
    inc[0] = (ltssm_i == ST_RCVRLOCK) && (hist_q[0] != ST_RCVRLOCK);
    inc[1] = rx_err;
    inc[2] = dl_event_i[0];
    inc[3] = dl_event_i[1];
    inc[4] = dl_event_i[2];
    inc[5] = dl_event_i[3];
    inc[6] = dl_event_i[4];
    inc[7] = link_up_q && !link_up_i;
  end

  always_ff @(posedge pclk_i or negedge prst_ni) begin
    if (!prst_ni) begin
      for (int i = 0; i < N_CNT; i++) cnt_q[i] <= '0;
      for (int i = 0; i < 8; i++) hist_q[i] <= '0;
      link_up_q <= 1'b0;
    end else begin
      link_up_q <= link_up_i;
      if (clr_p) begin
        for (int i = 0; i < N_CNT; i++) cnt_q[i] <= '0;
        for (int i = 1; i < 8; i++) hist_q[i] <= '0;
        hist_q[0] <= ltssm_i;
      end else begin
        for (int i = 0; i < N_CNT; i++)
          if (inc[i] && (cnt_q[i] != 32'hFFFF_FFFF)) cnt_q[i] <= cnt_q[i] + 32'd1;
        if (ltssm_i != hist_q[0]) begin
          for (int i = 1; i < 8; i++) hist_q[i] <= hist_q[i-1];
          hist_q[0] <= ltssm_i;
        end
      end
    end
  end

  function automatic logic [31:0] reg_at(input logic [5:0] a);
    unique case (a)
      6'd0:  return 32'h5249_5654;  // "RIVT"
      6'd1:  return BUILD_ID;
      6'd2:  return BUILD_DATE;
      6'd3:  return {20'h0, rate_i, link_up_i, 2'b00, ltssm_i};
      6'd4:  return {2'b00, hist_q[3], 2'b00, hist_q[2], 2'b00, hist_q[1], 2'b00, hist_q[0]};
      6'd5:  return {2'b00, hist_q[7], 2'b00, hist_q[6], 2'b00, hist_q[5], 2'b00, hist_q[4]};
      6'd6:  return cnt_q[0];
      6'd7:  return cnt_q[1];
      6'd8:  return cnt_q[2];
      6'd9:  return cnt_q[3];
      6'd10: return cnt_q[4];
      6'd11: return cnt_q[5];
      6'd12: return cnt_q[6];
      6'd13: return cnt_q[7];
      default: return 32'h0;
    endcase
  endfunction

  // -------------------------------------------------------------------------
  // Read request uclk -> pclk, captured value pclk -> uclk
  // -------------------------------------------------------------------------
  typedef struct packed {
    logic       clr;
    logic       rd;
    logic [5:0] addr;
  } req_t;

  req_t        u_req, p_req;
  logic        u_req_valid, u_req_ready, p_req_valid;
  logic        u_busy_q, u_clr_pend_q;
  logic [31:0] p_rsp_data, u_rsp_data;
  logic        p_rsp_valid_q, p_rsp_ready, u_rsp_valid;

  // A clear waits for a free request slot; a read waits for its answer.
  always_ff @(posedge uclk_i or negedge urst_ni) begin
    if (!urst_ni) begin
      u_busy_q     <= 1'b0;
      u_clr_pend_q <= 1'b0;
      u_req        <= '0;
      u_req_valid  <= 1'b0;
    end else begin
      if (clr_i) u_clr_pend_q <= 1'b1;
      if (u_req_valid && u_req_ready) u_req_valid <= 1'b0;
      if (u_rsp_valid) u_busy_q <= 1'b0;
      if (!u_busy_q && !u_req_valid) begin
        if (u_clr_pend_q || clr_i) begin
          u_req        <= '{clr: 1'b1, rd: 1'b0, addr: '0};
          u_req_valid  <= 1'b1;
          u_clr_pend_q <= 1'b0;
        end else if (rd_req_i) begin
          u_req       <= '{clr: 1'b0, rd: 1'b1, addr: rd_addr_i};
          u_req_valid <= 1'b1;
          u_busy_q    <= 1'b1;
        end
      end
    end
  end

  cc_cdc_2phase #(.data_t(req_t)) u_req_cdc (
    .src_rst_ni (urst_ni),
    .src_clk_i  (uclk_i),
    .src_data_i (u_req),
    .src_valid_i(u_req_valid),
    .src_ready_o(u_req_ready),
    .dst_rst_ni (prst_ni),
    .dst_clk_i  (pclk_i),
    .dst_data_o (p_req),
    .dst_valid_o(p_req_valid),
    .dst_ready_i(1'b1)
  );

  assign clr_p = p_req_valid && p_req.clr;

  always_ff @(posedge pclk_i or negedge prst_ni) begin
    if (!prst_ni) begin
      p_rsp_valid_q <= 1'b0;
      p_rsp_data    <= '0;
    end else begin
      if (p_rsp_valid_q && p_rsp_ready) p_rsp_valid_q <= 1'b0;
      if (p_req_valid && p_req.rd) begin
        p_rsp_data    <= reg_at(p_req.addr);
        p_rsp_valid_q <= 1'b1;
      end
    end
  end

  cc_cdc_2phase #(.data_t(logic [31:0])) u_rsp_cdc (
    .src_rst_ni (prst_ni),
    .src_clk_i  (pclk_i),
    .src_data_i (p_rsp_data),
    .src_valid_i(p_rsp_valid_q),
    .src_ready_o(p_rsp_ready),
    .dst_rst_ni (urst_ni),
    .dst_clk_i  (uclk_i),
    .dst_data_o (u_rsp_data),
    .dst_valid_o(u_rsp_valid),
    .dst_ready_i(1'b1)
  );

  always_ff @(posedge uclk_i or negedge urst_ni) begin
    if (!urst_ni) begin
      rd_valid_o <= 1'b0;
      rd_data_o  <= '0;
    end else begin
      rd_valid_o <= u_rsp_valid;
      if (u_rsp_valid) rd_data_o <= u_rsp_data;
    end
  end

endmodule
