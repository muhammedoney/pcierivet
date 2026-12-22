// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Lane-to-lane deskew for Gen1/Gen2 (8b/10b symbols, two per lane per pclk
// in the low 16 bits of each lane). Board traces and the PHY deliver lanes
// up to several symbol times apart; everything after this block (ordered-set
// detection, lane-number handshake, packet framing) assumes the same symbol
// time on every lane.
//
// Each lane keeps a short history of received symbols and is read out MAXD
// symbols late at most. Alignment uses COM: after MAXD + 1 symbol times with
// no COM on any lane, the next COM opens a window of MAXD + 1 symbols, and
// each lane that shows a COM in it is delayed so its COM lines up with the
// latest one. While locked, a COM that leaves some aligned lanes without one
// at the same position starts a new search (for example after a PHY elastic
// buffer added or removed a SKP on one lane only).
//
// Gen3 and above, and a single lane, pass straight through.

module rivet_mac_rx_deskew #(
  parameter int unsigned LANES           = 1,
  parameter int unsigned PIPE_DATA_WIDTH = 16,
  parameter int unsigned MAXD            = 6    // largest skew corrected, in symbols
) (
  input  logic                              pclk_i,
  input  logic                              rst_ni,
  input  logic [2:0]                        rate_i,

  input  logic [PIPE_DATA_WIDTH*LANES-1:0]  data_i,
  input  logic [2*LANES-1:0]                datak_i,
  input  logic [LANES-1:0]                  valid_i,
  input  logic [LANES-1:0]                  os_i,
  input  logic [LANES-1:0]                  start_i,

  output logic [PIPE_DATA_WIDTH*LANES-1:0]  data_o,
  output logic [2*LANES-1:0]                datak_o,
  output logic [LANES-1:0]                  valid_o,
  output logic [LANES-1:0]                  os_o,
  output logic [LANES-1:0]                  start_o,
  output logic                              locked_o
);
  import rivet_pkg::*;

  localparam int unsigned PW  = PIPE_DATA_WIDTH;
  // The closing cycle can take one symbol past the window, so a delay can
  // reach MAXD + 1.
  localparam int unsigned EXT = MAXD + 3;            // symbols visible per lane
  localparam int unsigned DW  = $clog2(MAXD + 2);
  localparam int unsigned TW  = 8;                   // window/gap counters

  typedef struct packed {
    logic       v;
    logic       k;
    logic [7:0] d;
  } sym_t;

  logic gen12;
  assign gen12 = (rate_i == RIVET_PIPE_RATE_GEN1) || (rate_i == RIVET_PIPE_RATE_GEN2);

  generate
    if (LANES == 1) begin : g_bypass
      assign data_o   = data_i;
      assign datak_o  = datak_i;
      assign valid_o  = valid_i;
      assign os_o     = os_i;
      assign start_o  = start_i;
      assign locked_o = 1'b1;
    end else begin : g_deskew
      // hist[l][0] is the newest stored symbol.
      sym_t             hist_q   [LANES][EXT-2];
      logic [DW-1:0]    dly_q    [LANES];
      logic [LANES-1:0] member_q;            // lanes aligned at the last lock
      logic             locked_q;
      logic             win_q;               // window open
      logic [TW-1:0]    win_left_q;          // symbols left in the window
      logic [TW-1:0]    quiet_q;             // symbols since the last COM
      logic [LANES-1:0] seen_q;              // lane has its COM in the window
      // Ages stop at MAXD + 1, the largest delay, so they need no more bits.
      logic [DW-1:0]    age_q    [LANES];    // symbols since that COM
      // Window close, second cycle. The close cycle stores each lane's age and
      // membership; the next cycle takes the minimum and sets the delays. Every
      // age grows by the same amount per cycle, so the differences, and with
      // them the delays, are the same one cycle later. This keeps the COM
      // compare on the raw PIPE data out of the minimum and the subtract.
      logic             close_q;
      logic [DW-1:0]    close_age_q [LANES];
      logic [LANES-1:0] close_mem_q;

      sym_t             ext      [LANES][EXT];
      sym_t             o0       [LANES], o1 [LANES];
      logic [LANES-1:0] com0, com1;          // COM at input symbol 0 / 1
      logic [LANES-1:0] ocom0, ocom1;        // COM at output symbol 0 / 1
      logic             any_com;
      logic             mismatch;

      always_comb begin
        for (int l = 0; l < LANES; l++) begin
          ext[l][0] = '{v: valid_i[l], k: datak_i[2*l + 1], d: data_i[l*PW + 8 +: 8]};
          ext[l][1] = '{v: valid_i[l], k: datak_i[2*l],     d: data_i[l*PW +: 8]};
          for (int i = 2; i < EXT; i++) ext[l][i] = hist_q[l][i-2];
          o0[l] = ext[l][32'(dly_q[l]) + 1];   // older symbol of the pair
          o1[l] = ext[l][32'(dly_q[l])];
          com0[l]  = valid_i[l] && datak_i[2*l]     && (data_i[l*PW +: 8]     == RIVET_SYM_COM);
          com1[l]  = valid_i[l] && datak_i[2*l + 1] && (data_i[l*PW + 8 +: 8] == RIVET_SYM_COM);
          ocom0[l] = o0[l].v && o0[l].k && (o0[l].d == RIVET_SYM_COM);
          ocom1[l] = o1[l].v && o1[l].k && (o1[l].d == RIVET_SYM_COM);
        end
        any_com  = |(com0 | com1);
        mismatch = locked_q && (member_q != '0) &&
                   ((((ocom0 & member_q) != '0) && ((ocom0 & member_q) != member_q)) ||
                    (((ocom1 & member_q) != '0) && ((ocom1 & member_q) != member_q)));
      end

      always_ff @(posedge pclk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          for (int l = 0; l < LANES; l++) begin
            for (int i = 0; i < EXT - 2; i++) hist_q[l][i] <= '0;
            dly_q[l] <= '0;
            age_q[l] <= '0;
            close_age_q[l] <= '0;
          end
          member_q   <= '0;
          locked_q   <= 1'b0;
          win_q      <= 1'b0;
          win_left_q <= '0;
          quiet_q    <= '0;
          seen_q     <= '0;
          close_q    <= 1'b0;
          close_mem_q <= '0;
        end else if (!gen12) begin
          locked_q <= 1'b0;
          win_q    <= 1'b0;
          quiet_q  <= '0;
          seen_q   <= '0;
          close_q  <= 1'b0;
        end else begin
          for (int l = 0; l < LANES; l++)
            for (int i = 0; i < EXT - 2; i++) hist_q[l][i] <= ext[l][i];

          quiet_q <= any_com ? (com1 != '0 ? TW'(0) : TW'(1))
                             : ((quiet_q > TW'(MAXD + 1)) ? quiet_q : quiet_q + TW'(2));

          close_q <= 1'b0;
          if (close_q) begin
            logic [DW-1:0] a_min;
            a_min = '1;
            for (int l = 0; l < LANES; l++)
              if (close_mem_q[l] && (close_age_q[l] < a_min)) a_min = close_age_q[l];
            for (int l = 0; l < LANES; l++)
              if (close_mem_q[l]) dly_q[l] <= close_age_q[l] - a_min;
            member_q <= close_mem_q;
            locked_q <= 1'b1;
          end

          if (mismatch) begin
            locked_q <= 1'b0;
            win_q    <= 1'b0;
            seen_q   <= '0;
          end else if (!win_q) begin
            // Open a window at the first COM after a quiet gap.
            if (!locked_q && !close_q && any_com && (quiet_q > TW'(MAXD))) begin
              win_q      <= 1'b1;
              win_left_q <= TW'(MAXD + 1) - (com0 != '0 ? TW'(2) : TW'(1));
              for (int l = 0; l < LANES; l++) begin
                seen_q[l] <= com0[l] || com1[l];
                // age counts symbols after the COM, up to this cycle's end.
                age_q[l]  <= com0[l] ? DW'(1) : DW'(0);
              end
            end
          end else begin
`ifndef SYNTHESIS
            for (int l = 0; l < LANES; l++)
              if (seen_q[l] && (32'(age_q[l]) + 2 > MAXD + 1))
                $error("rivet_mac_rx_deskew: lane %0d COM age %0d past the window", l, 32'(age_q[l]) + 2);
`endif
            for (int l = 0; l < LANES; l++) begin
              if (seen_q[l])
                age_q[l] <= age_q[l] + DW'(2);
              else if (com0[l] || com1[l]) begin
                seen_q[l] <= 1'b1;
                age_q[l]  <= com0[l] ? DW'(1) : DW'(0);
              end
            end
            if (win_left_q <= TW'(2)) begin
              // Window closes this cycle. The latest COM has the smallest age
              // after this cycle; every other member waits for it (delays set
              // next cycle, from close_age_q).
              for (int l = 0; l < LANES; l++) begin
                if (seen_q[l])                 close_age_q[l] <= age_q[l] + DW'(2);
                else if (com0[l])              close_age_q[l] <= DW'(1);
                else if (com1[l])              close_age_q[l] <= DW'(0);
                else                           close_age_q[l] <= '1;
              end
              close_mem_q <= seen_q | com0 | com1;
              close_q  <= 1'b1;
              win_q    <= 1'b0;
              seen_q   <= '0;
            end else begin
              win_left_q <= win_left_q - TW'(2);
            end
          end
        end
      end

      always_comb begin
        data_o  = data_i;
        datak_o = datak_i;
        valid_o = valid_i;
        os_o    = os_i;
        start_o = start_i;
        if (gen12) begin
          for (int l = 0; l < LANES; l++) begin
            data_o[l*PW +: 16]  = {o1[l].d, o0[l].d};
            datak_o[2*l +: 2]   = {o1[l].k, o0[l].k};
            valid_o[l]          = o0[l].v;
          end
        end
      end
      assign locked_o = locked_q;
    end
  endgenerate

endmodule : rivet_mac_rx_deskew
