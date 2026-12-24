// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Link equalization for the test benches (4.2.3, 4.2.6.4.2), written from the
// standard and independent of the RTL: the preset table and coefficient rules
// for a transmitter with FS 40 and LF 12, and a link partner that walks through
// the phases, makes requests, and checks every TS1 of the DUT.

package rivet_eq_model_pkg;

  localparam int EQ_FS = 40;
  localparam int EQ_LF = 12;

  typedef struct packed {
    logic [5:0] post, main, pre;
  } eq_coef_t;

  // Presets P0 to P10 (Table 4-16) in steps of 1/40.
  function automatic eq_coef_t eq_preset(input int p);
    int pre, post;
    case (p)
      0:       begin pre = 0; post = 11; end
      1:       begin pre = 0; post = 8;  end
      2:       begin pre = 0; post = 9;  end
      3:       begin pre = 0; post = 6;  end
      4:       begin pre = 0; post = 0;  end
      5:       begin pre = 4; post = 0;  end
      6:       begin pre = 5; post = 0;  end
      7:       begin pre = 5; post = 8;  end
      8:       begin pre = 5; post = 5;  end
      9:       begin pre = 7; post = 0;  end
      default: begin pre = 0; post = 13; end
    endcase
    return '{post: 6'(post), main: 6'(EQ_FS - pre - post), pre: 6'(pre)};
  endfunction

  function automatic bit eq_legal(input eq_coef_t k);
    return (int'(k.pre) <= EQ_FS / 4) && (int'(k.pre) + int'(k.main) + int'(k.post) == EQ_FS) &&
           (int'(k.main) - int'(k.pre) - int'(k.post) >= EQ_LF);
  endfunction

  // Symbols 6 to 9, Symbol 6 lowest, with even parity in the top bit.
  function automatic logic [31:0] eq_syms(input logic [1:0] ec, input bit use_p, input logic [3:0] p,
                                          input eq_coef_t k, input bit reject = 1'b0);
    logic [31:0] f;
    f     = {1'b0, reject, k.post, 2'b00, k.main, 2'b00, k.pre, use_p, p, 1'b0, ec};
    f[31] = ^f[30:0];
    return f;
  endfunction

  function automatic logic [31:0] eq_syms_ph1(input logic [3:0] p);
    eq_coef_t k;
    k      = eq_preset(int'(p));
    k.pre  = 6'(EQ_FS);
    k.main = 6'(EQ_LF);
    return eq_syms(2'd1, 1'b0, p, k);
  endfunction

  typedef struct packed {
    bit         use_p;
    logic [3:0] p;
    eq_coef_t   k;
  } eq_req_t;

  class rivet_eq_partner;
    int      lanes     = 4;
    bit      upstream  = 1'b0;   // the partner is an Upstream Port, the DUT a Root Port
    int      own_p     = 1;      // preset of the partner's transmitter
    int      dut_p     = 4;      // preset the DUT must start with
    bit      skip23    = 1'b0;   // Downstream only: end after phase 1
    eq_req_t reqs[$];            // requests to the DUT, one after another

    int      ph;                 // EC being sent, 4: equalization is over
    int      errors = 0;
    int      n_ok   = 0;         // requests answered as they should be
    string   msg;
    int      run[4];
    logic [1:0]  last_ec[4];
    logic [31:0] last_f[4];
    bit      seen[4];
    int      same[4];
    int      req_i;
    bit      full;               // phases 2 and 3 were done
    eq_req_t dut_req[4];
    bit      dut_req_v[4];

    function new(); reset(); endfunction

    function void reset();
      ph    = upstream ? 0 : 1;
      req_i = 0;
      full  = 1'b0;
      clear();
    endfunction

    function void clear();
      for (int l = 0; l < 4; l++) begin
        run[l] = 0; same[l] = 0; seen[l] = 1'b0; dut_req_v[l] = 1'b0;
      end
    endfunction

    function void err(string s);
      errors++;
      msg = s;
      $display("EQ PARTNER ERROR %0t: phase %0d: %s", $time, ph, s);
    endfunction

    function bit done(); return ph == 4; endfunction

    function void go(int n); ph = n; clear(); endfunction

    function bit all_run(logic [1:0] ec);
      for (int l = 0; l < lanes; l++) if ((run[l] < 2) || (last_ec[l] != ec)) return 1'b0;
      return 1'b1;
    endfunction

    // The DUT's answer to request r.
    function logic [31:0] answer(logic [1:0] ec, eq_req_t r);
      if (r.use_p) return (r.p <= 10) ? eq_syms(ec, 1'b1, r.p, eq_preset(int'(r.p)))
                                      : eq_syms(ec, 1'b1, r.p, r.k, 1'b1);
      return eq_syms(ec, 1'b0, r.p, r.k, !eq_legal(r.k));
    endfunction

    // One TS1 of the DUT on Lane l.
    function void rx_ts1(int l, logic [31:0] f);
      logic [1:0] ec;
      ec = f[1:0];
      if (^f) err($sformatf("lane %0d parity, symbols 6-9 %h", l, f));
      run[l]     = (seen[l] && (last_ec[l] == ec)) ? run[l] + 1 : 1;
      same[l]    = (seen[l] && (last_f[l] == f)) ? same[l] + 1 : 1;
      seen[l]    = 1'b1;
      last_ec[l] = ec;
      last_f[l]  = f;
      if ((ec == 2'd1) && (f != eq_syms_ph1(4'(dut_p))))
        err($sformatf("lane %0d phase 1 fields %h, expected %h", l, f, eq_syms_ph1(4'(dut_p))));
      if ((ec == 2'd0) && (ph < 2) && !full && (f != eq_syms(2'd0, 1'b0, 4'(dut_p), eq_preset(dut_p))))
        err($sformatf("lane %0d fields before equalization %h", l, f));
      // The DUT asks: only for the preset this side already uses.
      if ((ph == (upstream ? 3 : 2)) && (ec == 2'(ph))) begin
        dut_req[l]   = '{use_p: f[7], p: f[6:3], k: '{post: f[29:24], main: f[21:16], pre: f[13:8]}};
        dut_req_v[l] = same[l] >= 2;
        if (!f[7] || (int'(f[6:3]) != own_p))
          err($sformatf("lane %0d asks for %h, not for the preset in use", l, f));
      end
      step();
    endfunction

    function void step();
      bit ok;
      case (ph)
        0: if (all_run(2'd1)) go(1);
        1: if (all_run(upstream ? 2'd2 : 2'd1)) begin
             if (!upstream && skip23) go(4); else go(2);
           end else if (upstream && all_run(2'd0)) go(4);
        2, 3: begin
          full = 1'b1;
          if ((ph == 2) == upstream) begin
            // This side asks.
            if (req_i < reqs.size()) begin
              ok = 1'b1;
              for (int l = 0; l < lanes; l++)
                if ((same[l] < 2) || (last_f[l] != answer(2'(ph), reqs[req_i]))) ok = 1'b0;
              if (ok) begin n_ok++; req_i++; end
            end
            if (req_i >= reqs.size() && all_run(2'(ph))) go(ph == 2 ? 3 : 4);
          end else if (!upstream && all_run(2'd3)) go(3);
          else if (upstream && all_run(2'd0)) go(4);
        end
        default: ;
      endcase
    endfunction

    // Symbols 6 to 9 to send on Lane l.
    function logic [31:0] tx(int l);
      case (ph)
        1: return eq_syms_ph1(4'(own_p));
        2, 3:
          if ((ph == 2) == upstream) begin
            if (reqs.size() == 0) return eq_syms(2'(ph), 1'b1, 4'(dut_p), '0);
            begin
              eq_req_t r;
              r = reqs[(req_i < reqs.size()) ? req_i : reqs.size() - 1];
              return eq_syms(2'(ph), r.use_p, r.p, r.k);
            end
          end else
            return eq_syms(2'(ph), dut_req_v[l], 4'(own_p), eq_preset(own_p));
        default: return eq_syms(2'd0, 1'b0, 4'(own_p), eq_preset(own_p));
      endcase
    endfunction
  endclass

endpackage : rivet_eq_model_pkg

// The PHY's equalization ports (PG239): done stays high until control returns
// to 0. Coefficients arrive as C-1, C0, C+1 in the first three cycles.
module rivet_phy_eq_model
  import rivet_eq_model_pkg::*;
#(
  parameter int unsigned LANES = 4,
  parameter int unsigned ADAPT = 60
) (
  input  logic                clk,
  input  logic                rst_n,
  input  logic [2*LANES-1:0]  txeq_ctrl,
  input  logic [4*LANES-1:0]  txeq_preset,
  input  logic [6*LANES-1:0]  txeq_coeff,
  output logic [5:0]          txeq_fs,
  output logic [5:0]          txeq_lf,
  output logic [18*LANES-1:0] txeq_new_coeff,
  output logic [LANES-1:0]    txeq_done,
  input  logic [2*LANES-1:0]  rxeq_ctrl,
  output logic [LANES-1:0]    rxeq_done,
  output int                  errors
);
  assign txeq_fs = 6'(EQ_FS);
  assign txeq_lf = 6'(EQ_LF);

  int       tn[LANES], rn[LANES];
  eq_coef_t k[LANES];

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      txeq_done <= '0; rxeq_done <= '0; txeq_new_coeff <= '0; errors <= 0;
      for (int l = 0; l < LANES; l++) begin tn[l] = 0; rn[l] = 0; k[l] = eq_preset(4); end
    end else begin
      for (int l = 0; l < LANES; l++) begin
        automatic logic [1:0] c;
        c = txeq_ctrl[2*l +: 2];
        if (c == 2'b00) begin
          if ((tn[l] != 0) && !txeq_done[l]) errors <= errors + 1;  // given up too early
          tn[l] = 0;
          txeq_done[l] <= 1'b0;
        end else begin
          if (c == 2'b10)
            case (tn[l])
              0:       k[l].pre  = txeq_coeff[6*l +: 6];
              1:       k[l].main = txeq_coeff[6*l +: 6];
              2:       k[l].post = txeq_coeff[6*l +: 6];
              default: ;
            endcase
          else if (c == 2'b01) k[l] = eq_preset(int'(txeq_preset[4*l +: 4]));
          if (tn[l] < 100) tn[l]++;
          if (tn[l] == 8) begin
            if (!eq_legal(k[l])) errors <= errors + 1;
            txeq_new_coeff[18*l +: 18] <= k[l];
          end
          if (tn[l] == 9) txeq_done[l] <= 1'b1;
        end
        if (rxeq_ctrl[2*l +: 2] == 2'b00) begin
          rn[l] = 0;
          rxeq_done[l] <= 1'b0;
        end else begin
          if (rn[l] < ADAPT) rn[l]++;
          else rxeq_done[l] <= 1'b1;
        end
      end
    end
  end
endmodule : rivet_phy_eq_model
