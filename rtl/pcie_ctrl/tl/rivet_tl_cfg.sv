// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Fabric Type 0 CfgRd0/CfgWr0 completer. Config file is rivet_tl_cfg_space.
// Also the UR completer for requests rivet_tl_cq does not forward (ur_*).

module rivet_tl_cfg #(
  parameter int unsigned MODE = 0
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  // Downstream ports compare a config TLP bus number to this byte.
  input  logic [7:0]  primary_bus_i = 8'h00,
  // {bus, devfn} of this function: bus and device from the last Type 0
  // CfgWr it received, function 0. Upstream-facing modes only; downstream
  // modes keep RIVET_OWN_ID.
  output logic [15:0] own_id_o,
  // Conventional reset (Hot Reset, or DL_Down on an upstream port): the
  // captured ID returns to RIVET_OWN_ID.
  input  logic        soft_rst_i,

  input  logic [63:0] rx_tdata_i,
  input  logic [7:0]  rx_tkeep_i,
  input  logic        rx_tlast_i,
  input  logic        rx_tvalid_i,
  output logic        rx_tready_o,

  output logic [63:0] tx_tdata_o,
  output logic [7:0]  tx_tkeep_o,
  output logic        tx_tlast_o,
  output logic        tx_tvalid_o,
  input  logic        tx_tready_i,

  // Config-space access
  output logic        fab_req_o,
  output logic        fab_write_o,
  output logic [9:0]  fab_addr_o,
  output logic [3:0]  fab_be_o,
  output logic [31:0] fab_wdata_o,
  input  logic [31:0] fab_rdata_i,
  input  logic        fab_ack_i,
  input  logic        fab_busy_i,

  // Unsupported Request from rivet_tl_cq: one Completion with status UR,
  // taken between configuration requests. ur_ack_o pulses when taken.
  input  logic        ur_req_i = 1'b0,
  input  logic [15:0] ur_req_id_i = 16'h0,
  input  logic [7:0]  ur_tag_i = 8'h0,
  input  logic [11:0] ur_byte_cnt_i = 12'h0,
  input  logic [6:0]  ur_lower_addr_i = 7'h0,
  input  logic        ur_lock_i = 1'b0,   // a locked read: CplLk (2.2.9)
  // PME_Turn_Off received: answer with PME_TO_Ack (5.3.3.2.1), taken as a
  // UR request is; ack pulses when the Message is built.
  input  logic        pme_to_req_i = 1'b0,
  output logic        pme_to_ack_o,
  // Error Messages to send (6.2.5), {ERR_FATAL, ERR_NONFATAL, ERR_COR}: taken
  // after a UR and a PME_TO_Ack, Fatal first; ack pulses for the one built.
  input  logic [2:0]  err_msg_pend_i = 3'b000,
  output logic [2:0]  err_msg_ack_o,
  output logic        ur_ack_o,
  // Pulses for every UR this block sends (Device Status UR Detected).
  output logic        ur_event_o,
  // A poisoned request arrived (2.7.2): Detected Parity Error, and its
  // severity in Device Status.
  output logic        poison_event_o,

  output logic        rx_accept_o,
  output logic [7:0]  rx_hdr0_o,
  output logic [9:0]  rx_len_dw_o,
  output logic        tx_accept_o,
  output logic [7:0]  tx_hdr0_o,
  output logic [9:0]  tx_len_dw_o
);

  import rivet_pkg::*;

  localparam bit IS_DOWNSTREAM =
      (MODE == RIVET_MODE_RC) || (MODE == RIVET_MODE_DSP);

  typedef enum logic [2:0] {
    ST_RX    = 3'd0,
    ST_SPACE = 3'd1,
    ST_TX0   = 3'd2,
    ST_TX1   = 3'd3
  } st_e;

  st_e          st_q;
  logic [127:0] rx_q;
  logic         have_lo_q;
  logic [7:0]   hdr0_q;
  logic [127:0] tx_q;
  logic         tx_has_data_q;
  logic [9:0]   tx_len_q;
  logic [9:0]   reg_dw_q;
  logic [3:0]   fbe_q;
  logic [31:0]  wdata_q;
  logic         is_wr_q;
  logic         fab_req_q;
  logic [15:0]  own_id_q;
  logic         ur_event_q;
  logic [2:0]   cpl_tc_q;    // the config request's TC and Attr, for its Completion (2.2.9)
  logic [2:0]   cpl_attr_q;
  logic         poison_q;

  logic is_cfgrd, is_cfgwr;
  logic [9:0] req_len;

  // Every configuration request is taken (and its credits returned). An
  // upstream-facing function completes Type 1 with UR: it has no bus below.
  function automatic logic is_cfg_b0(input logic [7:0] b0);
    return (b0 == RIVET_TLP_B0_CFGRD0) || (b0 == RIVET_TLP_B0_CFGWR0) ||
           (b0 == RIVET_TLP_B0_CFGRD1) || (b0 == RIVET_TLP_B0_CFGWR1);
  endfunction

  function automatic logic is_cfg_wr_b0(input logic [7:0] b0);
    if (b0 == RIVET_TLP_B0_CFGWR0)
      return 1'b1;
    if (IS_DOWNSTREAM && (b0 == RIVET_TLP_B0_CFGWR1))
      return 1'b1;
    return 1'b0;
  endfunction

  assign is_cfgrd = (hdr0_q == RIVET_TLP_B0_CFGRD0) ||
                    (IS_DOWNSTREAM && (hdr0_q == RIVET_TLP_B0_CFGRD1));
  assign is_cfgwr = is_cfg_wr_b0(hdr0_q);
  assign req_len  = rivet_tlp_len_dw(rx_q[23:16], rx_q[31:24]);

  assign own_id_o    = own_id_q;
  // A UR waits for the end of a request in progress (have_lo_q).
  logic ur_take;
  assign ur_take     = (st_q == ST_RX) && ur_req_i && !have_lo_q;
  assign ur_ack_o    = ur_take;
  // A UR goes first; PME_TO_Ack waits for it.
  logic pme_take;
  assign pme_take    = (st_q == ST_RX) && pme_to_req_i && !ur_req_i && !have_lo_q;
  assign ur_event_o  = ur_event_q;
  assign poison_event_o = poison_q;
  assign pme_to_ack_o   = pme_take;
  logic err_take;
  logic [2:0] err_pick;
  assign err_take    = (st_q == ST_RX) && (err_msg_pend_i != 3'b000) && !ur_req_i &&
                       !pme_to_req_i && !have_lo_q;
  assign err_pick    = err_msg_pend_i[2] ? 3'b100 : err_msg_pend_i[1] ? 3'b010 : 3'b001;
  assign err_msg_ack_o = err_take ? err_pick : 3'b000;
  assign rx_tready_o = (st_q == ST_RX) && !fab_busy_i && !ur_take && !pme_take && !err_take;

  assign tx_tdata_o  = (st_q == ST_TX1) ? tx_q[127:64] : tx_q[63:0];
  assign tx_tkeep_o  = (st_q == ST_TX1) ? (tx_has_data_q ? 8'hFF : 8'h0F) : 8'hFF;
  assign tx_tlast_o  = (st_q == ST_TX1);
  assign tx_tvalid_o = (st_q == ST_TX0) || (st_q == ST_TX1);

  assign rx_hdr0_o   = hdr0_q;
  // Data credits of every CfgWr, a Type 1 one at an Endpoint (UR) too.
  assign rx_len_dw_o = ((hdr0_q == RIVET_TLP_B0_CFGWR0) || (hdr0_q == RIVET_TLP_B0_CFGWR1))
                       ? ((req_len == 10'd0) ? 10'd1 : req_len) : 10'd0;
  assign tx_hdr0_o   = tx_q[7:0];
  assign tx_len_dw_o = tx_len_q;
  assign rx_accept_o = rx_tvalid_i && rx_tready_o && rx_tlast_i &&
                       is_cfg_b0(have_lo_q ? hdr0_q : rx_tdata_i[7:0]);
  assign tx_accept_o = tx_tvalid_o && tx_tready_i && tx_tlast_o;

  assign fab_req_o   = fab_req_q;
  assign fab_write_o = is_wr_q;
  assign fab_addr_o  = reg_dw_q;
  assign fab_be_o    = fbe_q;
  assign fab_wdata_o = wdata_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q          <= ST_RX;
      own_id_q      <= RIVET_OWN_ID;
      rx_q          <= '0;
      have_lo_q     <= 1'b0;
      hdr0_q        <= '0;
      tx_q          <= '0;
      tx_has_data_q <= 1'b0;
      tx_len_q      <= '0;
      reg_dw_q      <= '0;
      fbe_q         <= '0;
      wdata_q       <= '0;
      is_wr_q       <= 1'b0;
      fab_req_q     <= 1'b0;
      ur_event_q    <= 1'b0;
      cpl_tc_q      <= 3'd0;
      cpl_attr_q    <= 3'd0;
      poison_q      <= 1'b0;
    end else begin
      fab_req_q  <= 1'b0;
      ur_event_q <= 1'b0;
      poison_q   <= 1'b0;

      unique case (st_q)
        ST_RX: begin
          if (ur_take) begin
            ur_event_q    <= 1'b1;
            // Cpl, status UR (2.2.9): Completer ID ours, the request's
            // Requester ID, tag, Byte Count and Lower Address.
            is_wr_q       <= 1'b0;
            tx_has_data_q <= 1'b0;
            tx_len_q      <= 10'd0;
            tx_q[7:0]     <= ur_lock_i ? 8'h0B : RIVET_TLP_B0_CPL;  // CplLk to a locked read
            tx_q[15:8]    <= 8'h00;
            tx_q[23:16]   <= 8'h00;
            tx_q[31:24]   <= 8'h00;
            tx_q[39:32]   <= own_id_q[15:8];
            tx_q[47:40]   <= own_id_q[7:0];
            tx_q[55:48]   <= {3'b001, 1'b0, ur_byte_cnt_i[11:8]};
            tx_q[63:56]   <= ur_byte_cnt_i[7:0];
            tx_q[71:64]   <= ur_req_id_i[15:8];
            tx_q[79:72]   <= ur_req_id_i[7:0];
            tx_q[87:80]   <= ur_tag_i;
            tx_q[95:88]   <= {1'b0, ur_lower_addr_i};
            st_q          <= ST_TX0;
          end
          if (pme_take) begin
            // PME_TO_Ack: Msg, 4-DW header without data (16 bytes, no data
            // credits), gathered and routed to the RC (101), code 0x1B.
            is_wr_q       <= 1'b0;
            tx_has_data_q <= 1'b1;
            tx_len_q      <= 10'd0;
            tx_q          <= '0;
            tx_q[7:0]     <= 8'h35;
            tx_q[39:32]   <= own_id_q[15:8];
            tx_q[47:40]   <= own_id_q[7:0];
            tx_q[63:56]   <= 8'h1B;
            st_q          <= ST_TX0;
          end
          if (err_take) begin
            // ERR_COR / ERR_NONFATAL / ERR_FATAL: Msg, 4-DW header without data,
            // routed to the Root Complex (000), TC0, codes 30h, 31h, 33h.
            is_wr_q       <= 1'b0;
            tx_has_data_q <= 1'b1;
            tx_len_q      <= 10'd0;
            tx_q          <= '0;
            tx_q[7:0]     <= RIVET_TLP_B0_MSG;
            tx_q[39:32]   <= own_id_q[15:8];
            tx_q[47:40]   <= own_id_q[7:0];
            tx_q[63:56]   <= err_pick[2] ? 8'h33 : err_pick[1] ? 8'h31 : 8'h30;
            st_q          <= ST_TX0;
          end
          if (rx_tvalid_i && rx_tready_o) begin
            if (!have_lo_q) begin
              rx_q[63:0] <= rx_tdata_i;
              hdr0_q     <= rx_tdata_i[7:0];
              have_lo_q  <= 1'b1;
            end else begin
              rx_q[127:64] <= rx_tdata_i;
            end
            if (rx_tlast_i) begin
              automatic logic [7:0] b0;
              automatic logic       poisoned;
              b0 = have_lo_q ? hdr0_q : rx_tdata_i[7:0];
              // EP, header byte 2 bit 6, on a write: discard it with UR (2.7.2.2).
              poisoned = is_cfg_wr_b0(b0) && (have_lo_q ? rx_q[22] : rx_tdata_i[22]);
              have_lo_q <= 1'b0;
              if (is_cfg_b0(b0)) begin
                // Stash requester ID / tag for Cpl. Byte 8 of a 3DW header is the bus.
                tx_q[71:64] <= have_lo_q ? rx_q[39:32] : 8'h00;
                tx_q[79:72] <= have_lo_q ? rx_q[47:40] : 8'h00;
                tx_q[87:80] <= have_lo_q ? rx_q[55:48] : 8'h00;
                cpl_tc_q    <= have_lo_q ? rx_q[14:12] : 3'd0;
                cpl_attr_q  <= have_lo_q ? {rx_q[10], rx_q[21:20]} : 3'd0;
                // EP/USP complete Type 0 to function 0, the only function this
                // single-function device has (7.3.1: UR to the others, and a
                // CfgWr there captures no ID). Downstream completes only its
                // primary bus.
                if (!poisoned &&
                    (IS_DOWNSTREAM ? (rx_tdata_i[7:0] == primary_bus_i)
                                   : ((rx_tdata_i[10:8] == 3'd0) &&
                                     ((b0 == RIVET_TLP_B0_CFGRD0) || (b0 == RIVET_TLP_B0_CFGWR0))))) begin
                  // Byte 10 [3:0] is the Extended Register Number, byte 11
                  // [7:2] the Register Number: 0x100-0xFFF must not alias
                  // into the first 256 bytes.
                  reg_dw_q  <= {rx_tdata_i[19:16], rx_tdata_i[31:26]};
                  fbe_q     <= have_lo_q ? rx_q[59:56] : 4'hF;
                  wdata_q   <= rx_tdata_i[63:32];
                  is_wr_q   <= is_cfg_wr_b0(b0);
                  fab_req_q <= 1'b1;
                  st_q <= ST_SPACE;
                  // PCIe Base 2.2.6.2: capture bus and device from every
                  // Type 0 CfgWr. Byte 8 is the bus, byte 9 {device, function}.
                  if (!IS_DOWNSTREAM && (b0 == RIVET_TLP_B0_CFGWR0))
                    own_id_q <= {rx_tdata_i[7:0], rx_tdata_i[15:11], 3'b000};
                end else begin
                  is_wr_q       <= 1'b0;
                  tx_has_data_q <= 1'b0;
                  tx_len_q      <= 10'd0;
                  tx_q[7:0]     <= RIVET_TLP_B0_CPL;
                  tx_q[15:8]    <= {1'b0, have_lo_q ? rx_q[14:12] : 3'd0, 1'b0, have_lo_q && rx_q[10], 2'b00};
                  tx_q[23:16]   <= {2'b00, have_lo_q ? rx_q[21:20] : 2'b00, 4'h0};
                  tx_q[31:24]   <= 8'h00;
                  tx_q[39:32]   <= own_id_q[15:8];
                  tx_q[47:40]   <= own_id_q[7:0];
                  tx_q[55:48]   <= 8'h20; // status UR in [7:5]
                  ur_event_q    <= 1'b1;
                  tx_q[63:56]   <= 8'h04;
                  poison_q      <= poisoned;
                  tx_q[95:88]   <= 8'h00; // Lower Address
                  st_q <= ST_TX0;
                end
              end
            end
          end
        end
        ST_SPACE: begin
          if (fab_ack_i) begin
            tx_has_data_q <= !is_wr_q;
            tx_len_q      <= is_wr_q ? 10'd0 : 10'd1;
            tx_q[7:0]   <= is_wr_q ? RIVET_TLP_B0_CPL : RIVET_TLP_B0_CPLD;
            tx_q[15:8]  <= {1'b0, cpl_tc_q, 1'b0, cpl_attr_q[2], 2'b00};
            tx_q[23:16] <= {2'b00, cpl_attr_q[1:0], 4'h0};
            tx_q[31:24] <= is_wr_q ? 8'h00 : 8'h01;
            tx_q[39:32] <= own_id_q[15:8]; // Completer ID: bus
            tx_q[47:40] <= own_id_q[7:0];  // device, function
            tx_q[55:48] <= 8'h00;
            tx_q[63:56] <= 8'h04; // byte count
            tx_q[95:88] <= 8'h00;
            if (!is_wr_q) begin
              tx_q[103:96]  <= fab_rdata_i[7:0];
              tx_q[111:104] <= fab_rdata_i[15:8];
              tx_q[119:112] <= fab_rdata_i[23:16];
              tx_q[127:120] <= fab_rdata_i[31:24];
            end
            st_q <= ST_TX0;
          end
        end
        ST_TX0: begin
          if (tx_tvalid_o && tx_tready_i) st_q <= ST_TX1;
        end
        ST_TX1: begin
          if (tx_tvalid_o && tx_tready_i) st_q <= ST_RX;
        end
        default: st_q <= ST_RX;
      endcase
      if (soft_rst_i)
        own_id_q <= RIVET_OWN_ID;
    end
  end

  wire unused_keep = |rx_tkeep_i;
  wire unused_rd   = is_cfgrd;

endmodule : rivet_tl_cfg
