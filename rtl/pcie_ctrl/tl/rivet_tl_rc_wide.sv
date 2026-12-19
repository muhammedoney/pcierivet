// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Wire Cpl/CplD to the 128- or 256-bit Requester Completion port in the
// PG213 dword-aligned layout. The first wire beat holds the whole 3-DW
// header, so the first user beat is that beat with the header replaced by
// the descriptor; later beats pass through. Input beats are dense except
// the last.

module rivet_tl_rc_wide #(
  parameter int unsigned DATA_W = 128
) (
  input  logic                  clk_i,
  input  logic                  rst_ni,

  input  logic [DATA_W-1:0]     rx_tdata_i,
  input  logic [DATA_W/8-1:0]   rx_tkeep_i,
  input  logic                  rx_tlast_i,
  input  logic                  rx_tvalid_i,
  input  logic                  rx_abort_i,
  output logic                  rx_tready_o,

  output logic [DATA_W-1:0]     m_axis_rc_tdata,
  output logic [DATA_W/32-1:0]  m_axis_rc_tkeep,
  output logic                  m_axis_rc_tlast,
  output logic                  m_axis_rc_tvalid,
  input  logic                  m_axis_rc_tready,
  output logic [74:0]           m_axis_rc_tuser,

  output logic        rx_accept_o,
  output logic [7:0]  rx_hdr0_o,
  output logic [9:0]  rx_len_dw_o,
  output logic        tag_free_o,
  // Tags with a request outstanding. A completion for any other tag is an
  // Unexpected Completion: dropped, credits returned, unexp_o (2.3.2).
  input  logic [255:0] tag_pend_i = '1,
  output logic        unexp_o,
  // The last completion of a request was taken: its tag is free again.
  output logic        cpl_done_o,
  output logic [7:0]  cpl_tag_o,
  // A poisoned completion was taken (2.7.2.2).
  output logic        poison_o
);

  import rivet_pkg::*;

  localparam int unsigned ND = DATA_W / 32;

  typedef enum logic [1:0] {
    ST_IDLE  = 2'd0,
    ST_FIRST = 2'd1,
    ST_MORE  = 2'd2,
    ST_DROP  = 2'd3
  } st_e;

  st_e                 st_q;
  logic [DATA_W-1:0]   b0_q;
  logic [DATA_W/8-1:0] k0_q;
  logic                l0_q;
  logic [95:0]         desc;

  assign desc = rivet_rc_desc(b0_q[95:0]);

  function automatic logic [ND-1:0] dw_keep(input logic [DATA_W/8-1:0] k);
    logic [ND-1:0] r;
    for (int unsigned d = 0; d < ND; d++) r[d] = |k[4*d +: 4];
    return r;
  endfunction

  logic unexp;
  assign unexp = !tag_pend_i[desc[71:64]];
  assign rx_tready_o = (st_q == ST_IDLE) || (st_q == ST_DROP) ||
                       ((st_q == ST_MORE) && m_axis_rc_tready);

  assign m_axis_rc_tvalid = ((st_q == ST_FIRST) && !unexp) || ((st_q == ST_MORE) && rx_tvalid_i);
  assign m_axis_rc_tdata  = (st_q == ST_MORE) ? rx_tdata_i :
                            {b0_q[DATA_W-1:96], desc};
  assign m_axis_rc_tkeep  = (st_q == ST_MORE) ? dw_keep(rx_tkeep_i) :
                            (dw_keep(k0_q) | ND'(3'b111));
  assign m_axis_rc_tlast  = ((st_q == ST_FIRST) && l0_q) ||
                            ((st_q == ST_MORE) && rx_tlast_i);
  // RC tuser: [31:0] byte_en, [32] is_sof_0
  assign m_axis_rc_tuser  = {42'h0, (st_q == ST_FIRST), 32'h0000_000F};

  assign rx_hdr0_o   = b0_q[7:0];
  assign rx_len_dw_o = (b0_q[7:0] == RIVET_TLP_B0_CPLD) ?
                       ((desc[41:32] == 10'd0) ? 10'd1 : desc[41:32]) : 10'd0;
  logic taken;
  assign taken       = (st_q == ST_FIRST) && m_axis_rc_tvalid && m_axis_rc_tready;
  assign unexp_o     = (st_q == ST_FIRST) && unexp;
  assign rx_accept_o = taken || unexp_o;
  // desc DW0 bit 30: Request Completed; DW1 bit 14: Poisoned.
  assign cpl_done_o  = taken && desc[30];
  assign cpl_tag_o   = desc[71:64];
  assign tag_free_o  = cpl_done_o;
  assign poison_o    = taken && desc[46];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q <= ST_IDLE;
      b0_q <= '0;
      k0_q <= '0;
      l0_q <= 1'b0;
    end else if (rx_abort_i) begin
      st_q <= ST_IDLE;
    end else begin
      unique case (st_q)
        ST_IDLE: begin
          if (rx_tvalid_i && rx_tready_o) begin
            b0_q <= rx_tdata_i;
            k0_q <= rx_tkeep_i;
            l0_q <= rx_tlast_i;
            if ((rx_tdata_i[7:0] == RIVET_TLP_B0_CPL) ||
                (rx_tdata_i[7:0] == RIVET_TLP_B0_CPLD))
              st_q <= ST_FIRST;
            else if (!rx_tlast_i)
              st_q <= ST_DROP;
          end
        end
        ST_FIRST: begin
          if (unexp)
            st_q <= l0_q ? ST_IDLE : ST_DROP;
          else if (m_axis_rc_tvalid && m_axis_rc_tready)
            st_q <= l0_q ? ST_IDLE : ST_MORE;
        end
        ST_MORE: begin
          if (rx_tvalid_i && rx_tready_o && rx_tlast_i)
            st_q <= ST_IDLE;
        end
        ST_DROP: begin
          if (rx_tvalid_i && rx_tready_o && rx_tlast_i)
            st_q <= ST_IDLE;
        end
        default: st_q <= ST_IDLE;
      endcase
    end
  end

endmodule : rivet_tl_rc_wide
