// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// 128b/130b packet receiver: a random data stream of TLPs, DLLPs, Logical Idle,
// nullified TLPs, and ordered sets, packed DW to DW with no gaps, then the
// framing errors of Base 4.0, 4.2.2.3.4. The token encoder here is separate
// from the one in rivet_pkg: it divides by x^4 + x + 1 bit by bit.

module rivet_mac_rx_blk_tb;
  import rivet_pkg::*;

  logic clk = 0, rst_n = 0;
  always #2 clk = ~clk;
  int errs = 0;

  function automatic logic [31:0] tok_stp(input int len, input logic [11:0] seq);
    logic [14:0] r;
    logic [3:0]  c;
    logic        p;
    // Message polynomial: L[0] is the highest power, then four zero bits.
    for (int i = 0; i < 11; i++) r[14 - i] = len[i];
    r[3:0] = 4'h0;
    for (int i = 14; i >= 4; i--) if (r[i]) r = r ^ (15'h13 << (i - 4));
    c = r[3:0];
    p = 1'b0;
    for (int i = 0; i < 11; i++) p ^= len[i];
    for (int i = 0; i < 4; i++) p ^= c[i];
    return {seq[7:0], c, seq[11:8], p, len[10:4], len[3:0], 4'hF};
  endfunction

  typedef logic [7:0] bytes_t [$];
  typedef struct { bytes_t b; bit bad; bit nul; } tlp_t;

  // One harness per beat width.
  for (genvar g = 0; g < 2; g++) begin : g_w
    localparam int NDW = g ? 8 : 4;
    logic en = 1, v = 0, os = 0, ferr, bv, br = 1;
    logic [3:0] n = 4'(NDW);
    logic [32*NDW-1:0] d = '0;
    rivet_dll_mac_rx_beat_t b;
    rivet_mac_rx_blk #(.NDW(NDW)) dut (
      .clk_i(clk), .rst_ni(rst_n), .en_i(en), .valid_i(v), .os_i(os), .ndw_i(n),
      .data_i(d), .frame_err_o(ferr), .beat_o(b), .beat_valid_o(bv), .beat_ready_i(br));

    logic [31:0] st [$];         // DWs waiting to go out
    tlp_t        exp_t [$];
    logic [47:0] exp_d [$];
    bytes_t      cur;
    int nf = 0, nt = 0, nd = 0, nn = 0, stall = 0, blk = 0, cap = 0;
    logic [11:0] seq = 0;

    always @(posedge clk) if (rst_n) begin
      if (ferr) nf++;
      br <= ($urandom_range(99) >= stall);
      if (bv && br) begin
        if (b.pkt_type == RIVET_MAC_PKT_DLLP) begin
          nd++;
          if (exp_d.size() == 0) begin errs++; $display("FAIL NDW%0d: DLLP not sent", NDW); end
          else begin
            automatic logic [47:0] e = exp_d.pop_front();
            if (b.data[47:0] !== e || !b.sop || !b.eop || b.err || b.keep !== 32'hFF) begin
              errs++; $display("FAIL NDW%0d: DLLP %h expected %h", NDW, b.data[47:0], e); end
          end
        end else begin
          if (b.sop) cur.delete();
          if (!b.err) for (int i = 0; i < 32; i++) if (b.keep[i]) cur.push_back(b.data[8*i +: 8]);
          if (b.eop) begin
            nt++;
            if (exp_t.size() == 0) begin errs++; $display("FAIL NDW%0d: TLP not sent, %0d bytes", NDW, cur.size()); end
            else begin
              automatic tlp_t e = exp_t.pop_front();
              if ((b.err !== e.bad) || (b.err && (b.nullified !== e.nul)) || (!b.err && (cur != e.b))) begin
                errs++;
                if (errs < 20) $display("FAIL NDW%0d: TLP %0d err %b null %b %0d bytes, expected %b %b %0d",
                                        NDW, nt, b.err, b.nullified, cur.size(), e.bad, e.nul, e.b.size());
              end
              if (e.nul) nn++;
            end
          end
        end
      end
    end

    task automatic put_tlp(input int dws, input bit nul);  // header + payload DWs
      tlp_t t;
      logic [31:0] w;
      st.push_back(tok_stp(dws + 2, seq));
      t.b.push_back({4'h0, seq[11:8]});
      t.b.push_back(seq[7:0]);
      for (int i = 0; i < dws + 1; i++) begin
        // Payload that looks like a token is still payload.
        case ($urandom_range(7))
          0: w = 32'hC0C0C0C0;
          1: w = 32'h0090801F;
          2: w = {16'($urandom), 16'hACF0};
          3: w = tok_stp(5, 12'($urandom));
          4: w = 32'h0;
          default: w = $urandom;
        endcase
        st.push_back(w);
        for (int k = 0; k < 4; k++) t.b.push_back(w[8*k +: 8]);
      end
      if (nul) st.push_back(32'hC0C0C0C0);
      t.bad = nul; t.nul = nul;
      exp_t.push_back(t);
      seq++;
    endtask

    task automatic put_dllp;
      logic [47:0] w = {16'($urandom), $urandom};
      st.push_back({w[15:0], 16'hACF0});
      st.push_back(w[47:16]);
      exp_d.push_back(w);
    endtask

    // One beat out. Blocks are 4 symbols/beat (NDW 4) or 8 (NDW 8) long times
    // the lanes, so a block is always 16/SYMS beats.
    task automatic beat(input logic [32*NDW-1:0] x, input bit is_os);
      d = x; os = is_os; v = 1;
      @(posedge clk); #1;
      v = 0;
      if (cap != 0) while ($urandom_range(99) < cap) begin @(posedge clk); #1; end
    endtask

    task automatic send_os;
      for (int w = 0; w < 16 / NDW; w++) beat({NDW{32'hAAAAAAAA}}, 1);
      blk = 0;
    endtask

    // Send everything queued. With eds the stream ends in an ordered set.
    task automatic flush(input bit eds);
      logic [32*NDW-1:0] x;
      int bpb = 16 / NDW;
      bit done = 0;
      while (!done) begin
        x = '0;
        for (int i = 0; i < n; i++) begin
          if (st.size() != 0) x[32*i +: 32] = st.pop_front();
          else if (eds && (i == n - 1) && (blk == bpb - 1)) begin x[32*i +: 32] = 32'h0090801F; done = 1; end
          else if (!eds) done = 1;
        end
        blk = (blk + 1) % bpb;
        beat(x, 0);
      end
      if (eds) send_os();
    endtask

    task automatic drain;
      stall = 0;
      cap = 0;
      for (int i = 0; i < 6; i++) beat('0, 0);
      blk = (blk + 6) % (16 / NDW);
      repeat (4000) @(posedge clk);
      #1;
      if (exp_t.size() || exp_d.size()) begin
        errs++; $display("FAIL NDW%0d x%0d: %0d TLPs and %0d DLLPs missing", NDW, n, exp_t.size(), exp_d.size());
        exp_t.delete(); exp_d.delete();
      end
    endtask

    // A stream error: ferr once, then nothing until an ordered set.
    task automatic expect_ferr(input string what, input int f_was);
      repeat (20) @(posedge clk);
      #1;
      if (nf - f_was != 1) begin errs++; $display("FAIL NDW%0d x%0d: %s: %0d framing errors, expected 1", NDW, n, what, nf - f_was); end
    endtask

    // Good packets where the receiver must take none: after an error.
    task automatic put_ignored;
      repeat (2 * NDW) st.push_back(32'h0);
      st.push_back(32'h5A5AACF0); st.push_back(32'h5A5A5A5A);
      st.push_back(tok_stp(6, seq)); repeat (5) st.push_back(32'h22222222);
    endtask

    task automatic run_all;
      int f0;
      for (int w = 1; w <= NDW; w = w * 2) begin
        n = 4'(w);
        if (w == 1) send_os();
        // Random mix, back to back, with pauses on the link and the DLL side.
        for (int r = 0; r < 400; r++) begin
          stall = (r % 3 == 2) ? 30 : 0;
          cap   = (r % 4 == 3) ? 30 : 0;
          for (int k = $urandom_range(12, 1); k > 0; k--)
            case ($urandom_range(9))
              0, 1, 2: put_dllp();
              3:       repeat ($urandom_range(5, 1)) st.push_back(32'h0);
              4:       put_tlp($urandom_range(6, 3), 1);
              5:       put_tlp($urandom_range(70, 3), 0);
              default: put_tlp($urandom_range(8, 3), 0);
            endcase
          flush($urandom_range(1));
          // The DLL bounds what is in flight with credits; so does this.
          while (exp_t.size() > 200 || exp_d.size() > 16) begin beat('0, 0); blk = (blk + 1) % (16 / NDW); end
        end
        put_tlp(4 + 1024, 0);     // the longest TLP
        flush(1);
        drain();
        if (nf != 0) begin errs++; $display("FAIL NDW%0d x%0d: %0d framing errors in a good stream", NDW, w, nf); nf = 0; end

        // Line rate: full-size TLPs with one DW between tokens must not fall behind.
        for (int k = 0; k < 40; k++) put_tlp(3 + 64, 0);
        flush(0);
        drain();

        // Every single-bit error in the checked part of an STP token.
        for (int bitn = 0; bitn < 24; bitn++) begin
          if (bitn >= 16 && bitn < 20) continue;     // sequence number: LCRC covers it
          flush(1);
          f0 = nf;
          st.push_back(tok_stp(8, seq) ^ (32'h1 << bitn));
          repeat (7) st.push_back(32'h11111111);
          flush(1);
          expect_ferr($sformatf("STP bit %0d", bitn), f0);
        end
        f0 = nf; st.push_back(tok_stp(4, seq)); flush(1); expect_ferr("STP length 4", f0);
        f0 = nf; st.push_back(tok_stp(1032, seq)); flush(1); expect_ferr("STP length 1032", f0);
        f0 = nf; st.push_back(32'hC0C0C0C0); flush(1); expect_ferr("EDB with no TLP", f0);
        f0 = nf; st.push_back(32'h12345678); put_ignored(); flush(1); expect_ferr("no token", f0);
        flush(1); f0 = nf; for (int i = 0; i < 16 / NDW; i++) beat('0, 0); send_os(); expect_ferr("no EDS", f0);
        flush(1);
        // EDS and then more data.
        f0 = nf;
        for (int i = 0; i < 16 / NDW; i++) beat((i == 16 / NDW - 1) ? ((32*NDW)'(32'h0090801F) << (32*(w - 1))) : '0, 0);
        blk = 0; put_ignored(); flush(1); expect_ferr("data after EDS", f0);
        // An ordered set inside a TLP: the TLP ends bad.
        f0 = nf;
        flush(1);
        put_tlp(40, 0);
        exp_t[$].bad = 1;
        while (st.size() > 41 - NDW) void'(st.pop_back());
        while (st.size() % NDW) void'(st.pop_back());
        for (int i = 0; st.size() != 0; i++) begin
          automatic logic [32*NDW-1:0] x = '0;
          for (int j = 0; j < w; j++) x[32*j +: 32] = st.pop_front();
          beat(x, 0);
        end
        send_os();
        expect_ferr("ordered set in a TLP", f0);
        // Good again after the ordered set.
        put_tlp(5, 0); put_dllp(); put_tlp(3, 1); put_tlp(3, 0);
        flush(1);
        drain();
        nf = 0;

        // DLL stopped for a long time: TLPs end bad, none is wrong or mixed.
        flush(1);
        stall = 100;
        repeat (3) @(posedge clk);
        #1;
        for (int k = 0; k < 12; k++) begin put_tlp(3 + 1024, 0); exp_t[$].bad = 1'b0; end
        flush(0);
        begin
          int kept = 0;
          for (int k = 0; k < 12; k++) begin
            if (k >= 7) exp_t[k].bad = 1'b1;
            else kept++;
          end
        end
        repeat (10) @(posedge clk);
        #1;
        drain();
        flush(1);          // the next width starts after an ordered set
      end
      $display("NDW %0d: %0d TLPs (%0d nullified), %0d DLLPs", NDW, nt, nn, nd);
    endtask
  end

  initial begin
    if (tok_stp(1, 0) !== 32'h0090801F) begin errs++; $display("FAIL: EDS is not an STP of length 1"); end
    for (int l = 0; l < 2048; l++)
      if (rivet_stp_token(11'(l), 12'hA5C) !== tok_stp(l, 12'hA5C)) begin
        errs++;
        if (errs < 5) $display("FAIL: STP token for length %0d: %h, expected %h", l, rivet_stp_token(11'(l), 12'hA5C), tok_stp(l, 12'hA5C));
      end
    repeat (5) @(posedge clk);
    rst_n = 1;
    repeat (5) @(posedge clk);
    #1;
    g_w[0].run_all();
    g_w[1].run_all();
    if (errs == 0) $display("PASS: rivet_mac_rx_blk_tb");
    else           $display("FAIL: rivet_mac_rx_blk_tb, %0d errors", errs);
    $finish;
  end
  initial begin #40ms; $display("FAIL: timeout"); $finish; end
endmodule
