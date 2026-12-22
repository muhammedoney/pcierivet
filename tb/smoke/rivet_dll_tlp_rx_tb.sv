// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Random Verilator TB for rivet_dll_tlp_rx: requests and completions of random
// length, with bad LCRC, duplicate and skipped sequence numbers, framing
// errors, nullified, oversize and unfinished frames (the MAC drops a frame
// with no end when the link goes down), against random TL backpressure.
//
// Check: the TL receives exactly the good TLPs, in order and byte for byte.
// A TLP that tl_abort_o withdraws must not disturb the ones around it.
// Naks: one for the first bad TLP, then none until the expected one arrives.

`timescale 1ns/1ps

module rivet_dll_tlp_rx_tb;
  import rivet_pkg::*;

  localparam int FRAMES = 12000;

  typedef byte unsigned bytes_t [$];
  typedef enum int {F_GOOD, F_LCRC, F_DUP, F_SKIP, F_PHYERR, F_EDB, F_NOEND} kind_e;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #2 clk = ~clk;

  rivet_dll_mac_rx_beat_t beat;
  logic            beat_v, beat_r;
  logic            tl_v, tl_r, tl_last, tl_malf, tl_abort;
  logic [63:0]     tl_data;
  logic [7:0]      tl_keep;
  logic [11:0]     tl_seq, last_good;
  rivet_dllp_req_t ack_req;
  logic            ack_v, ack_r, lcrc_err;

  rivet_dll_tlp_rx u_dut (
    .clk_i (clk), .rst_ni (rst_n), .clear_i (1'b0), .enable_i (1'b1),
    .beat_i (beat), .beat_valid_i (beat_v), .beat_ready_o (beat_r),
    .tl_valid_o (tl_v), .tl_ready_i (tl_r), .tl_data_o (tl_data), .tl_keep_o (tl_keep),
    .tl_last_o (tl_last), .tl_seq_o (tl_seq),
    .ack_req_o (ack_req), .ack_valid_o (ack_v), .ack_ready_i (ack_r),
    .last_good_seq_o (last_good), .lcrc_err_o (lcrc_err),
    .tl_malf_o (tl_malf), .tl_abort_o (tl_abort)
  );

  int     errors = 0;
  int     n_got = 0;
  int     n_abort = 0;
  int     n_nak = 0;
  int     exp_nak = 0;      // Naks the model expects
  bit     nak_sched = 1'b0; // model of NAK_SCHEDULED (3.5.3.1)
  int     tl_pct = 100;     // chance of tl_ready_i per cycle
  int     gap_pct = 0;      // chance of an idle cycle between beats
  int     next_seq = 0;
  bytes_t cur;
  bytes_t expect_q [$];

  always @(negedge clk) begin
    tl_r  <= $urandom_range(99) < tl_pct;
    ack_r <= $urandom_range(99) < 60;
  end

  always @(posedge clk) if (rst_n) begin
    if (ack_v && ack_r && (ack_req.kind == RIVET_DLLP_KIND_NAK)) n_nak++;
    if (tl_v && tl_r) begin
      for (int i = 0; i < 8; i++)
        if (tl_keep[i]) cur.push_back(tl_data[8*i +: 8]);
      if (tl_last) begin
        n_got++;
        if (expect_q.size() == 0) begin
          errors++;
          if (errors <= 5) $display("FAIL: unexpected TLP of %0d bytes at %0t", cur.size(), $time);
        end else begin
          if (cur != expect_q[0]) begin
            errors++;
            if (errors <= 5)
              $display("FAIL: TLP %0d: %0d bytes, expected %0d, or wrong data, at %0t",
                       n_got, cur.size(), expect_q[0].size(), $time);
          end
          void'(expect_q.pop_front());
        end
        cur.delete();
      end
    end
    if (tl_abort) begin
      n_abort++;
      cur.delete();
    end
  end

  task automatic send_beat(input rivet_dll_mac_rx_beat_t b);
    int waited = 0;
    @(negedge clk);
    while ($urandom_range(99) < gap_pct) @(negedge clk);
    beat   = b;
    beat_v = 1'b1;
    #1;
    while (!beat_r) begin
      @(negedge clk);
      #1;
      waited++;
      if (waited > 20000) begin
        $display("FAIL: beat_ready_o stuck low");
        $fatal(1);
      end
    end
    @(posedge clk);
    #1 beat_v = 1'b0;
  endtask

  task automatic send_frame();
    bytes_t                 fr, pld;
    rivet_dll_mac_rx_beat_t b;
    kind_e                  kind;
    logic [11:0]            seq;
    logic [31:0]            crc;
    int                     n, stop_at;

    case ($urandom_range(9))
      0:       n = $urandom_range(16);
      1:       n = 12 + $urandom_range(300);
      2:       n = ($urandom_range(3) == 0) ? 4108 : 64;
      3, 4:    n = $urandom_range(40);
      default: n = 12 + 4 * $urandom_range(20);
    endcase
    if ($urandom_range(199) == 0) n = 4130 + $urandom_range(4900);   // too long
    case ($urandom_range(19))
      0:       kind = F_LCRC;
      1:       kind = F_DUP;
      2:       kind = F_SKIP;
      3:       kind = F_PHYERR;
      4:       kind = F_EDB;
      5:       kind = F_NOEND;
      default: kind = F_GOOD;
    endcase
    seq = 12'(next_seq);
    if (kind == F_DUP)  seq = 12'(next_seq - 1 - $urandom_range(3));
    if (kind == F_SKIP) seq = 12'(next_seq + 5);

    fr.push_back({4'd0, seq[11:8]});
    fr.push_back(seq[7:0]);
    for (int i = 0; i < n; i++) begin
      byte unsigned v;
      v = 8'($urandom);
      if (i == 0) v = ($urandom_range(3) != 0) ? RIVET_TLP_B0_CPLD : 8'h40;
      fr.push_back(v);
      pld.push_back(v);
    end
    crc = 32'hFFFF_FFFF;
    foreach (fr[i]) crc = rivet_crc32_fold(crc, 64'(fr[i]), 4'd1);
    crc = ~crc;
    for (int i = 0; i < 4; i++) fr.push_back(crc[8*i +: 8]);
    if (kind == F_LCRC) begin
      n = $urandom_range(fr.size() - 1);
      fr[n] = fr[n] ^ 8'h10;
    end
    stop_at = (kind inside {F_PHYERR, F_EDB, F_NOEND}) ? $urandom_range((fr.size() - 1) / 8) : -1;

    // The first bad or out-of-sequence TLP is Naked. No other Nak follows until
    // the expected TLP arrives.
    if (kind == F_GOOD && fr.size() <= 4128) nak_sched = 1'b0;
    else if ((kind inside {F_LCRC, F_SKIP, F_PHYERR, F_GOOD}) ||
             (kind == F_DUP && fr.size() > 4128)) begin
      if (!nak_sched) exp_nak++;
      nak_sched = 1'b1;
    end

    if (kind == F_GOOD && fr.size() <= 4128) begin
      next_seq++;
      if (pld.size() != 0) expect_q.push_back(pld);
    end

    for (int o = 0; o < fr.size(); o += 8) begin
      b          = '0;
      b.pkt_type = RIVET_MAC_PKT_TLP;
      if (o / 8 == stop_at) begin
        // The MAC reports a dropped frame as one err beat, or not at all.
        b.sop = 1'b1; b.eop = 1'b1; b.err = 1'b1; b.keep = 32'hFF;
        b.nullified = (kind == F_EDB);
        if (kind != F_NOEND) send_beat(b);
        return;
      end
      b.sop = (o == 0);
      b.eop = (o + 8 >= fr.size());
      for (int i = 0; i < 8 && o + i < fr.size(); i++) begin
        b.data[8*i +: 8] = fr[o + i];
        b.keep[i]        = 1'b1;
      end
      send_beat(b);
    end
  endtask

  initial begin
    beat   = '0;
    beat_v = 1'b0;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    for (int f = 0; f < FRAMES; f++) begin
      if (f % 50 == 0) begin
        case ($urandom_range(3))
          0: tl_pct = 100;  1: tl_pct = 80;  2: tl_pct = 50;  default: tl_pct = 15;
        endcase
        case ($urandom_range(3))
          0, 1: gap_pct = 0;  2: gap_pct = 20;  default: gap_pct = 70;
        endcase
      end
      send_frame();
    end
    tl_pct = 100;
    repeat (3000) @(posedge clk);
    if (expect_q.size() != 0) begin
      errors++;
      $display("FAIL: %0d good TLPs never delivered", expect_q.size());
    end
    if (n_nak != exp_nak) begin
      errors++;
      $display("FAIL: %0d Naks, expected %0d", n_nak, exp_nak);
    end
    $display("%0d TLPs delivered, %0d withdrawn, %0d errors", n_got, n_abort, errors);
    if (errors != 0 || n_abort == 0) $fatal(1, "FAIL: rivet_dll_tlp_rx_tb");
    $display("PASS: rivet_dll_tlp_rx_tb");
    $finish;
  end
endmodule
