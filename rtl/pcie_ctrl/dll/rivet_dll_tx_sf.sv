// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Store-and-forward packet FIFO on the TL->DLL transmit path.
//
// The TLP framer is cut-through: once it starts a TLP it must receive every
// following beat on consecutive cycles, because PCIe allows no gap inside a
// TLP on the link. The transaction layer can pause in the middle of a packet
// (realignment in rivet_tl_rq, or a user that drops tvalid mid-packet), so
// this FIFO releases a packet's first beat only once its last beat has been
// written. A packet then leaves back to back while the consumer is ready.
//
// DEPTH is in beats and must be a power of two holding at least one whole
// maximum-size TLP; twice that keeps full throughput for back-to-back
// maximum-size TLPs.

module rivet_dll_tx_sf #(
  parameter int unsigned DATA_W = 64,
  parameter int unsigned DEPTH  = 1024
) (
  input  logic                clk_i,
  input  logic                rst_ni,

  input  logic [DATA_W-1:0]   s_tdata_i,
  input  logic [DATA_W/8-1:0] s_tkeep_i,
  input  logic                s_tlast_i,
  input  logic                s_tvalid_i,
  output logic                s_tready_o,

  output logic [DATA_W-1:0]   m_tdata_o,
  output logic [DATA_W/8-1:0] m_tkeep_o,
  output logic                m_tlast_o,
  output logic                m_tvalid_o,
  input  logic                m_tready_i
);

  localparam int unsigned KEEP_W = DATA_W / 8;
  localparam int unsigned AW     = (DEPTH <= 2) ? 1 : $clog2(DEPTH);
  localparam int unsigned EW     = DATA_W + KEEP_W + 1;

`ifndef SYNTHESIS
  initial begin
    if ((1 << AW) != DEPTH)
      $error("rivet_dll_tx_sf DEPTH (%0d) must be a power of two", DEPTH);
  end
`endif

  (* ram_style = "block" *) logic [EW-1:0] mem [0:DEPTH-1];
  logic [AW:0]   wr_ptr_q, rd_ptr_q;
  logic [AW:0]   part_q;        // beats of the packet being written
  logic [AW:0]   ready_q;       // beats of whole packets, not yet read
  logic [EW-1:0] ram_q;
  logic          inflight_q;    // RAM read issued last cycle
  logic [EW-1:0] buf_q [2];     // output skid, entry 0 is presented
  logic [1:0]    buf_n_q;

  logic full, wr, re, pop;
  logic [1:0] occ_after_pop;

  assign full  = (wr_ptr_q[AW] != rd_ptr_q[AW]) &&
                 (wr_ptr_q[AW-1:0] == rd_ptr_q[AW-1:0]);

  assign s_tready_o = !full;
  assign wr         = s_tvalid_i && !full;

  assign m_tvalid_o = (buf_n_q != 2'd0);
  assign {m_tlast_o, m_tkeep_o, m_tdata_o} = buf_q[0];
  assign pop        = m_tvalid_o && m_tready_i;

  // Entries the output skid will hold after this cycle's pop, counting the
  // read already in flight. Issue another read only if it will fit.
  assign occ_after_pop = buf_n_q + {1'b0, inflight_q} - {1'b0, pop};
  assign re            = (ready_q != '0) && (occ_after_pop < 2'd2);

  always_ff @(posedge clk_i) begin
    if (wr) mem[wr_ptr_q[AW-1:0]] <= {s_tlast_i, s_tkeep_i, s_tdata_i};
    if (re) ram_q <= mem[rd_ptr_q[AW-1:0]];
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wr_ptr_q   <= '0;
      rd_ptr_q   <= '0;
      part_q     <= '0;
      ready_q    <= '0;
      inflight_q <= 1'b0;
      buf_q[0]   <= '0;
      buf_q[1]   <= '0;
      buf_n_q    <= '0;
    end else begin
      if (wr) wr_ptr_q <= wr_ptr_q + 1'b1;
      if (re) rd_ptr_q <= rd_ptr_q + 1'b1;
      // A packet's beats become readable together, when its last beat is
      // written.
      part_q  <= (wr && s_tlast_i) ? '0 : (part_q + (AW+1)'(wr));
      ready_q <= ready_q + ((wr && s_tlast_i) ? (part_q + 1'b1) : '0) - (AW+1)'(re);

      inflight_q <= re;

      // Pop entry 0, then append the beat returning from the RAM.
      begin
        logic [EW-1:0] b0, b1;
        logic [1:0]    n;
        b0 = buf_q[0];
        b1 = buf_q[1];
        n  = buf_n_q;
        if (pop) begin
          b0 = b1;
          n  = n - 2'd1;
        end
        if (inflight_q) begin
          if (n == 2'd0) b0 = ram_q;
          else           b1 = ram_q;
          n = n + 2'd1;
        end
        buf_q[0] <= b0;
        buf_q[1] <= b1;
        buf_n_q  <= n;
      end
    end
  end

endmodule : rivet_dll_tx_sf
