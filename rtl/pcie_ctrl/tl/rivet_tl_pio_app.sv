// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// BAR0 Mem32 PIO on CQ/CC. Supports multi-DW MemWr/MemRd (Class B).
// CC uses the PG213 dword-aligned layout: descriptor DW1:DW0, then data0 :
// DW2, then two data DW per beat. One block RAM read port feeds the reads,
// so each later beat takes three cycles.
//
// DBG_EN=1: BAR0 byte offsets 0x8000-0x80FF go to an external debug page
// (fpga/common/rivet_dbg_regs.sv) instead of the RAM. A read fetches the
// addressed DW through dbg_rd_*; a read of more than one DW returns that DW
// followed by zeros. A write whose first DW is at 0x803C pulses dbg_clr_o;
// other writes to the page are dropped. If the page does not answer within
// 256 cycles the read returns 0xFFFF_FFFF.

module rivet_tl_pio_app #(
  parameter int unsigned PIO_N  = 256,
  parameter bit          DBG_EN = 1'b0
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic [63:0] m_axis_cq_tdata,
  input  logic [1:0]  m_axis_cq_tkeep,
  input  logic        m_axis_cq_tlast,
  input  logic        m_axis_cq_tvalid,
  output logic        m_axis_cq_tready,
  input  logic [87:0] m_axis_cq_tuser,

  output logic [63:0] s_axis_cc_tdata,
  output logic [1:0]  s_axis_cc_tkeep,
  output logic        s_axis_cc_tlast,
  output logic        s_axis_cc_tvalid,
  input  logic [3:0]  s_axis_cc_tready,
  output logic [32:0] s_axis_cc_tuser,

  // Debug page (DBG_EN=1; tie off dbg_rd_data_i and dbg_rd_valid_i otherwise)
  output logic        dbg_rd_req_o,
  output logic [5:0]  dbg_rd_addr_o,
  input  logic [31:0] dbg_rd_data_i,
  input  logic        dbg_rd_valid_i,
  output logic        dbg_clr_o
);

  import rivet_pkg::*;

  typedef enum logic [3:0] {
    ST_CQ0  = 4'd0,
    ST_CQ1  = 4'd1,
    ST_CQD  = 4'd2,
    ST_CC0  = 4'd3,
    ST_CC1  = 4'd4,
    ST_CCD  = 4'd5,
    ST_RD0  = 4'd6,
    ST_RD1  = 4'd7,
    ST_DBG  = 4'd8
  } st_e;

  st_e          st_q;
  logic [31:0]  addr_q;
  logic [15:0]  req_id_q;
  logic [7:0]   tag_q;
  logic [2:0]   tc_q;
  logic [2:0]   attr_q;
  logic [9:0]   len_q;
  logic [9:0]   rem_q;
  logic         is_wr_q;
  logic [3:0]   fbe_q;
  logic [3:0]   lbe_q;
  logic [31:0]  lo_q;       // low data DW of the next CC beat
  logic         dbg_q;      // request targets the debug page
  logic         dbg_sent_q;
  logic [7:0]   dbg_wait_q;
  logic [31:0]  dbg_data_q;
  // Block RAM. A 256:1 flip-flop read does not close at Gen2 pclk.
  localparam int unsigned PIO_AW = (PIO_N <= 1) ? 1 : $clog2(PIO_N);
  (* ram_style = "block" *) logic [31:0] pio_q [0:PIO_N-1];
  logic [31:0]       pio_rd_q;
  logic [PIO_AW-1:0] pio_raddr;
  logic              pio_ready;
  logic [PIO_AW-1:0] pio_init_q;
  logic              pio_we_lo;
  logic              pio_we_hi;
  logic [PIO_AW-1:0] pio_addr_lo;
  logic [PIO_AW-1:0] pio_addr_hi;
  logic [31:0]       pio_data_lo;
  logic [31:0]       pio_data_hi;
  logic [3:0]        pio_be_lo;   // byte enables of the two DW a beat writes
  logic [3:0]        pio_be_hi;

  assign m_axis_cq_tready = pio_ready &&
      ((st_q == ST_CQ0) || (st_q == ST_CQ1) || (st_q == ST_CQD));
  assign dbg_rd_req_o  = (st_q == ST_DBG) && !dbg_sent_q;
  assign dbg_rd_addr_o = addr_q[7:2];
  assign s_axis_cc_tuser  = rivet_cc_tuser_pack(1'b0);
  assign s_axis_cc_tkeep  = ((st_q == ST_CCD) && (rem_q < 10'd2)) ? 2'b01 : 2'b11;
  assign s_axis_cc_tvalid = (st_q == ST_CC0) || (st_q == ST_CC1) || (st_q == ST_CCD);
  assign s_axis_cc_tlast  = ((st_q == ST_CC1) && (len_q <= 10'd1)) ||
                            ((st_q == ST_CCD) && (rem_q <= 10'd2));

  always_comb begin
    s_axis_cc_tdata = '0;
    unique case (st_q)
      ST_CC0: begin
        // Byte Count and Lower Address from the byte enables (2.2.9).
        s_axis_cc_tdata[6:0]   = rivet_be_lower_addr(addr_q[6:0], fbe_q);
        s_axis_cc_tdata[28:16] = (rivet_be_byte_count(len_q, fbe_q, lbe_q) == 12'd0)
                                   ? 13'd4096 : {1'b0, rivet_be_byte_count(len_q, fbe_q, lbe_q)};
        s_axis_cc_tdata[42:32] = {1'b0, len_q};
        s_axis_cc_tdata[45:43] = 3'b000;               // SC
        s_axis_cc_tdata[63:48] = req_id_q;
      end
      // DW2: tag; Completer ID Enable 0, so the core uses its own ID.
      // DW2: Tag, then TC and Attr copied from the request (2.2.9).
      ST_CC1: s_axis_cc_tdata = {dbg_q ? dbg_data_q : pio_rd_q, 1'b0, attr_q, tc_q,
                                 17'h0, tag_q};
      ST_CCD: s_axis_cc_tdata = {((rem_q < 10'd2) || dbg_q) ? 32'h0 : pio_rd_q, lo_q};
      default: ;
    endcase
  end

  always_comb begin
    pio_raddr   = addr_q[2 +: PIO_AW];
    pio_we_lo   = 1'b0;
    pio_we_hi   = 1'b0;
    pio_addr_lo = addr_q[2 +: PIO_AW];
    pio_addr_hi = PIO_AW'(addr_q[2 +: PIO_AW] + 1'b1);
    pio_data_lo = m_axis_cq_tdata[31:0];
    pio_data_hi = m_axis_cq_tdata[63:32];
    // The first DW of a write takes First DW BE, its last DW Last DW BE.
    pio_be_lo   = (rem_q == len_q) ? fbe_q : ((rem_q == 10'd1) ? lbe_q : 4'hF);
    pio_be_hi   = (rem_q == 10'd2) ? lbe_q : 4'hF;
    // RD0 reads the low DW of the next beat and RD1 the high one. The address
    // only moves on a state change, so back-pressure cannot slip the data.
    if ((st_q == ST_RD1) || (st_q == ST_CCD))
      pio_raddr = PIO_AW'(addr_q[2 +: PIO_AW] + 1'b1);
    if (pio_ready && (st_q == ST_CQD) && m_axis_cq_tvalid && m_axis_cq_tready && !dbg_q &&
        is_wr_q) begin  // only a Memory Write writes: a Message with data does not
      if (rem_q != 10'd0)
        pio_we_lo = 1'b1;
      if ((rem_q > 10'd1) && m_axis_cq_tkeep[1])
        pio_we_hi = 1'b1;
    end
  end

  // Port A has no reset. An async reset on this process blocks block RAM.
  logic [3:0]        pio_we_a;   // per byte
  logic [PIO_AW-1:0] pio_waddr_a;
  logic [31:0]       pio_wdata_a;

  always_comb begin
    pio_we_a    = 4'h0;
    pio_waddr_a = pio_init_q;
    pio_wdata_a = '0;
    if (!pio_ready)
      pio_we_a = 4'hF;
    else if (pio_we_lo) begin
      pio_we_a    = pio_be_lo;
      pio_waddr_a = pio_addr_lo;
      pio_wdata_a = pio_data_lo;
    end
  end

  // Byte-write block RAM: one write enable per byte lane.
  always_ff @(posedge clk_i) begin
    for (int b = 0; b < 4; b++)
      if (pio_we_a[b])
        pio_q[pio_waddr_a][8*b +: 8] <= pio_wdata_a[8*b +: 8];
    pio_rd_q <= pio_q[pio_raddr];
  end

  always_ff @(posedge clk_i) begin
    for (int b = 0; b < 4; b++)
      if (rst_ni && pio_we_hi && pio_be_hi[b])
        pio_q[pio_addr_hi][8*b +: 8] <= pio_data_hi[8*b +: 8];
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q     <= ST_CQ0;
      addr_q   <= '0;
      req_id_q <= '0;
      tag_q    <= '0;
      tc_q     <= '0;
      attr_q   <= '0;
      len_q    <= '0;
      rem_q    <= '0;
      is_wr_q  <= 1'b0;
      fbe_q       <= '0;
      lbe_q       <= '0;
      lo_q        <= '0;
      pio_ready   <= 1'b0;
      pio_init_q  <= '0;
      dbg_q       <= 1'b0;
      dbg_sent_q  <= 1'b0;
      dbg_wait_q  <= '0;
      dbg_data_q  <= '0;
      dbg_clr_o   <= 1'b0;
    end else if (!pio_ready) begin
      if (pio_init_q == PIO_AW'(PIO_N - 1))
        pio_ready <= 1'b1;
      else
        pio_init_q <= pio_init_q + 1'b1;
    end else begin
      dbg_clr_o <= 1'b0;
      unique case (st_q)
        ST_CQ0: begin
          if (m_axis_cq_tvalid && m_axis_cq_tready) begin
            addr_q <= {m_axis_cq_tdata[31:2], 2'b00};
            dbg_q  <= DBG_EN && (m_axis_cq_tdata[15:8] == 8'h80);
            fbe_q  <= rivet_cq_tuser_first_be(m_axis_cq_tuser);
            lbe_q  <= rivet_cq_tuser_last_be(m_axis_cq_tuser);
            st_q   <= ST_CQ1;
          end
        end
        ST_CQ1: begin
          if (m_axis_cq_tvalid && m_axis_cq_tready) begin
            len_q    <= m_axis_cq_tdata[9:0];
            rem_q    <= m_axis_cq_tdata[9:0];
            is_wr_q  <= (m_axis_cq_tdata[14:11] == RIVET_CQ_REQ_MEMWR);
            req_id_q <= m_axis_cq_tdata[31:16];
            tag_q    <= m_axis_cq_tdata[39:32];
            tc_q     <= m_axis_cq_tdata[59:57];
            attr_q   <= m_axis_cq_tdata[62:60];
            if (m_axis_cq_tlast) begin
              // Only a Memory Read is completed. A Message without data is
              // posted: no Completion (2.2.8).
              if (m_axis_cq_tdata[14:11] == RIVET_CQ_REQ_MEMRD)
                st_q <= dbg_q ? ST_DBG : ST_CC0;
              else
                st_q <= ST_CQ0;
            end else
              st_q <= ST_CQD;
          end
        end
        ST_CQD: begin
          if (m_axis_cq_tvalid && m_axis_cq_tready) begin
            automatic logic [31:0] waddr = addr_q;
            automatic logic [9:0]  wrem  = rem_q;
            if (dbg_q && (rem_q == len_q) && (rem_q != 10'd0) && (addr_q[7:2] == 6'd15) && is_wr_q)
              dbg_clr_o <= 1'b1;
            // 64-bit CQ: up to two DW per beat
            if (wrem != 10'd0) begin
              waddr = waddr + 32'd4;
              wrem  = wrem - 10'd1;
            end
            if (wrem != 10'd0 && m_axis_cq_tkeep[1]) begin
              waddr = waddr + 32'd4;
              wrem  = wrem - 10'd1;
            end
            addr_q <= waddr;
            rem_q  <= wrem;
            if (m_axis_cq_tlast || wrem == 10'd0)
              st_q <= ST_CQ0; // Posted write — no completion
            else
              st_q <= ST_CQD;
          end
        end
        ST_CC0: begin
          if (s_axis_cc_tvalid && s_axis_cc_tready[0])
            st_q <= ST_CC1;
        end
        ST_CC1: begin
          if (s_axis_cc_tvalid && s_axis_cc_tready[0]) begin
            if (len_q <= 10'd1) begin
              rem_q <= 10'd0;
              st_q  <= ST_CQ0;
            end else begin
              addr_q <= addr_q + 32'd4;
              rem_q  <= len_q - 10'd1;
              st_q   <= ST_RD0;
            end
          end
        end
        ST_DBG: begin
          dbg_sent_q <= 1'b1;
          dbg_wait_q <= dbg_wait_q + 8'd1;
          if (dbg_rd_valid_i || (dbg_wait_q == 8'hFF)) begin
            dbg_data_q <= dbg_rd_valid_i ? dbg_rd_data_i : 32'hFFFF_FFFF;
            dbg_sent_q <= 1'b0;
            dbg_wait_q <= '0;
            st_q       <= ST_CC0;
          end
        end
        ST_RD0: st_q <= ST_RD1;
        ST_RD1: begin
          lo_q <= dbg_q ? 32'h0 : pio_rd_q;
          st_q <= ST_CCD;
        end
        ST_CCD: begin
          if (s_axis_cc_tvalid && s_axis_cc_tready[0]) begin
            if (rem_q <= 10'd2) begin
              rem_q <= 10'd0;
              st_q  <= ST_CQ0;
            end else begin
              addr_q <= addr_q + 32'd8;
              rem_q  <= rem_q - 10'd2;
              st_q   <= ST_RD0;
            end
          end
        end
        default: st_q <= ST_CQ0;
      endcase
    end
  end

  wire unused_keep = |m_axis_cq_tkeep;

endmodule : rivet_tl_pio_app
