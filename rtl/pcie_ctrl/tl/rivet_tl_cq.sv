// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Pack BAR0 Mem32/Mem64 (and Msg) TLPs into PG213-style 64-bit AXI-ST CQ.
// IO requests and memory reads outside BAR0 get UR through ur_*; memory
// writes outside BAR0 are dropped. Every dropped TLP returns its credits.
// Mem64 BAR hit: addr_hi==0 and low 32 matches BAR0 (32-bit BAR aperture).

module rivet_tl_cq (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Internal DLL→TL byte stream (Cfg already filtered)
  input  logic [63:0] rx_tdata_i,
  input  logic [7:0]  rx_tkeep_i,
  input  logic        rx_tlast_i,
  input  logic        rx_tvalid_i,
  output logic        rx_tready_o,

  // BAR0 decode
  input  logic [31:0] bar0_base_i,
  input  logic [31:0] bar0_mask_i,
  input  logic        bar0_mem_en_i,

  // CQ NP credit (PG213)
  input  logic [1:0]  cq_np_req_i,
  output logic [5:0]  cq_np_req_count_o,

  // AXI-ST CQ (64-bit, dword keep)
  output logic [63:0] m_axis_cq_tdata,
  output logic [1:0]  m_axis_cq_tkeep,
  output logic        m_axis_cq_tlast,
  output logic        m_axis_cq_tvalid,
  input  logic        m_axis_cq_tready,
  output logic [87:0] m_axis_cq_tuser,

  // Unsupported Request: a non-posted request this function does not
  // implement (IO: no IO BAR; memory outside BAR0; locked reads; any other
  // type) waits here until the UR completer (rivet_tl_cfg) takes it. Posted
  // ones are dropped; ur_posted_o pulses for a memory write outside BAR0.
  output logic        ur_req_o,
  output logic [15:0] ur_req_id_o,
  output logic [7:0]  ur_tag_o,
  output logic [11:0] ur_byte_cnt_o,
  output logic [6:0]  ur_lower_addr_o,
  input  logic        ur_ack_i,
  output logic        ur_posted_o,
  output logic        ur_lock_o,        // the request was locked: CplLk

  // Set_Slot_Power_Limit (Msg code 0x50): data [7:0] value, [9:8] scale.
  output logic        slot_pwr_valid_o,
  output logic [7:0]  slot_pwr_value_o,
  output logic [1:0]  slot_pwr_scale_o,
  // A poisoned request arrived (2.7.2); the CQ still delivers its data.
  output logic        poison_o,
  // Max_Payload_Size from Device Control (128 << mps_i bytes). A request
  // with more data is Malformed: dropped, malformed_o pulses (2.2.2).
  input  logic [2:0]  mps_i = 3'd5,
  output logic        malformed_o,
  input  logic        rx_malf_i = 1'b0,  // with the header beat: Malformed by its length
  // PME_Turn_Off received: held until the PME_TO_Ack is built (5.3.3.2.1).
  output logic        pme_to_req_o,
  input  logic        pme_to_ack_i = 1'b0,

  // Credit pulse for TL: a TLP forwarded on CQ, or one dropped here
  output logic        rx_accept_o,
  output logic [7:0]  rx_hdr0_o,
  output logic [9:0]  rx_len_dw_o
);

  import rivet_pkg::*;

  typedef enum logic [2:0] {
    ST_IDLE  = 3'd0,
    ST_HDR1  = 3'd1,
    ST_HDR2  = 3'd2, // Mem64 second address beat
    ST_DESC0 = 3'd3,
    ST_DESC1 = 3'd4,
    ST_DATA  = 3'd5,
    ST_DROP  = 3'd6,
    ST_UR    = 3'd7  // wait for the UR completer
  } st_e;

  st_e          st_q;
  logic [7:0]   hdr0_q;
  logic [9:0]   len_q;
  logic [31:0]  addr_lo_q;
  logic [31:0]  addr_hi_q;
  logic [15:0]  req_id_q;
  logic [7:0]   tag_q;
  logic [2:0]   tc_q;       // Traffic Class, echoed in the Completion
  logic [2:0]   attr_q;     // {IDO, RO, NS}
  logic         poison_q;
  logic         malf_q;     // one cycle: a Malformed request was dropped
  logic         pme_to_q;   // PME_Turn_Off seen, PME_TO_Ack not yet built
  logic [3:0]   fbe_q, lbe_q;
  logic         is_wr_q;
  logic         is_64_q;
  logic [3:0]   req_type_q;
  // Write payload: PG213 puts it dense after the 4-DW descriptor. A Mem32
  // header is three DW, so its payload is one DW off and goes through carry_q.
  logic [63:0]  carry_q;
  logic [1:0]   cnt_q;      // data DW held in carry_q
  logic [10:0]  rem_q;      // data DW still to send on CQ
  logic         need_rx;    // this CQ data beat takes a wire beat
  logic         have_data_q;
  logic [5:0]   np_cnt_q;
  logic         ur_q;       // the request being dropped gets a UR completion
  logic         drop_acc_q; // a dropped TLP gives its credits back
  logic         lk_q;       // locked read: never forwarded
  logic         unk_q;      // a request type CQ does not decode
  logic         ur_posted_q;
  logic         sspl_q;     // dropping a Set_Slot_Power_Limit: take its data
  logic         drop_n_q;   // DROP beats seen (0, 1)
  logic         slot_pwr_valid_q;
  logic [9:0]   slot_pwr_q;

  function automatic logic [31:0] le32(input logic [31:0] w);
    return {w[7:0], w[15:8], w[23:16], w[31:24]};
  endfunction

  function automatic logic bar0_hit32(input logic [31:0] a);
    return bar0_mem_en_i && ((a & bar0_mask_i) == (bar0_base_i & bar0_mask_i));
  endfunction

  assign cq_np_req_count_o = np_cnt_q;

  logic np_ok;
  assign np_ok = is_wr_q || (np_cnt_q != 6'd0);

  assign need_rx = (st_q == ST_DATA) && (cnt_q != 2'd2) &&
                   !((cnt_q == 2'd1) && (rem_q == 11'd1));
  assign rx_tready_o = (st_q == ST_IDLE) || (st_q == ST_HDR1) || (st_q == ST_HDR2) ||
                       (st_q == ST_DROP) || (need_rx && m_axis_cq_tready);

  assign m_axis_cq_tvalid = ((st_q == ST_DESC0) || (st_q == ST_DESC1) ||
                             (st_q == ST_DATA && (!need_rx || rx_tvalid_i))) && np_ok;
  assign m_axis_cq_tkeep  = ((st_q == ST_DATA) && (rem_q < 11'd2)) ? 2'b01 : 2'b11;
  assign m_axis_cq_tlast  = (st_q == ST_DESC1 && !is_wr_q) ||
                            (st_q == ST_DATA && (rem_q <= 11'd2));
  assign m_axis_cq_tuser  = rivet_cq_tuser_pack(
      fbe_q, lbe_q,
      is_wr_q ? 32'h0000_000F : 32'h0,
      (st_q == ST_DESC0),
      1'b0);

  always_comb begin
    m_axis_cq_tdata = '0;
    unique case (st_q)
      ST_DESC0: begin
        m_axis_cq_tdata = {addr_hi_q, addr_lo_q[31:2], 2'b00};
      end
      ST_DESC1: begin
        // PG213 DW2: [10:0] Dword Count, [14:11] Req Type, [31:16] Requester ID.
        // DW3: [7:0] Tag, [27:25] TC, [30:28] Attr; Target Function, BAR ID
        // and BAR Aperture are 0.
        m_axis_cq_tdata[10:0]  = {1'b0, len_q};
        m_axis_cq_tdata[14:11] = req_type_q;
        m_axis_cq_tdata[31:16] = req_id_q;
        m_axis_cq_tdata[39:32] = tag_q;
        m_axis_cq_tdata[59:57] = tc_q;
        m_axis_cq_tdata[62:60] = attr_q;
      end
      ST_DATA: begin
        if (cnt_q == 2'd2)
          m_axis_cq_tdata = carry_q;
        else if (cnt_q == 2'd1)
          m_axis_cq_tdata = {(rem_q < 11'd2) ? 32'h0 : rx_tdata_i[31:0], carry_q[31:0]};
        else
          m_axis_cq_tdata = rx_tdata_i;
      end
      default: m_axis_cq_tdata = '0;
    endcase
  end

  assign rx_hdr0_o   = hdr0_q;
  // Data credits of every TLP with a payload, dropped ones included.
  assign rx_len_dw_o = rivet_tlp_has_data(hdr0_q) ?
                       ((len_q == 10'd0) ? 10'd1 : len_q) : 10'd0;
  assign rx_accept_o = ((st_q == ST_DESC0) && m_axis_cq_tvalid && m_axis_cq_tready) ||
                       drop_acc_q;

  logic is_io, ur_fix;
  assign is_io           = (hdr0_q == RIVET_TLP_B0_IORD) || (hdr0_q == RIVET_TLP_B0_IOWR);
  assign ur_fix          = is_io || unk_q;
  assign ur_posted_o     = ur_posted_q;
  assign ur_lock_o       = lk_q;
  assign slot_pwr_valid_o = slot_pwr_valid_q;
  assign slot_pwr_value_o = slot_pwr_q[7:0];
  assign slot_pwr_scale_o = slot_pwr_q[9:8];
  assign poison_o = poison_q;
  assign malformed_o = malf_q;
  assign pme_to_req_o = pme_to_q;
  assign ur_req_o        = (st_q == ST_UR);
  assign ur_req_id_o     = req_id_q;
  assign ur_tag_o        = tag_q;
  // 2.2.9: an IO completion has Byte Count 4 and Lower Address 0; so does
  // the UR to a type CQ does not decode.
  assign ur_byte_cnt_o   = ur_fix ? 12'd4 : rivet_be_byte_count(len_q, fbe_q, lbe_q);
  assign ur_lower_addr_o = ur_fix ? 7'd0 : rivet_be_lower_addr(addr_lo_q[6:0], fbe_q);

  // The input TLP still has beats to come: set by every beat taken without
  // tlast. A TLP Digest (TD 1) past the payload is not checked (2.7.1) and is
  // discarded in idle, not parsed as the next header (2.2.3).
  logic in_tlp_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)
      in_tlp_q <= 1'b0;
    else if (rx_tvalid_i && rx_tready_o)
      in_tlp_q <= !rx_tlast_i;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q        <= ST_IDLE;
      hdr0_q      <= '0;
      len_q       <= '0;
      addr_lo_q   <= '0;
      addr_hi_q   <= '0;
      req_id_q    <= '0;
      tag_q       <= '0;
      tc_q        <= '0;
      attr_q      <= '0;
      fbe_q       <= '0;
      lbe_q       <= '0;
      is_wr_q     <= 1'b0;
      is_64_q     <= 1'b0;
      req_type_q  <= RIVET_CQ_REQ_MEMRD;
      carry_q     <= '0;
      cnt_q       <= 2'd0;
      rem_q       <= 11'd0;
      have_data_q <= 1'b0;
      np_cnt_q    <= 6'd8;
      ur_q        <= 1'b0;
      drop_acc_q  <= 1'b0;
      poison_q    <= 1'b0;
      malf_q      <= 1'b0;
      pme_to_q    <= 1'b0;
      lk_q        <= 1'b0;
      unk_q       <= 1'b0;
      sspl_q      <= 1'b0;
      drop_n_q    <= 1'b0;
      slot_pwr_valid_q <= 1'b0;
      slot_pwr_q  <= '0;
      ur_posted_q <= 1'b0;
    end else begin
      drop_acc_q <= 1'b0;
      poison_q   <= 1'b0;
      if (pme_to_ack_i)
        pme_to_q <= 1'b0;
      ur_posted_q <= 1'b0;
      slot_pwr_valid_q <= 1'b0;
      if (cq_np_req_i != 2'b00 && np_cnt_q != 6'h3F)
        np_cnt_q <= np_cnt_q + 6'(cq_np_req_i);
      if (!is_wr_q && (st_q == ST_DESC0) && m_axis_cq_tvalid && m_axis_cq_tready &&
          (np_cnt_q != 6'd0))
        np_cnt_q <= np_cnt_q - 6'd1;

      malf_q <= 1'b0;
      unique case (st_q)
        ST_IDLE: begin
          if (rx_tvalid_i && rx_tready_o && !in_tlp_q) begin
            automatic logic [7:0] b0 = rx_tdata_i[7:0];
            automatic logic [10:0] ldw;
            ldw = rivet_tlp_has_data(b0) ? ((rivet_tlp_len_dw(rx_tdata_i[23:16], rx_tdata_i[31:24]) == 10'd0) ?
                                            11'd1024 : {1'b0, rivet_tlp_len_dw(rx_tdata_i[23:16], rx_tdata_i[31:24])}) : 11'd0;
            // EP (header byte 2 bit 6) on a TLP with data: Poisoned TLP Received.
            poison_q <= rx_tdata_i[22] && rivet_tlp_has_data(b0);
            hdr0_q   <= b0;
            len_q    <= rivet_tlp_len_dw(rx_tdata_i[23:16], rx_tdata_i[31:24]);
            req_id_q <= {rx_tdata_i[39:32], rx_tdata_i[47:40]};  // {bus, devfn}
            tag_q    <= rx_tdata_i[55:48];
            tc_q     <= rx_tdata_i[14:12];
            attr_q   <= {rx_tdata_i[10], rx_tdata_i[21:20]};
            fbe_q    <= rx_tdata_i[59:56];
            lbe_q    <= rx_tdata_i[63:60];
            is_64_q  <= (b0 == RIVET_TLP_B0_MEMRD64) || (b0 == RIVET_TLP_B0_MEMWR64) ||
                        (b0 == RIVET_TLP_B0_MRDLK64);
            lk_q     <= (b0 == RIVET_TLP_B0_MRDLK32) || (b0 == RIVET_TLP_B0_MRDLK64);
            is_wr_q  <= (b0 == RIVET_TLP_B0_MEMWR32) || (b0 == RIVET_TLP_B0_MEMWR64) ||
                        (b0 == RIVET_TLP_B0_IOWR) || (b0 == RIVET_TLP_B0_MSGD);
            unique case (b0)
              RIVET_TLP_B0_MEMWR32, RIVET_TLP_B0_MEMWR64: req_type_q <= RIVET_CQ_REQ_MEMWR;
              RIVET_TLP_B0_IORD:                          req_type_q <= RIVET_CQ_REQ_IORD;
              RIVET_TLP_B0_IOWR:                          req_type_q <= RIVET_CQ_REQ_IOWR;
              RIVET_TLP_B0_MSG, RIVET_TLP_B0_MSGD:        req_type_q <= RIVET_CQ_REQ_MSG;
              default:                                    req_type_q <= RIVET_CQ_REQ_MEMRD;
            endcase
            if ((ldw > (11'd32 << mps_i)) || rx_malf_i ||
                rivet_tlp_rx_malformed(b0, rx_tdata_i[14:12], rx_tdata_i[63:56])) begin
              // Malformed: more data than Max_Payload_Size (2.2.2), an undefined
              // Fmt/Type, or a Message off TC0 (2.2.8). Dropped without a
              // completion; its credits are returned.
              malf_q      <= 1'b1;
              poison_q    <= 1'b0;
              unk_q       <= 1'b1;
              ur_q        <= 1'b0;
              ur_posted_q <= 1'b0;
              sspl_q      <= 1'b0;
              drop_n_q    <= 1'b0;
              if (!rx_tlast_i)
                st_q <= ST_DROP;
              else begin
                drop_acc_q <= 1'b1;
                st_q       <= ST_IDLE;
              end
            end else             if ((b0 == RIVET_TLP_B0_MEMRD32) || (b0 == RIVET_TLP_B0_MEMWR32) ||
                (b0 == RIVET_TLP_B0_MEMRD64) || (b0 == RIVET_TLP_B0_MEMWR64) ||
                (b0 == RIVET_TLP_B0_IORD) || (b0 == RIVET_TLP_B0_IOWR) ||
                (b0 == RIVET_TLP_B0_MSG) || (b0 == RIVET_TLP_B0_MSGD) ||
                (b0 == RIVET_TLP_B0_MRDLK32) || (b0 == RIVET_TLP_B0_MRDLK64)) begin
              // A locked read takes the read path and always misses: an
              // Endpoint completes it with UR.
              unk_q <= 1'b0;
              ur_q  <= 1'b0;
              st_q  <= ST_HDR1;
            end else begin
              // Any other request type is unsupported: UR if it is
              // non-posted. Other messages (type 10rrr) and completions
              // (type 0101x) are posted and dropped.
              automatic logic np;
              np    = (b0[4:3] != 2'b10) && (b0[4:1] != 4'b0101);
              unk_q <= 1'b1;
              ur_q  <= np;
              // Byte 7 of a Message is its code. Vendor_Defined Type 0 is
              // an Unsupported Request here (Type 1 is dropped silently).
              ur_posted_q <= (b0[4:3] == 2'b10) && (rx_tdata_i[63:56] == 8'h7E);
              sspl_q      <= (b0[4:3] == 2'b10) && b0[6] && (rx_tdata_i[63:56] == 8'h50);
              // PME_Turn_Off (code 0x19, no data): PME_TO_Ack goes back.
              if ((b0[4:3] == 2'b10) && !b0[6] && (rx_tdata_i[63:56] == 8'h19))
                pme_to_q <= 1'b1;
              drop_n_q    <= 1'b0;
              if (!rx_tlast_i)
                st_q <= ST_DROP;
              else begin
                drop_acc_q <= 1'b1;
                st_q       <= np ? ST_UR : ST_IDLE;
              end
            end
          end
        end
        ST_HDR1: begin
          if (rx_tvalid_i && rx_tready_o) begin
            if (is_64_q) begin
              // Mem64: beat1 = {DW3=addr_lo, DW2=addr_hi}
              addr_hi_q <= le32(rx_tdata_i[31:0]);
              addr_lo_q <= le32(rx_tdata_i[63:32]);
              if (is_wr_q && !rx_tlast_i)
                st_q <= ST_HDR2; // data on following beat
              else begin
                have_data_q <= 1'b0;
                if (!lk_q && (le32(rx_tdata_i[31:0]) == 32'h0) &&
                    bar0_hit32(le32(rx_tdata_i[63:32])))
                  st_q <= ST_DESC0;
                else begin
                  // Outside BAR0 (or locked): a read gets UR, a write is dropped.
                  ur_q        <= !is_wr_q;
                  ur_posted_q <= is_wr_q;
                  if (!rx_tlast_i)
                    st_q <= ST_DROP;
                  else begin
                    drop_acc_q <= 1'b1;
                    st_q       <= is_wr_q ? ST_IDLE : ST_UR;
                  end
                end
              end
            end else begin
              // Mem32 / IO / Msg: beat1 low DW = address
              addr_hi_q <= 32'h0;
              addr_lo_q <= le32(rx_tdata_i[31:0]);
              if (is_wr_q) begin
                carry_q     <= {32'h0, rx_tdata_i[63:32]};
                cnt_q       <= 2'd1;
                rem_q       <= (len_q == 10'd0) ? 11'd1024 : {1'b0, len_q};
                have_data_q <= 1'b1;
              end else
                have_data_q <= 1'b0;
              if ((hdr0_q == RIVET_TLP_B0_MSG) || (hdr0_q == RIVET_TLP_B0_MSGD) ||
                  (!is_io && !lk_q && bar0_hit32(le32(rx_tdata_i[31:0]))))
                st_q <= ST_DESC0;
              else begin
                // No IO BAR, so IO requests get UR (both are non-posted).
                // Memory outside BAR0 (or locked): a read gets UR, a write
                // is dropped.
                ur_q        <= is_io || !is_wr_q;
                ur_posted_q <= !is_io && is_wr_q;
                if (!rx_tlast_i)
                  st_q <= ST_DROP;
                else begin
                  drop_acc_q <= 1'b1;
                  st_q       <= (is_io || !is_wr_q) ? ST_UR : ST_IDLE;
                end
              end
            end
          end
        end
        ST_HDR2: begin
          // Mem64 write: the first data beat is already dword-aligned.
          if (rx_tvalid_i && rx_tready_o) begin
            carry_q     <= rx_tdata_i;
            cnt_q       <= (len_q == 10'd1) ? 2'd1 : 2'd2;
            rem_q       <= (len_q == 10'd0) ? 11'd1024 : {1'b0, len_q};
            have_data_q <= 1'b1;
            if ((addr_hi_q == 32'h0) && bar0_hit32(addr_lo_q))
              st_q <= ST_DESC0;
            else begin
              ur_q        <= 1'b0;   // a posted write outside BAR0 is dropped
              ur_posted_q <= 1'b1;
              if (!rx_tlast_i)
                st_q <= ST_DROP;
              else begin
                drop_acc_q <= 1'b1;
                st_q       <= ST_IDLE;
              end
            end
          end
        end
        ST_DESC0: begin
          if (m_axis_cq_tvalid && m_axis_cq_tready)
            st_q <= ST_DESC1;
        end
        ST_DESC1: begin
          if (m_axis_cq_tvalid && m_axis_cq_tready) begin
            if (is_wr_q && have_data_q)
              st_q <= ST_DATA;
            else
              st_q <= ST_IDLE;
          end
        end
        ST_DATA: begin
          if (m_axis_cq_tvalid && m_axis_cq_tready) begin
            if (cnt_q == 2'd2)
              cnt_q <= 2'd0;
            else if ((cnt_q == 2'd1) && need_rx)
              carry_q[31:0] <= rx_tdata_i[63:32];
            if (rem_q <= 11'd2) begin
              have_data_q <= 1'b0;
              st_q <= ST_IDLE;
            end else
              rem_q <= rem_q - 11'd2;
          end
        end
        ST_DROP: begin
          // A Message has a 4-DW header: its data starts at the second
          // DROP beat (byte 16).
          if (rx_tvalid_i && rx_tready_o) begin
            drop_n_q <= 1'b1;
            if (sspl_q && drop_n_q) begin
              slot_pwr_q       <= rx_tdata_i[9:0];
              slot_pwr_valid_q <= 1'b1;
              sspl_q           <= 1'b0;
            end
          end
          if (rx_tvalid_i && rx_tready_o && rx_tlast_i) begin
            drop_acc_q <= 1'b1;
            st_q       <= ur_q ? ST_UR : ST_IDLE;
          end
        end
        ST_UR: begin
          if (ur_ack_i) begin
            ur_q <= 1'b0;
            st_q <= ST_IDLE;
          end
        end
        default: st_q <= ST_IDLE;
      endcase
    end
  end

  wire unused_keep = |rx_tkeep_i;

endmodule : rivet_tl_cq
