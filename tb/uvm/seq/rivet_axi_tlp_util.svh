// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// AXI-ST TLP beat helpers (64-bit dword-aligned, PG213-style).

class rivet_axi_tlp_util;
  static function logic [87:0] cq_tuser(bit [3:0] first_be, bit [3:0] last_be,
                                        bit sop = 1'b1);
    return rivet_pkg::rivet_cq_tuser_pack(first_be, last_be, 32'h0, sop, 1'b0);
  endfunction

  static function logic [32:0] cc_tuser();
    return rivet_pkg::rivet_cc_tuser_pack(1'b0);
  endfunction

  // RQ tuser LSBs: [3:0] first_be, [7:4] last_be.
  static function logic [87:0] rq_tuser(bit [3:0] first_be, bit [3:0] last_be);
    return {80'h0, last_be, first_be};
  endfunction

  // CQ/RQ Mem descriptor beats: beat0={DW1,DW0}, beat1={DW3,DW2}.
  static function void pack_mem_desc_2beat(
      input  logic [31:0] addr,
      input  logic [10:0] dword_count,
      input  logic [3:0]  req_type,
      input  logic [7:0]  tag,
      input  logic [15:0] requester_id,
      output logic [63:0] beat0,
      output logic [63:0] beat1,
      input  logic [31:0] addr_hi = 32'h0);
    logic [31:0] dw0, dw1, dw2, dw3;
    dw0 = {addr[31:2], 2'b00};
    dw1 = addr_hi;
    // DW2[10:0]=length, [14:11]=req_type; upper bits 0 for Phase-1 helpers.
    dw2 = {17'h0, req_type, dword_count};
    // DW3[7:0]=tag, [23:8]=requester_id; BAR/fn 0.
    dw3 = {8'h0, requester_id, tag};
    beat0 = {dw1, dw0};
    beat1 = {dw3, dw2};
  endfunction

  static function void unpack_mem_desc_2beat(
      input  logic [63:0] beat0,
      input  logic [63:0] beat1,
      output logic [31:0] addr,
      output logic [10:0] dword_count,
      output logic [3:0]  req_type,
      output logic [7:0]  tag,
      output logic [15:0] requester_id);
    logic [31:0] dw0, dw1, dw2, dw3;
    dw0 = beat0[31:0];
    dw1 = beat0[63:32];
    dw2 = beat1[31:0];
    dw3 = beat1[63:32];
    addr          = {dw0[31:2], 2'b00};
    dword_count   = dw2[10:0];
    req_type      = dw2[14:11];
    tag           = dw3[7:0];
    requester_id  = dw3[23:8];
  endfunction

  // CC CplD 1DW: beat0={DW1,DW0}, beat1={data,DW2}, tlast on beat1.
  static function void pack_cc_cpld_1dw(
      input  logic [6:0]  lower_addr,
      input  logic [12:0] byte_count,
      input  logic [2:0]  cpl_status,
      input  logic [15:0] requester_id,
      input  logic [7:0]  tag,
      input  logic [15:0] completer_id,
      input  logic [31:0] data,
      output logic [63:0] beat0,
      output logic [63:0] beat1);
    logic [31:0] dw0, dw1, dw2;
    // DW0: lower_addr [6:0], AT [9:8], byte_count [28:16] (PG213).
    dw0 = {3'b000, byte_count, 6'b0, 2'b00, 1'b0, lower_addr};
    // DW1: dword_count, cpl_status, poisoned, rsvd, requester_id.
    dw1 = {requester_id, 1'b0, 1'b0, cpl_status, 11'd1};
    // DW2: tag, completer_id, completer_id_en, tc, attr, force_ecrc.
    dw2 = {1'b0, 3'b000, 3'b000, 1'b0, completer_id, tag};
    beat0 = {dw1, dw0};
    beat1 = {data, dw2};
  endfunction

  // Wire MemRd32 as two TL beats (exact layout from rivet_tl_cq_cc_tb).
  static function void pack_memrd32_tl_beats(
      input  logic [31:0] addr,
      input  logic [7:0]  tag,
      input  logic [15:0] requester_id,
      input  logic [3:0]  first_be,
      output logic [63:0] beat0,
      output logic [63:0] beat1);
    beat0 = {4'h0, first_be, tag, requester_id[15:8], requester_id[7:0],
             8'h01, 8'h00, 8'h00, rivet_pkg::RIVET_TLP_B0_MEMRD32};
    beat1 = {32'h0, addr[7:0], addr[15:8], addr[23:16], addr[31:24]};
  endfunction

  // Wire CfgWr0 with one data DW, as two 64-bit beats (16 bytes). bdf is the
  // target {bus, device, function} and requester_id the sender's, both in
  // wire byte order (byte 4/8 = bus). reg_dw is the register DW number.
  static function void pack_cfgwr0_tl_beats(
      input  logic [15:0] bdf,
      input  logic [9:0]  reg_dw,
      input  logic [3:0]  first_be,
      input  logic [31:0] data,
      input  logic [15:0] requester_id,
      input  logic [7:0]  tag,
      output logic [63:0] beat0,
      output logic [63:0] beat1);
    beat0 = {4'h0, first_be, tag, requester_id[7:0], requester_id[15:8],
             8'h01, 8'h00, 8'h00, rivet_pkg::RIVET_TLP_B0_CFGWR0};
    beat1 = {data, reg_dw[5:0], 2'b00, 4'h0, reg_dw[9:6], bdf[7:0], bdf[15:8]};
  endfunction

  // Wire MemRd64: 4-DW header as two 64-bit beats (addr_hi then addr_lo).
  static function void pack_memrd64_tl_beats(
      input  logic [63:0] addr,
      input  logic [7:0]  tag,
      input  logic [15:0] requester_id,
      input  logic [3:0]  first_be,
      output logic [63:0] beat0,
      output logic [63:0] beat1);
    logic [31:0] alo, ahi;
    alo = addr[31:0];
    ahi = addr[63:32];
    beat0 = {4'h0, first_be, tag, requester_id[15:8], requester_id[7:0],
             8'h01, 8'h00, 8'h00, rivet_pkg::RIVET_TLP_B0_MEMRD64};
    // beat1 = {DW3=addr_lo, DW2=addr_hi} with same byte order as Mem32 addr field
    beat1 = {alo[7:0], alo[15:8], alo[23:16], alo[31:24],
             ahi[7:0], ahi[15:8], ahi[23:16], ahi[31:24]};
  endfunction

  // Wire CplD 1DW as two TL beats (exact layout from rivet_tl_rq_rc_tb).
  static function void pack_cpld_tl_beats(
      input  logic [15:0] requester_id,
      input  logic [7:0]  tag,
      input  logic [31:0] data,
      output logic [63:0] beat0,
      output logic [63:0] beat1);
    // smoke: {8'h04, 8'h00, 8'h01, 8'h00, 8'h01, 8'h00, 8'h00, CPLD}
    //         {data, 8'h00, tag, req_hi, req_lo}
    beat0 = {8'h04, 8'h00, 8'h01, 8'h00, 8'h01, 8'h00, 8'h00,
             rivet_pkg::RIVET_TLP_B0_CPLD};
    beat1 = {data, 8'h00, tag, requester_id[15:8], requester_id[7:0]};
  endfunction

  // DLL framed image: Seq# + TLP payload + LCRC (byte0 in [7:0]).
  static function void pack_dll_tlp_frame(
      input  logic [11:0] seq,
      input  logic [63:0] beat0,
      input  logic [63:0] beat1,
      input  int unsigned pld_bytes,
      output logic [8*32-1:0] frame,
      output int unsigned     frame_bytes);
    logic [8*160-1:0] crc_in;
    logic [15:0]      seq_w;
    logic [31:0]      lcrc;
    int unsigned      i, base;
    frame = '0;
    seq_w = rivet_pkg::rivet_tlp_seq_bytes(seq);
    frame[7:0]  = seq_w[7:0];
    frame[15:8] = seq_w[15:8];
    for (i = 0; i < 8 && i < pld_bytes; i++)
      frame[8*(2+i) +: 8] = beat0[8*i +: 8];
    for (i = 0; i < 8 && (8+i) < pld_bytes; i++)
      frame[8*(2+8+i) +: 8] = beat1[8*i +: 8];
    crc_in = '0;
    for (i = 0; i < 2 + pld_bytes; i++)
      crc_in[8*i +: 8] = frame[8*i +: 8];
    lcrc = rivet_pkg::rivet_lcrc32_calc(crc_in, 2 + pld_bytes);
    base = 2 + pld_bytes;
    frame[8*(base+0) +: 8] = lcrc[7:0];
    frame[8*(base+1) +: 8] = lcrc[15:8];
    frame[8*(base+2) +: 8] = lcrc[23:16];
    frame[8*(base+3) +: 8] = lcrc[31:24];
    frame_bytes = base + 4;
  endfunction

  // 128b/130b STP token (Base 4.0, 4.2.2.3.1), first Symbol in the low byte.
  // Separate from the design's: FCRC here is a bit-by-bit division of the
  // Length, L[0] first, by x^4 + x + 1.
  static function logic [31:0] stp_token(input int unsigned len_dw,
                                         input logic [11:0] seq);
    logic [14:0] r;
    logic        par;
    r   = '0;
    par = 1'b0;
    for (int i = 0; i < 11; i++) begin
      r[14 - i] = len_dw[i];
      par      ^= len_dw[i];
    end
    for (int i = 14; i >= 4; i--)
      if (r[i]) r = r ^ (15'h13 << (i - 4));
    par ^= ^r[3:0];
    return {seq[7:0], r[3:0], seq[11:8], par, len_dw[10:4], len_dw[3:0], 4'hF};
  endfunction

  // STP + payload + END (idx 0 = STP, idx nbytes+1 = END).
  static function logic [8:0] framed_tlp_sym(
      input int unsigned idx,
      input logic [8*32-1:0] payload,
      input int unsigned nbytes);
    if (idx == 0) return {1'b1, rivet_pkg::RIVET_SYM_STP};
    if (idx == nbytes + 1) return {1'b1, rivet_pkg::RIVET_SYM_END};
    if (idx >= 1 && idx <= nbytes)
      return {1'b0, payload[8*(idx-1) +: 8]};
    return {1'b0, 8'h00};
  endfunction

  // Seq# + CplD header + payload + LCRC. dw is 1..1024. 1024 encodes as
  // length 0 and byte count 0 (4096 bytes). mem[0] is {rsvd, seq[11:8]}.
  static function void pack_cpld_mem(
      input  logic [11:0] seq,
      input  logic [7:0]  tag,
      input  logic [15:0] req_id,
      input  int unsigned dw,
      ref    logic [7:0]  mem[0:4127],
      output int unsigned nbytes);
    int unsigned payload_b, n, i, bit_i;
    logic [9:0]  len10;
    logic [11:0] bcnt;
    logic [31:0] crc;
    logic [7:0]  b;
    logic        din, fb;
    payload_b = (dw >= 1024) ? 4096 : (dw * 4);
    len10     = (dw >= 1024) ? 10'd0 : dw[9:0];
    bcnt      = (payload_b >= 4096) ? 12'd0 : payload_b[11:0];
    mem[0]  = {4'h0, seq[11:8]};
    mem[1]  = seq[7:0];
    mem[2]  = rivet_pkg::RIVET_TLP_B0_CPLD;
    mem[3]  = 8'h00;
    mem[4]  = {6'h0, len10[9:8]};
    mem[5]  = len10[7:0];
    mem[6]  = 8'h00;
    mem[7]  = 8'h01;
    mem[8]  = {4'h0, bcnt[11:8]};
    mem[9]  = bcnt[7:0];
    mem[10] = req_id[7:0];
    mem[11] = req_id[15:8];
    mem[12] = tag;
    mem[13] = 8'h00;
    // Byte i of the payload is tag ^ i: a lost, repeated or swapped beat
    // shows up at the requester.
    for (i = 0; i < payload_b; i++)
      mem[14 + i] = tag ^ i[7:0];
    n   = 14 + payload_b;
    crc = 32'hFFFF_FFFF;
    for (i = 0; i < n; i++) begin
      b = mem[i];
      for (bit_i = 0; bit_i < 8; bit_i++) begin
        din = b[bit_i];
        fb  = crc[0] ^ din;
        crc = {1'b0, crc[31:1]};
        if (fb) crc = crc ^ 32'hEDB88320;
      end
    end
    crc = ~crc;
    mem[n]     = crc[7:0];
    mem[n + 1] = crc[15:8];
    mem[n + 2] = crc[23:16];
    mem[n + 3] = crc[31:24];
    nbytes = n + 4;
  endfunction
endclass : rivet_axi_tlp_util
