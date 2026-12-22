// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Transmit flow-control gate between the TL transmit mux and the DLL. A TLP
// starts only when the link partner's credit limit covers its header and
// data credits for its class (posted, non-posted, completion); otherwise it
// waits at the head of the stream. The gate keeps its own consumed totals,
// so back-to-back TLPs cannot spend the same credits before the DLL's
// counters catch up. Totals restart when flow control is not initialized.

module rivet_tl_fc_gate #(
  parameter int unsigned DATA_W = 64,
  parameter int unsigned KEEP_W = DATA_W / 8
) (
  input  logic                           clk_i,
  input  logic                           rst_ni,

  input  rivet_pkg::rivet_dll_tl_fc_sb_t fc_i,
  input  logic                           link_up_i,  // MAC LinkUp (pclk)

  input  logic [DATA_W-1:0]              s_tdata_i,
  input  logic [KEEP_W-1:0]              s_tkeep_i,
  input  logic                           s_tlast_i,
  input  logic                           s_tvalid_i,
  output logic                           s_tready_o,
  // The class and data credits of the TLP whose first beat is on s_tdata_i,
  // decoded one register stage earlier (rivet_pcie_ctrl, before the slice).
  input  rivet_pkg::rivet_fc_cls_e       s_cls_i,
  input  logic [11:0]                    s_need_i,

  output logic [DATA_W-1:0]              m_tdata_o,
  output logic [KEEP_W-1:0]              m_tkeep_o,
  output logic                           m_tlast_o,
  output logic                           m_tvalid_o,
  input  logic                           m_tready_i
);

  import rivet_pkg::*;

  logic          in_pkt_q;
  rivet_fc_credit_set_t used_q;

  logic [7:0]    hdr0;
  logic [11:0]   need_d;
  rivet_fc_cls_e cls;
  logic          ok;
  logic          pass;
  logic          fire_first;
  logic          was_up_q;
  logic          drop_pkt_q;   // the TLP in progress is being discarded
  logic          drop_now;

  assign hdr0   = s_tdata_i[7:0];
  assign cls    = s_cls_i;
  assign need_d = s_need_i;

`ifndef SYNTHESIS
  // The decode that came with the beat matches its header.
  always @(posedge clk_i)
    if (rst_ni && s_tvalid_i && !in_pkt_q &&
        ((s_cls_i !== rivet_tlp_fc_class(hdr0)) ||
         (s_need_i !== (rivet_tlp_has_data(hdr0) ?
                        rivet_tlp_data_credits(rivet_tlp_len_dw(s_tdata_i[23:16], s_tdata_i[31:24])) :
                        12'd0))))
      $error("rivet_tl_fc_gate: class %0d, %0d credits do not match header %h",
             s_cls_i, s_need_i, s_tdata_i[31:0]);
`endif

  always_comb begin
    unique case (cls)
      RIVET_FC_CLS_P:
        ok = rivet_fc_hdr_ok(fc_i.cl.ph, used_q.ph, fc_i.cl.ph_inf, 8'd1) &&
             rivet_fc_data_ok(fc_i.cl.pd, used_q.pd, fc_i.cl.pd_inf, need_d);
      RIVET_FC_CLS_NP:
        ok = rivet_fc_hdr_ok(fc_i.cl.nph, used_q.nph, fc_i.cl.nph_inf, 8'd1) &&
             rivet_fc_data_ok(fc_i.cl.npd, used_q.npd, fc_i.cl.npd_inf, need_d);
      default:
        ok = rivet_fc_hdr_ok(fc_i.cl.cplh, used_q.cplh, fc_i.cl.cplh_inf, 8'd1) &&
             rivet_fc_data_ok(fc_i.cl.cpld, used_q.cpld, fc_i.cl.cpld_inf, need_d);
    endcase
  end

  // The rest of a started TLP always follows its first beat.
  assign pass       = in_pkt_q || (fc_i.fc_init_done && ok);
  // Once the data link has been up, a TLP that would start while the link is
  // down is discarded (PCIe Base 2.9.1): it was meant for the link that went
  // down. Before the first DL_Up, and from LinkUp until flow control is
  // initialised again, TLPs wait.
  assign drop_now   = in_pkt_q ? drop_pkt_q : (was_up_q && !link_up_i);
  assign m_tdata_o  = s_tdata_i;
  assign m_tkeep_o  = s_tkeep_i;
  assign m_tlast_o  = s_tlast_i;
  assign m_tvalid_o = s_tvalid_i && pass && !drop_now;
  assign s_tready_o = drop_now || (m_tready_i && pass);
  assign fire_first = s_tvalid_i && s_tready_o && !in_pkt_q && !drop_now;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      was_up_q   <= 1'b0;
      drop_pkt_q <= 1'b0;
      in_pkt_q   <= 1'b0;
      used_q   <= '0;
    end else begin
      if (fc_i.dl_up)
        was_up_q <= 1'b1;
      if (s_tvalid_i && s_tready_o) begin
        in_pkt_q   <= !s_tlast_i;
        drop_pkt_q <= drop_now && !s_tlast_i;
      end
      if (!fc_i.fc_init_done) begin
        used_q <= '0;
      end else if (fire_first) begin
        unique case (cls)
          RIVET_FC_CLS_P: begin
            used_q.ph <= used_q.ph + 8'd1;
            used_q.pd <= used_q.pd + need_d;
          end
          RIVET_FC_CLS_NP: begin
            used_q.nph <= used_q.nph + 8'd1;
            used_q.npd <= used_q.npd + need_d;
          end
          default: begin
            used_q.cplh <= used_q.cplh + 8'd1;
            used_q.cpld <= used_q.cpld + need_d;
          end
        endcase
      end
    end
  end

endmodule : rivet_tl_fc_gate
