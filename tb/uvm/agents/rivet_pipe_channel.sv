// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Physical channel between the UVM link partner and the DUT's PIPE receive
// pins, Gen1/Gen2 (8b/10b symbols, two per lane per pclk). It applies what a
// real board and PHY do to the received lanes:
//
//   peer_skew_l0..l3  int unsigned 0-4  delay that lane by this many symbols
//   peer_invert_mask  bit [3:0]         lanes wired with inverted polarity:
//                                       TS1/TS2 identifiers arrive as 8'hB5 /
//                                       8'hBA until the DUT sets rxpolarity
//   peer_eb_mode      bit               PHY elastic buffer: on each lane,
//                                       alternately remove and add one SKP
//                                       symbol per SKP ordered set, with
//                                       RxStatus 3'b010 / 3'b001 on its COM
//
// Knobs are read from uvm_config_db when PERST# deasserts. With all of them
// off, or at Gen3 and above, the channel is a wire. Counters are published as
// chan_inv_syms, chan_eb_added, chan_eb_removed and chan_skew_lanes.

module rivet_pipe_channel #(
  parameter int unsigned LANES = 4,
  parameter int unsigned PW    = 16
) (
  input  logic                 pclk,
  input  logic                 preset_n,
  input  logic [2:0]           rate,
  input  logic [LANES-1:0]     rxpolarity,
  input  logic [PW*LANES-1:0]  in_rxdata,
  input  logic [2*LANES-1:0]   in_rxdatak,
  input  logic [3*LANES-1:0]   in_rxstatus,
  output logic [PW*LANES-1:0]  out_rxdata,
  output logic [2*LANES-1:0]   out_rxdatak,
  output logic [3*LANES-1:0]   out_rxstatus
);
  import uvm_pkg::*;
  `include "uvm_macros.svh"

  localparam logic [7:0] COM = 8'hBC;
  localparam logic [7:0] SKP = 8'h1C;
  localparam logic [7:0] TS1_ID = 8'h4A, TS1_INV = 8'hB5;
  localparam logic [7:0] TS2_ID = 8'h45, TS2_INV = 8'hBA;
  localparam int unsigned BASE = 2;   // queue depth that keeps one SKP of slack

  typedef struct packed {
    logic       k;
    logic [7:0] d;
    logic [2:0] st;    // elastic-buffer RxStatus carried with a COM
  } sym_t;

  int unsigned skew [LANES];
  bit [3:0]    invert_mask;
  bit          eb_mode;
  bit          active;

  sym_t        q [LANES][$];
  int unsigned os_idx [LANES];
  bit          in_ts [LANES];
  bit          eb_remove_next [LANES];
  int          com_pos [LANES];   // queue index of the last COM, -1 if none
  bit          skp_done [LANES];  // this SKP set already adjusted

  int unsigned n_inv, n_add, n_rem;
  bit          dirty;

  logic [PW*LANES-1:0] q_rxdata;
  logic [2*LANES-1:0]  q_rxdatak;
  logic [3*LANES-1:0]  q_rxstatus;

  function automatic void read_knobs();
    int unsigned lanes_skewed;
    string       name;
    invert_mask = '0;
    eb_mode     = 1'b0;
    lanes_skewed = 0;
    for (int l = 0; l < LANES; l++) begin
      skew[l] = 0;
      name = $sformatf("peer_skew_l%0d", l);
      void'(uvm_config_db#(int unsigned)::get(null, "*", name, skew[l]));
      if (skew[l] > 4) skew[l] = 4;
      if (skew[l] != 0) lanes_skewed++;
    end
    void'(uvm_config_db#(bit [3:0])::get(null, "*", "peer_invert_mask", invert_mask));
    void'(uvm_config_db#(bit)::get(null, "*", "peer_eb_mode", eb_mode));
    active = (lanes_skewed != 0) || (invert_mask != '0) || eb_mode;
    uvm_config_db#(int unsigned)::set(null, "*", "chan_skew_lanes", lanes_skewed);
    if (active)
      `uvm_info("CHANNEL", $sformatf("skew=%p invert=%04b eb=%0b", skew, invert_mask,
                eb_mode), UVM_LOW)
  endfunction

  function automatic void reset_lanes();
    sym_t idle;
    idle = '0;
    for (int l = 0; l < LANES; l++) begin
      q[l].delete();
      for (int i = 0; i < int'(BASE + skew[l]); i++) q[l].push_back(idle);
      os_idx[l] = 99;
      in_ts[l]  = 1'b0;
      eb_remove_next[l] = 1'b1;
      com_pos[l]  = -1;
      skp_done[l] = 1'b0;
    end
  endfunction

  // One received symbol on lane l, in wire order.
  function automatic void take(int l, logic k, logic [7:0] d);
    sym_t s;
    s.k = k; s.d = d; s.st = 3'b000;
    if (k && (d == COM)) begin
      os_idx[l] = 0;
      in_ts[l]  = 1'b0;
    end else if (os_idx[l] < 99) begin
      os_idx[l]++;
      if (os_idx[l] == 1) in_ts[l] = !(k && (d == SKP));
    end
    // Inverted lane: only the TS identifiers are modelled.
    if (invert_mask[l] && !rxpolarity[l] && in_ts[l] && !k &&
        (os_idx[l] >= 6) && (os_idx[l] <= 15)) begin
      if (d == TS1_ID) begin s.d = TS1_INV; n_inv++; dirty = 1'b1; end
      else if (d == TS2_ID) begin s.d = TS2_INV; n_inv++; dirty = 1'b1; end
    end
    if (k && (d == COM)) begin
      q[l].push_back(s);
      com_pos[l]  = q[l].size() - 1;
      skp_done[l] = 1'b0;
      return;
    end
    if (eb_mode && k && (d == SKP) && (os_idx[l] == 1) && !skp_done[l] &&
        (com_pos[l] >= 0)) begin
      skp_done[l] = 1'b1;
      if (eb_remove_next[l]) begin
        q[l][com_pos[l]].st = 3'b010;   // one SKP removed
        n_rem++;
        eb_remove_next[l] = 1'b0;
        dirty = 1'b1;
        return;                         // drop this SKP
      end else begin
        q[l][com_pos[l]].st = 3'b001;   // one SKP added
        n_add++;
        eb_remove_next[l] = 1'b1;
        dirty = 1'b1;
        q[l].push_back(s);              // and the copy below
      end
    end
    q[l].push_back(s);
  endfunction

  initial begin
    active = 1'b0;
    n_inv = 0; n_add = 0; n_rem = 0;
    forever begin
      @(posedge preset_n);
      read_knobs();
      reset_lanes();
    end
  end

  always @(posedge pclk) begin
    if (active && (rate < 3'd2)) begin
      for (int l = 0; l < LANES; l++) begin
        sym_t a, b;
        take(l, in_rxdatak[2*l],     in_rxdata[l*PW +: 8]);
        take(l, in_rxdatak[2*l + 1], in_rxdata[l*PW + 8 +: 8]);
        a = q[l].pop_front();
        b = q[l].pop_front();
        if (com_pos[l] >= 0) com_pos[l] -= 2;
        q_rxdata[l*PW +: PW]  <= {{(PW-16){1'b0}}, b.d, a.d};
        q_rxdatak[2*l +: 2]   <= {b.k, a.k};
        q_rxstatus[3*l +: 3]  <= (a.st != 3'b000) ? a.st : b.st;
      end
      if (dirty) begin
        uvm_config_db#(int unsigned)::set(null, "*", "chan_inv_syms", n_inv);
        uvm_config_db#(int unsigned)::set(null, "*", "chan_eb_added", n_add);
        uvm_config_db#(int unsigned)::set(null, "*", "chan_eb_removed", n_rem);
        dirty = 1'b0;
      end
    end
  end

  // An elastic-buffer status replaces the partner's RxStatus for that cycle.
  // Every other status (receiver detect, errors) passes straight through.
  always_comb begin
    if (active && (rate < 3'd2)) begin
      out_rxdata  = q_rxdata;
      out_rxdatak = q_rxdatak;
      for (int l = 0; l < LANES; l++)
        out_rxstatus[3*l +: 3] = (q_rxstatus[3*l +: 3] != 3'b000)
                               ? q_rxstatus[3*l +: 3] : in_rxstatus[3*l +: 3];
    end else begin
      out_rxdata   = in_rxdata;
      out_rxdatak  = in_rxdatak;
      out_rxstatus = in_rxstatus;
    end
  end

endmodule : rivet_pipe_channel
