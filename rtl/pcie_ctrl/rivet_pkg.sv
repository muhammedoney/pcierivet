// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Common parameters and types for Rivet soft PCIe controller.

package rivet_pkg;

  typedef enum int unsigned {
    RIVET_MODE_EP  = 0, // Endpoint
    RIVET_MODE_RC  = 1, // Root Complex / Root Port
    RIVET_MODE_USP = 2, // Switch Upstream Port
    RIVET_MODE_DSP = 3  // Switch Downstream Port
  } rivet_mode_e;

  // Board select for rivet_pcie_phy_wrap. Same idea as Wupper CARD_TYPE:
  // one wrapper, the generate picks the vendor PHY for that board.
  localparam int unsigned RIVET_BOARD_VCU118 = 0; // PG239, XCVU9P
  localparam int unsigned RIVET_BOARD_VMK180 = 1; // PG345, XCVM1802

  typedef enum int unsigned {
    RIVET_GEN1 = 1,
    RIVET_GEN2 = 2,
    RIVET_GEN3 = 3,
    RIVET_GEN4 = 4,
    RIVET_GEN5 = 5
  } rivet_gen_e;

  // PG213 cfg_ltssm_state[5:0] encodings (locked — see docs/mac.md).
  typedef enum logic [5:0] {
    RIVET_LTSSM_DETECT_QUIET              = 6'h00,
    RIVET_LTSSM_DETECT_ACTIVE             = 6'h01,
    RIVET_LTSSM_POLLING_ACTIVE            = 6'h02,
    RIVET_LTSSM_POLLING_COMPLIANCE        = 6'h03,
    RIVET_LTSSM_POLLING_CONFIGURATION     = 6'h04,
    RIVET_LTSSM_CFG_LINKWIDTH_START       = 6'h05,
    RIVET_LTSSM_CFG_LINKWIDTH_ACCEPT      = 6'h06,
    RIVET_LTSSM_CFG_LANENUM_ACCEPT        = 6'h07,
    RIVET_LTSSM_CFG_LANENUM_WAIT          = 6'h08,
    RIVET_LTSSM_CFG_COMPLETE              = 6'h09,
    RIVET_LTSSM_CFG_IDLE                  = 6'h0A,
    RIVET_LTSSM_RECOVERY_RCVRLOCK         = 6'h0B,
    RIVET_LTSSM_RECOVERY_SPEED            = 6'h0C,
    RIVET_LTSSM_RECOVERY_RCVRCFG          = 6'h0D,
    RIVET_LTSSM_RECOVERY_IDLE             = 6'h0E,
    RIVET_LTSSM_L0                        = 6'h10,
    RIVET_LTSSM_TX_L0S                    = 6'h15,
    RIVET_LTSSM_L1_ENTRY                  = 6'h17,
    RIVET_LTSSM_L1_IDLE                   = 6'h18,
    RIVET_LTSSM_L2_IDLE                   = 6'h19,  // L2/L3 Ready: Electrical Idle
    RIVET_LTSSM_DISABLED                  = 6'h20,
    RIVET_LTSSM_LOOPBACK_ENTRY            = 6'h21,
    RIVET_LTSSM_LOOPBACK_ACTIVE           = 6'h22,
    RIVET_LTSSM_LOOPBACK_EXIT             = 6'h23,
    RIVET_LTSSM_LOOPBACK_EXIT_TIMEOUT     = 6'h24,
    RIVET_LTSSM_HOT_RESET                 = 6'h27,
    RIVET_LTSSM_RCVRY_EQ0                 = 6'h28,
    RIVET_LTSSM_RCVRY_EQ1                 = 6'h29,
    RIVET_LTSSM_RCVRY_EQ2                 = 6'h2A,
    RIVET_LTSSM_RCVRY_EQ3                 = 6'h2B
  } rivet_ltssm_state_e;

  // PIPE PowerDown[1:0] (PCIe) — docs/pipe-notes.md
  typedef enum logic [1:0] {
    RIVET_PIPE_P0  = 2'b00,
    RIVET_PIPE_P0S = 2'b01,
    RIVET_PIPE_P1  = 2'b10,
    RIVET_PIPE_P2  = 2'b11
  } rivet_pipe_powerdown_e;

  // PIPE Rate[2:0]. Link training always runs at 2.5 GT/s; 5.0 GT/s is only
  // reached through Recovery.Speed (Base 2.1 §4.2.6.2.4).
  typedef enum logic [2:0] {
    RIVET_PIPE_RATE_GEN1 = 3'd0,
    RIVET_PIPE_RATE_GEN2 = 3'd1,
    RIVET_PIPE_RATE_GEN3 = 3'd2,
    RIVET_PIPE_RATE_GEN4 = 3'd3
  } rivet_pipe_rate_e;

  // PIPE RxStatus[2:0] per lane.
  typedef enum logic [2:0] {
    RIVET_RXSTATUS_OK           = 3'b000,
    RIVET_RXSTATUS_SKP_ADDED    = 3'b001,
    RIVET_RXSTATUS_SKP_REMOVED  = 3'b010,
    RIVET_RXSTATUS_RX_DETECTED  = 3'b011,
    RIVET_RXSTATUS_DECODE_ERR   = 3'b100,
    RIVET_RXSTATUS_EB_OVERFLOW  = 3'b101,
    RIVET_RXSTATUS_EB_UNDERFLOW = 3'b110,
    RIVET_RXSTATUS_DISPARITY    = 3'b111
  } rivet_pipe_rxstatus_e;

  // 8b/10b control symbols the MAC places on txdata with txdatak asserted.
  localparam logic [7:0] RIVET_SYM_COM = 8'hBC; // K28.5 comma
  localparam logic [7:0] RIVET_SYM_SKP = 8'h1C; // K28.0
  localparam logic [7:0] RIVET_SYM_FTS = 8'h3C; // K28.1
  localparam logic [7:0] RIVET_SYM_IDL = 8'h7C; // K28.3 (EIOS filler)
  localparam logic [7:0] RIVET_SYM_PAD = 8'hF7; // K23.7
  // Packet framing tokens (Base 2.1 §4.2.2) — Logical Idle plane before 8b/10b.
  localparam logic [7:0] RIVET_SYM_SDP = 8'h5C; // K28.2 Start DLLP
  localparam logic [7:0] RIVET_SYM_STP = 8'hFB; // K27.7 Start TLP
  localparam logic [7:0] RIVET_SYM_END = 8'hFD; // K29.7 End good packet
  localparam logic [7:0] RIVET_SYM_EDB = 8'hFE; // K30.7 End bad / nullified

  // Framing tokens at 8 and 16 GT/s (Base 4.0, 4.2.2.3.1). The first Symbol
  // on Lane 0 is the low byte. Every token starts on a DW of the data stream.
  localparam logic [31:0] RIVET_TOK_EDS   = 32'h0090_801F; // End of Data Stream
  localparam logic [31:0] RIVET_TOK_EDB   = 32'hC0C0_C0C0; // End Bad, after a nullified TLP
  localparam logic [15:0] RIVET_TOK_SDP   = 16'hACF0;      // Start of DLLP, then 6 DLLP bytes
  localparam logic [10:0] RIVET_STP_MIN_DW = 11'd5;        // STP + 3 DW header + LCRC
  localparam logic [10:0] RIVET_STP_MAX_DW = 11'd1031;     // + 4 DW header, 1024 DW, digest

  // {parity, FCRC[3:0]} over the STP Length. FCRC divides by x^4 + x + 1,
  // L[0] first; the parity makes the whole 16 bits even.
  function automatic logic [4:0] rivet_stp_check(input logic [10:0] l);
    logic [3:0] c;
    c[0] = l[10] ^ l[7] ^ l[6] ^ l[4] ^ l[2] ^ l[1] ^ l[0];
    c[1] = l[10] ^ l[9] ^ l[7] ^ l[5] ^ l[4] ^ l[3] ^ l[2];
    c[2] = l[9]  ^ l[8] ^ l[6] ^ l[4] ^ l[3] ^ l[2] ^ l[1];
    c[3] = l[8]  ^ l[7] ^ l[5] ^ l[3] ^ l[2] ^ l[1] ^ l[0];
    return {^{l, c}, c};
  endfunction

  // Length counts DWs: this token, header, payload, digest, and LCRC.
  function automatic logic [31:0] rivet_stp_token(input logic [10:0] len_dw,
                                                  input logic [11:0] seq);
    logic [4:0] chk;
    chk = rivet_stp_check(len_dw);
    return {seq[7:0], chk[3:0], seq[11:8], chk[4], len_dw[10:4], len_dw[3:0], 4'hF};
  endfunction

  // Wire DLLP: SDP + 6 bytes + END. Bytes 1..4 = info, bytes 5..6 = CRC-16.
  // The DLL↔MAC beat stays 64-bit (bytes 7..8 unused).
  localparam int unsigned RIVET_DLLP_INFO_BYTES  = 4;
  localparam int unsigned RIVET_DLLP_WIRE_BYTES  = 6;
  localparam int unsigned RIVET_DLLP_FRAMED_LEN  = 8;

  // TS identifier symbols (Base 2.1 Tables 4-2/4-3). A polarity-inverted lane
  // delivers the bitwise complement, which is the documented inversion hint.
  localparam logic [7:0] RIVET_SYM_TS1_ID     = 8'h4A; // D10.2
  localparam logic [7:0] RIVET_SYM_TS2_ID     = 8'h45; // D5.2
  localparam logic [7:0] RIVET_SYM_TS1_ID_INV = 8'hB5; // D21.5
  localparam logic [7:0] RIVET_SYM_TS2_ID_INV = 8'hBA; // D26.5

  // TS Data Rate Identifier (Symbol 4). Bit 1 = 2.5 GT/s, bit 2 = 5.0 GT/s.
  // Supported rates are advertised even while the link trains at 2.5 GT/s.
  localparam logic [7:0] RIVET_TS_RATE_GEN1  = 8'h02;
  localparam logic [7:0] RIVET_TS_RATE_GEN2  = 8'h06;
  // Symbol 0 of the 128b/130b ordered sets, and what follows it (4.2.4, 4.2.7).
  localparam logic [7:0] RIVET_SYM_TS1_BLK   = 8'h1E;
  localparam logic [7:0] RIVET_SYM_TS2_BLK   = 8'h2D;
  localparam logic [7:0] RIVET_SYM_SKP_BLK   = 8'hAA;
  localparam logic [7:0] RIVET_SYM_SKP_END   = 8'hE1; // SKP Symbol 12, three LFSR bytes follow
  localparam logic [7:0] RIVET_SYM_EIOS_BLK  = 8'h66; // all 16 Symbols
  localparam logic [7:0] RIVET_SYM_SDS_BLK   = 8'hE1;
  localparam logic [7:0] RIVET_SYM_SDS_BODY  = 8'h55;
  localparam logic [7:0] RIVET_SYM_FTS_BLK   = 8'h55;
  // EIEOS: 00h FFh at 8.0 GT/s, 00h 00h FFh FFh at 16.0 GT/s, repeated.
  localparam logic [7:0] RIVET_SYM_EIEOS_BLK = 8'h00;
  // The rest of the FTS at a block rate, Symbol 0 in the low byte.
  localparam logic [127:0] RIVET_FTS_BLK = 128'h8E8B8D80_7F88EC6E_25C9C6CC_C74E4755;
  // Sync headers on the PIPE.
  localparam logic [1:0] RIVET_SYNC_OS       = 2'b01;
  localparam logic [1:0] RIVET_SYNC_DATA     = 2'b10;
  // TS sets between two EIEOSs (4.2.4.3), and blocks from SKP to SKP: 370 to
  // 375 (4.2.7.3).
  localparam int unsigned RIVET_EIEOS_TS       = 32;
  localparam int unsigned RIVET_SKP_BLOCKS     = 372;
  localparam int unsigned RIVET_PACE_WORDS     = 64;  // PIPE words between two pauses of the PHY
  localparam logic [7:0] RIVET_TS_RATE_GEN3  = 8'h0E;
  // Bit 4 advertises 16 GT/s. Bits 1–3 stay set, same pattern as Gen3.
  localparam logic [7:0] RIVET_TS_RATE_GEN4  = 8'h1E;
  localparam int unsigned RIVET_TS_RATE_SPEED_CHANGE_BIT = 7;

  // Symbols carried in one pipe word. Gen1/Gen2 use the low 16 bits even when
  // the elaboration is wider. Gen3 is four symbols. Gen4 is eight.
  function automatic bit rivet_pipe_block_rate(input logic [2:0] rate);
    return (rate == RIVET_PIPE_RATE_GEN3) || (rate == RIVET_PIPE_RATE_GEN4);
  endfunction

  function automatic int unsigned rivet_pipe_nsym(input logic [2:0] rate);
    if (rate == RIVET_PIPE_RATE_GEN4)
      return 8;
    if (rate == RIVET_PIPE_RATE_GEN3)
      return 4;
    return 2;
  endfunction

  // Replay timer limit (Base 3.5.2.1): three times the Ack latency limit of
  // Tables 3-4/3-5, in Symbol Times. Ack latency = (Max_Payload_Size + 28) x
  // AckFactor / Link Width + Internal Delay, rounded down. AckFactor 1.4 at
  // x1-x4 up to 256 bytes, 1.0 above; x8 2.5, 1.5, then 1.0. Internal Delay
  // 19 Symbol Times at 2.5 GT/s, 70 at 5.0 GT/s (these reproduce the tables);
  // 115 at 8.0 and 200 at 16.0 GT/s. mps is the Device Control encoding.
  function automatic int unsigned rivet_replay_limit_sym(input logic [2:0] mps,
                                                         input logic [3:0] width,
                                                         input logic [2:0] rate);
    // A width between the PCIe ones counts as the next narrower; constant
    // divisors only.
    int unsigned bytes, af10, idelay, lat;
    bytes  = 128 << ((mps > 3'd5) ? 3'd5 : mps);
    if (width >= 4'd8)      af10 = (bytes == 128) ? 25 : (bytes == 256) ? 15 : 10;
    else                    af10 = (bytes <= 256) ? 14 : 10;
    idelay = (rate == RIVET_PIPE_RATE_GEN4) ? 200 :
             (rate == RIVET_PIPE_RATE_GEN3) ? 115 :
             (rate == RIVET_PIPE_RATE_GEN2) ? 70 : 19;
    if (width >= 4'd8)      lat = ((bytes + 28) * af10) / 80;
    else if (width >= 4'd4) lat = ((bytes + 28) * af10) / 40;
    else if (width >= 4'd2) lat = ((bytes + 28) * af10) / 20;
    else                    lat = ((bytes + 28) * af10) / 10;
    return 3 * (lat + idelay);
  endfunction

  // TS Training Control (Symbol 5) bit positions.
  localparam int unsigned RIVET_TS_TC_HOT_RESET  = 0;
  localparam int unsigned RIVET_TS_TC_DISABLE    = 1;
  localparam int unsigned RIVET_TS_TC_LOOPBACK   = 2;
  localparam int unsigned RIVET_TS_TC_NO_SCRAM   = 3;
  localparam int unsigned RIVET_TS_TC_COMPL_RX   = 4;

  // Ordered-set lengths in symbols at 2.5/5.0 GT/s 8b/10b encoding.
  localparam int unsigned RIVET_TS_LEN      = 16;
  localparam int unsigned RIVET_SHORT_OS_LEN = 4; // SKP / FTS / EIOS at Gen1 rate
  // Gen1 and Gen2 (8b/10b) both require TX SKP OS in L0 for clock compensation.
  // Base: schedule between 1180 and 1538 Symbol Times (never mid-packet).
  localparam int unsigned RIVET_SKP_MIN_SYM_TIMES = 1180;
  localparam int unsigned RIVET_SKP_MAX_SYM_TIMES = 1538;
  localparam int unsigned RIVET_SKP_INTERVAL_SYM  = 1400; // mid-range pick

  // Exit thresholds from the LTSSM sections (Base 2.1 §4.2.6.2 / §4.2.6.3).
  localparam int unsigned RIVET_N_TS_CONSEC     = 8;    // consecutive TS received
  localparam int unsigned RIVET_N_TS_NUM_CONSEC = 2;    // consecutive TS carrying numbers
  localparam int unsigned RIVET_N_IDLE_CONSEC   = 8;    // consecutive Idle symbol times
  localparam int unsigned RIVET_N_TS_AFTER_RX   = 16;   // TS sent after first TS received
  // Recovery.RcvrCfg -> Recovery.Speed: TS2s sent with speed_change after one
  // received with it (Base 4.2.6.4.3): at least 32 at 8b/10b, 128 at
  // 128b/130b. 16 more at 8b/10b, so a partner that counts its own 32 from
  // a little later is done before this side goes electrically idle.
  localparam int unsigned RIVET_N_TS2_SPEED_8B   = 48;
  localparam int unsigned RIVET_N_TS2_SPEED_128B = 128;
  localparam int unsigned RIVET_N_IDLE_TX       = 16;   // Idle symbols sent after first RX
  localparam int unsigned RIVET_N_TS1_POLLING   = 1024; // TS1 sent before Polling.Config

  typedef enum logic [1:0] {
    RIVET_MAC_PKT_IDLE = 2'b00,
    RIVET_MAC_PKT_DLLP = 2'b01,
    RIVET_MAC_PKT_TLP  = 2'b10
  } rivet_mac_pkt_type_e;

  typedef enum logic [3:0] {
    RIVET_MAC_OS_NONE  = 4'd0, // transmitter parked (electrical idle)
    RIVET_MAC_OS_TS1   = 4'd1,
    RIVET_MAC_OS_TS2   = 4'd2,
    RIVET_MAC_OS_SKP   = 4'd3,
    RIVET_MAC_OS_EIOS  = 4'd4,
    RIVET_MAC_OS_FTS   = 4'd5,
    RIVET_MAC_OS_IDLE  = 4'd6, // logical Idle data symbols
    // 128b/130b only. The transmitter inserts them, the LTSSM never asks.
    RIVET_MAC_OS_EIEOS = 4'd7,
    RIVET_MAC_OS_SDS   = 4'd8
  } rivet_mac_os_type_e;

  // DLL -> MAC TX payload beat (AXI-ST-like; not user AXI-ST).
  // 32 bytes per beat. Gen2 fills data[63:0] and keep[7:0]. Gen3 fills
  // data[127:0] and keep[15:0]. Gen4 x4 fills all 32 bytes.
  typedef struct packed {
    logic [255:0]         data;
    logic [31:0]          keep;
    logic                 sop;
    logic                 eop;
    rivet_mac_pkt_type_e  pkt_type;
  } rivet_dll_mac_tx_beat_t;

  // MAC -> DLL RX payload beat. Same 32-byte layout as the TX beat.
  typedef struct packed {
    logic [255:0]         data;
    logic [31:0]          keep;
    logic                 sop;
    logic                 eop;
    logic                 err;
    logic                 nullified;  // with err: the TLP ended in EDB (3.6.3.1)
    rivet_mac_pkt_type_e  pkt_type;
  } rivet_dll_mac_rx_beat_t;

  // MAC/LTSSM -> DLL control sideband (internal; not config space).
  typedef struct packed {
    logic                 link_up;
    rivet_ltssm_state_e   ltssm_state;
    logic [2:0]           negotiated_width; // 1/2/4 encoded later
    logic [1:0]           negotiated_speed; // Gen encoding
    logic                 accept_dll_tlp;   // typically L0 only
    logic                 replay_freeze;
    logic [2:0]           pipe_rate;        // PIPE rate code (Gen1=0 .. Gen3=2)
  } rivet_mac_dll_sb_t;

  // DLL -> MAC/LTSSM control sideband.
  typedef struct packed {
    logic                 dl_up;                 // Active or Replay
    logic                 replay_timer_expired;
    logic                 nak_storm;
    logic                 tx_idle_req;
  } rivet_dll_mac_sb_t;

  // Data Link Control and Management SM (Gen2 VC0 subset; no DL_Feature).
  // Replay is not a DLCMSM state — it is a busy flag under DL_Active.
  typedef enum logic [1:0] {
    RIVET_DL_INACTIVE = 2'd0,
    RIVET_DL_INIT     = 2'd1,
    RIVET_DL_ACTIVE   = 2'd2
  } rivet_dl_state_e;

  // -------------------------------------------------------------------------
  // DLLP / flow-control types (Base 2.1 §3.4). On the wire a DLLP is 32 bits of
  // information plus CRC-16 (6 symbols between SDP and END). The DLL↔MAC beat
  // stays 64-bit; do not shrink it to LANES*16.
  // -------------------------------------------------------------------------
  localparam int unsigned RIVET_DLLP_BYTES = 8;
  localparam int unsigned RIVET_DLL_DATA_W_DEFAULT = 64; // one DLLP / beat today

  // High nibble of FC DLLP Type field (VC is OR'd into [2:0]).
  typedef enum logic [3:0] {
    RIVET_DLLP_FC_INIT1_P  = 4'h4,
    RIVET_DLLP_FC_INIT1_NP = 4'h5,
    RIVET_DLLP_FC_INIT1_CPL = 4'h6,
    RIVET_DLLP_FC_UPDATE_P  = 4'h8,
    RIVET_DLLP_FC_UPDATE_NP = 4'h9,
    RIVET_DLLP_FC_UPDATE_CPL = 4'hA,
    RIVET_DLLP_FC_INIT2_P  = 4'hC,
    RIVET_DLLP_FC_INIT2_NP = 4'hD,
    RIVET_DLLP_FC_INIT2_CPL = 4'hE
  } rivet_dllp_fc_kind_e;

  localparam logic [7:0] RIVET_DLLP_TYPE_ACK = 8'h00;
  localparam logic [7:0] RIVET_DLLP_TYPE_NAK = 8'h10;
  // Power management DLLPs (3.5.1, 5.3.2).
  localparam logic [7:0] RIVET_DLLP_TYPE_PM_ENTER_L1  = 8'h20;
  localparam logic [7:0] RIVET_DLLP_TYPE_PM_ENTER_L23 = 8'h21;
  localparam logic [7:0] RIVET_DLLP_TYPE_PM_AS_REQ_L1 = 8'h23;
  localparam logic [7:0] RIVET_DLLP_TYPE_PM_REQ_ACK   = 8'h24;

  typedef enum logic [2:0] {
    RIVET_DLLP_KIND_NONE = 3'd0,
    RIVET_DLLP_KIND_ACK  = 3'd1,
    RIVET_DLLP_KIND_NAK  = 3'd2,
    RIVET_DLLP_KIND_FC   = 3'd3,
    RIVET_DLLP_KIND_PM   = 3'd4   // PM DLLP: its type byte in hdr_fc
  } rivet_dllp_kind_e;

  // One VC's six credit counters (+ infinite flags). Hdr=8b, Data=12b fields.
  typedef struct packed {
    logic [7:0]  ph;
    logic [11:0] pd;
    logic [7:0]  nph;
    logic [11:0] npd;
    logic [7:0]  cplh;
    logic [11:0] cpld;
    logic        ph_inf;
    logic        pd_inf;
    logic        nph_inf;
    logic        npd_inf;
    logic        cplh_inf;
    logic        cpld_inf;
  } rivet_fc_credit_set_t;

  // TL -> DLL: advertised CA, free pulses, and TX credit consume (D3).
  typedef struct packed {
    rivet_fc_credit_set_t ca;
    logic                 ph_freed;
    logic                 pd_freed;
    logic                 nph_freed;
    logic                 npd_freed;
    logic                 cplh_freed;
    logic                 cpld_freed;
    logic                 consume_ph;
    logic                 consume_pd;
    logic                 consume_nph;
    logic                 consume_npd;
    logic                 consume_cplh;
    logic                 consume_cpld;
    logic [7:0]           consume_ph_amt;
    logic [11:0]          consume_pd_amt;
    logic [7:0]           consume_nph_amt;
    logic [11:0]          consume_npd_amt;
    logic [7:0]           consume_cplh_amt;
    logic [11:0]          consume_cpld_amt;
  } rivet_tl_dll_fc_sb_t;

  // DLL -> TL: peer CL, consumed, available, gate status + DL feature status.
  typedef struct packed {
    rivet_fc_credit_set_t cl;
    rivet_fc_credit_set_t cc;
    rivet_fc_credit_set_t av; // CL-CC (finite); *_inf mirrors CL infinite
    logic                 fc_init_done;
    logic                 dl_up;         // DL SM Active or Replay (from rivet_dll)
    logic                 dl_active;     // alias of dl_up (TL readiness)
    logic                 tx_gate_ready; // fc_init_done; TLP TX may use av
    logic                 ph_ok;         // >=1 hdr credit (or inf)
    logic                 pd_ok;
    logic                 nph_ok;
    logic                 npd_ok;
    logic                 cplh_ok;
    logic                 cpld_ok;
  } rivet_dll_tl_fc_sb_t;

  // TL <-> DLL TLP stream (internal; not user AXI-ST). Byte-granular keep.
  localparam int unsigned RIVET_TL_DLL_DATA_W  = 64;
  localparam int unsigned RIVET_TL_DLL_KEEP_W  = RIVET_TL_DLL_DATA_W / 8;

  // PG213 cfg_fc_sel (UltraScale+ Table 32 subset we implement).
  localparam logic [2:0] RIVET_CFG_FC_SEL_RX_AVAIL  = 3'b000;
  localparam logic [2:0] RIVET_CFG_FC_SEL_RX_CONS   = 3'b010;
  localparam logic [2:0] RIVET_CFG_FC_SEL_TX_AVAIL  = 3'b100;
  localparam logic [2:0] RIVET_CFG_FC_SEL_TX_LIMIT  = 3'b101;
  localparam logic [2:0] RIVET_CFG_FC_SEL_TX_CONS   = 3'b110;

  // PG213: infinite TX credits available → 8'h80 / 12'h800 on cfg_fc_*.
  localparam logic [7:0]  RIVET_CFG_FC_HDR_INF_TX_AV = 8'h80;
  localparam logic [11:0] RIVET_CFG_FC_DATA_INF_TX_AV = 12'h800;

  function automatic logic [7:0] rivet_fc_hdr_avail(
      input logic [7:0] cl, input logic [7:0] cc, input logic inf);
    return inf ? 8'hFF : (cl - cc);
  endfunction

  function automatic logic [11:0] rivet_fc_data_avail(
      input logic [11:0] cl, input logic [11:0] cc, input logic inf);
    return inf ? 12'hFFF : (cl - cc);
  endfunction

  function automatic bit rivet_fc_hdr_ok(
      input logic [7:0] cl, input logic [7:0] cc, input logic inf,
      input logic [7:0] need);
    if (inf) return 1'b1;
    return (cl - cc) >= need;
  endfunction

  function automatic bit rivet_fc_data_ok(
      input logic [11:0] cl, input logic [11:0] cc, input logic inf,
      input logic [11:0] need);
    if (inf) return 1'b1;
    return (cl - cc) >= need;
  endfunction

  // pcie_tfc_* scale: 0..14 exact, 15 = 15 or more (PG213).
  function automatic logic [3:0] rivet_fc_tfc_scale(input logic [11:0] avail, input logic inf);
    if (inf) return 4'hF;
    if (avail >= 12'd15) return 4'hF;
    return avail[3:0];
  endfunction


  function automatic logic [7:0] rivet_dllp_fc_type_byte(
      input rivet_dllp_fc_kind_e kind,
      input logic [2:0] vc);
    return {kind, 1'b0, vc};
  endfunction

  // Soft request into dllp_tx (before CRC).
  typedef struct packed {
    rivet_dllp_kind_e     kind;
    rivet_dllp_fc_kind_e  fc_kind;
    logic [2:0]           vc;
    logic [7:0]           hdr_fc;
    logic [11:0]          data_fc;
    logic [11:0]          ack_seq;
  } rivet_dllp_req_t;

  // Decoded DLLP from dllp_rx (after CRC check).
  typedef struct packed {
    rivet_dllp_kind_e     kind;
    rivet_dllp_fc_kind_e  fc_kind;
    logic [2:0]           vc;
    logic [7:0]           hdr_fc;
    logic [11:0]          data_fc;
    logic [11:0]          ack_seq;
    logic                 crc_ok;
  } rivet_dllp_dec_t;

  // DLL TLP framing sizes (seq + LCRC around TL payload).
  localparam int unsigned RIVET_TLP_SEQ_BYTES  = 2;
  localparam int unsigned RIVET_TLP_LCRC_BYTES = 4;
  // One framed TLP: seq + header + payload + LCRC.
  // 4096-byte Max Payload, 16-byte header, 2-byte seq, 4-byte LCRC = 4118,
  // rounded up to a multiple of 8. One RX frame stops at this size.
  localparam int unsigned RIVET_TLP_SLOT_BYTES    = 4128;
  localparam int unsigned RIVET_MAC_TLP_BUF_BYTES = 4128;

  // Type 0 config space (PF0 Gen2 EP)
  localparam int unsigned RIVET_CFG_DW_N = 1024; // 4 KiB
  localparam logic [15:0] RIVET_CFG_VENDOR_ID = 16'h10EE;
  localparam logic [15:0] RIVET_CFG_DEVICE_ID = 16'hA5E0;
  localparam logic [15:0] RIVET_CFG_CLASS_REV = 16'h0000;
  localparam logic [7:0]  RIVET_CFG_REV_ID    = 8'h01;
  localparam logic [23:0] RIVET_CFG_CLASS     = 24'h120000;
  localparam logic [15:0] RIVET_CFG_SUBSYS_VEN = 16'h10EE;
  localparam logic [15:0] RIVET_CFG_SUBSYS_ID  = 16'hA5E0;
  localparam logic [31:0] RIVET_CFG_BAR0_MASK = 32'hFFFF_0000; // 64 KiB MMIO
  localparam logic [31:0] RIVET_CFG_BAR1_MASK = 32'h0000_0000;
  localparam logic [31:0] RIVET_CFG_BAR2_MASK = 32'h0000_0000;
  localparam logic [31:0] RIVET_CFG_BAR3_MASK = 32'h0000_0000;
  localparam logic [31:0] RIVET_CFG_BAR4_MASK = 32'h0000_0000;
  localparam logic [31:0] RIVET_CFG_BAR5_MASK = 32'h0000_0000;
  localparam logic [31:0] RIVET_CFG_ROM_MASK  = 32'h0000_0000;
  // Cap chain: PM @0x40 → MSI @0x50 → PCIe @0x70
  localparam logic [7:0]  RIVET_CFG_CAP_PTR   = 8'h40;
  localparam logic [7:0]  RIVET_CFG_PM_OFF    = 8'h40;
  localparam logic [7:0]  RIVET_CFG_MSI_OFF   = 8'h50;
  localparam logic [7:0]  RIVET_CFG_PCIE_OFF  = 8'h70;
  // Device Capabilities Max_Payload_Size Supported: 1024 B, what the 64
  // posted data credits advertised hold (2.6.1).
  localparam logic [2:0]  RIVET_CFG_CMPS      = 3'b011;
  localparam logic [3:0]  RIVET_CFG_LINK_SPEED_CAP = 4'h2; // Gen2 capable
  localparam logic [5:0]  RIVET_CFG_LINK_WIDTH_CAP = 6'h4; // x4

  // PG213 CQ tuser (64/128/256-bit IF):
  // [3:0] first_be, [7:4] last_be, [39:8] byte_en,
  // [40] sop, [41] discontinue, [42] tph_present, [44:43] tph_type,
  // [45] tph_indirect_tag_en, [55:46] tph_st_tag[9:0], [87:56] parity.
  localparam int unsigned RIVET_AXI_CQ_USER_W = 88;
  localparam int unsigned RIVET_AXI_CC_USER_W = 33;
  localparam int unsigned RIVET_AXI_RQ_USER_W = 85;
  // Rivet extension on RQ tuser. Set with tlast when bytes 16..31 of that
  // beat are the next TLP descriptor and bytes 0..15 finish the current one.
  // Bits [15:8] stay free for the PG213 address offset.
  localparam int unsigned RIVET_RQ_TUSER_NEXT_SOP = 80;
  localparam int unsigned RIVET_AXI_RC_USER_W = 75;

  // CQ request type in descriptor DW2[14:11]
  localparam logic [3:0] RIVET_CQ_REQ_MEMRD = 4'b0000;
  localparam logic [3:0] RIVET_CQ_REQ_MEMWR = 4'b0001;
  localparam logic [3:0] RIVET_CQ_REQ_IOWR  = 4'b0011;
  localparam logic [3:0] RIVET_CQ_REQ_IORD  = 4'b0010;
  localparam logic [3:0] RIVET_CQ_REQ_MSG   = 4'b1010;

  // CQ descriptor (PG213, 4 DW): DW0-1 address with AT in [1:0]; DW2 [10:0]
  // Dword Count, [14:11] Req Type, [31:16] Requester ID; DW3 [7:0] Tag,
  // [15:8] Target Function, [18:16] BAR ID, [24:19] BAR Aperture.
  // CC and RC descriptors: see rivet_cc_hdr and rivet_rc_desc.

  function automatic logic [87:0] rivet_cq_tuser_pack(
      input logic [3:0]  first_be,
      input logic [3:0]  last_be,
      input logic [31:0] byte_en,
      input logic        sop,
      input logic        discontinue);
    return {32'h0, 10'h0, 1'b0, 2'b00, 1'b0, discontinue, sop, byte_en, last_be, first_be};
  endfunction

  function automatic logic [3:0] rivet_cq_tuser_first_be(input logic [87:0] u);
    return u[3:0];
  endfunction
  function automatic logic [3:0] rivet_cq_tuser_last_be(input logic [87:0] u);
    return u[7:4];
  endfunction

  // Byte Count of the first Completion to a Memory Read of len DW (0 is 1024)
  // with byte enables fbe and lbe (PCIe Base 2.2.9). A count of 4096 is 0,
  // as the 12-bit field carries it. A 1-DW read counts from the lowest to
  // the highest enabled byte; with no byte enabled it is 1.
  function automatic logic [11:0] rivet_be_byte_count(input logic [9:0] len,
                                                       input logic [3:0] fbe,
                                                       input logic [3:0] lbe);
    logic [12:0] n;
    if (len == 10'd1) begin
      if (fbe == 4'b0000)     return 12'd1;
      if (fbe[3] && fbe[0])   return 12'd4;
      if ((fbe[3] && fbe[1]) || (fbe[2] && fbe[0])) return 12'd3;
      if ((fbe[3] && fbe[2]) || (fbe[2] && fbe[1]) || (fbe[1] && fbe[0])) return 12'd2;
      return 12'd1;
    end
    n = (len == 10'd0) ? 13'd4096 : {1'b0, len, 2'b00};
    n = n - (fbe[0] ? 13'd0 : fbe[1] ? 13'd1 : fbe[2] ? 13'd2 : 13'd3);
    n = n - (lbe[3] ? 13'd0 : lbe[2] ? 13'd1 : lbe[1] ? 13'd2 : 13'd3);
    return n[11:0];
  endfunction

  // Lower Address of that Completion: the byte address of the first enabled
  // byte, or the DW address with no byte enabled.
  function automatic logic [6:0] rivet_be_lower_addr(input logic [6:0] dw_addr,
                                                      input logic [3:0] fbe);
    logic [1:0] lo;
    lo = fbe[0] ? 2'd0 : fbe[1] ? 2'd1 : fbe[2] ? 2'd2 : fbe[3] ? 2'd3 : 2'd0;
    return {dw_addr[6:2], lo};
  endfunction
  function automatic logic rivet_cq_tuser_sop(input logic [87:0] u);
    return u[40];
  endfunction

  // CC tuser: [0] discontinue, [32:1] parity
  function automatic logic [32:0] rivet_cc_tuser_pack(input logic discontinue);
    return {32'h0, discontinue};
  endfunction

  // TLP Fmt/Type in header byte 0: {Fmt[2:0], Type[4:0]}.
  localparam logic [4:0] RIVET_TLP_TYPE_MEM = 5'b00000;
  localparam logic [4:0] RIVET_TLP_TYPE_IO  = 5'b00010;
  localparam logic [4:0] RIVET_TLP_TYPE_CFG = 5'b00100;
  localparam logic [4:0] RIVET_TLP_TYPE_MSG = 5'b10000;
  localparam logic [4:0] RIVET_TLP_TYPE_CPL = 5'b01010;
  localparam logic [7:0] RIVET_TLP_B0_MEMRD32 = 8'h00;
  localparam logic [7:0] RIVET_TLP_B0_MEMRD64 = 8'h20;
  localparam logic [7:0] RIVET_TLP_B0_MEMWR32 = 8'h40;
  localparam logic [7:0] RIVET_TLP_B0_MEMWR64 = 8'h60;
  localparam logic [7:0] RIVET_TLP_B0_IORD    = 8'h02;
  localparam logic [7:0] RIVET_TLP_B0_IOWR    = 8'h42;
  localparam logic [7:0] RIVET_TLP_B0_MRDLK32 = 8'h01; // locked read (UR at an Endpoint)
  localparam logic [7:0] RIVET_TLP_B0_MRDLK64 = 8'h21;
  localparam logic [7:0] RIVET_TLP_B0_MSG     = 8'h30; // Msg (no data), routed for B4
  localparam logic [7:0] RIVET_TLP_B0_MSGD    = 8'h70;
  localparam logic [7:0] RIVET_TLP_B0_CFGRD0  = 8'h04;
  localparam logic [7:0] RIVET_TLP_B0_CFGWR0  = 8'h44;
  localparam logic [7:0] RIVET_TLP_B0_CFGRD1  = 8'h05;
  localparam logic [7:0] RIVET_TLP_B0_CFGWR1  = 8'h45;
  // PG213 RQ descriptor DW2[14:11]. Distinct from the CQ req-type names.
  localparam logic [3:0] RIVET_RQ_REQ_CFGRD0 = 4'b1000;
  localparam logic [3:0] RIVET_RQ_REQ_CFGRD1 = 4'b1001;
  localparam logic [3:0] RIVET_RQ_REQ_CFGWR0 = 4'b1010;
  localparam logic [3:0] RIVET_RQ_REQ_CFGWR1 = 4'b1011;
  localparam logic [7:0] RIVET_TLP_B0_CPL     = 8'h0A;
  localparam logic [7:0] RIVET_TLP_B0_CPLD    = 8'h4A;

  // ---- PG213 completion descriptors (dword-aligned) ----
  // A Cpl/CplD wire header is three DW; byte 0 of the TLP is in bits [7:0].
  // Byte 1 = {R, TC[2:0], R, Attr[2], R, TH}; byte 2 = {TD, EP, Attr[1:0],
  // AT[1:0], Length[9:8]}; bytes 4-5 Completer ID; byte 6 = {Status[2:0],
  // BCM, Byte Count[11:8]}; byte 7 Byte Count[7:0]; bytes 8-9 Requester ID;
  // byte 10 Tag; byte 11 = {R, Lower Address[6:0]}. IDs are {bus, devfn}.
  //
  // The descriptors are three DW too and the payload follows in DW3, so on
  // the user side the payload sits where it sits on the wire.

  // The function's ID before its first Type 0 CfgWr: bus 0, device 0, and
  // function 0 (PCIe Base 2.2.6.2). rivet_tl_cfg then captures bus and device.
  localparam logic [15:0] RIVET_OWN_ID = 16'h0000;

  // Requester Completion descriptor (PG213 Table "RC descriptor"):
  // DW0: [11:0] Lower Address, [15:12] Error Code, [28:16] Byte Count,
  //      [29] Locked Read Completion, [30] Request Completed.
  // DW1: [10:0] Dword Count, [13:11] Status, [14] Poisoned, [31:16] Requester ID.
  // DW2: [7:0] Tag, [23:8] Completer ID, [27:25] TC, [30:28] Attr.
  function automatic logic [95:0] rivet_rc_desc(input logic [95:0] h);
    logic [7:0]  b [12];
    logic        with_data, ep, done;
    logic [9:0]  len10;
    logic [10:0] dwc;
    logic [11:0] bc12;
    logic [12:0] bc13;
    logic [2:0]  status;
    logic [3:0]  err;
    logic [31:0] dw0, dw1, dw2;
    for (int unsigned i = 0; i < 12; i++) b[i] = h[8*i +: 8];
    with_data = b[0][6];
    ep        = b[2][6];
    len10     = {b[2][1:0], b[3]};
    dwc       = !with_data ? 11'd0 : ((len10 == 10'd0) ? 11'd1024 : {1'b0, len10});
    status    = b[6][7:5];
    bc12      = {b[6][3:0], b[7]};
    bc13      = (bc12 == 12'd0) ? 13'd4096 : {1'b0, bc12};
    err       = ep ? 4'b0001 : ((status != 3'b000) ? 4'b0010 : 4'b0000);
    // The last completion of a read carries every byte still owed.
    done      = !with_data || ((14'(bc13) + 14'(b[11][1:0])) <= {1'b0, dwc, 2'b00});
    dw0 = {1'b0, done, 1'b0, bc13, err, 5'b0, b[11][6:0]};
    dw1 = {b[8], b[9], 1'b0, ep, status, dwc};
    dw2 = {1'b0, b[1][2], b[2][5:4], b[1][6:4], 1'b0, b[4], b[5], b[10]};
    return {dw2, dw1, dw0};
  endfunction

  // Completer Completion descriptor (PG213 Table "CC descriptor") to the
  // wire header. A Dword Count of 0 is a completion without data.
  // DW0: [6:0] Lower Address, [9:8] AT, [28:16] Byte Count, [29] Locked Read.
  // DW1: [10:0] Dword Count, [13:11] Status, [14] Poisoned, [31:16] Requester ID.
  // DW2: [7:0] Tag, [23:8] Completer ID, [24] Completer ID Enable, [27:25] TC,
  //      [30:28] Attr, [31] Force ECRC.
  function automatic logic [95:0] rivet_cc_hdr(input logic [95:0] d,
                                               input logic [15:0] own_id);
    logic [10:0] dwc;
    logic [12:0] bc13;
    logic [2:0]  tc, attr;
    logic [15:0] rid, cid;
    logic [7:0]  b [12];
    logic [95:0] h;
    dwc  = d[42:32];
    bc13 = d[28:16];
    rid  = d[63:48];
    cid  = d[88] ? d[87:72] : own_id;
    tc   = d[91:89];
    attr = d[94:92];
    b[0]  = (dwc != 11'd0) ? RIVET_TLP_B0_CPLD : RIVET_TLP_B0_CPL;
    b[1]  = {1'b0, tc, 1'b0, attr[2], 2'b00};
    b[2]  = {1'b0, d[46], attr[1:0], 2'b00, dwc[9:8]};
    b[3]  = dwc[7:0];
    b[4]  = cid[15:8];
    b[5]  = cid[7:0];
    b[6]  = {d[45:43], 1'b0, bc13[11:8]};
    b[7]  = bc13[7:0];
    b[8]  = rid[15:8];
    b[9]  = rid[7:0];
    b[10] = d[71:64];
    b[11] = {1'b0, d[6:0]};
    for (int unsigned i = 0; i < 12; i++) h[8*i +: 8] = b[i];
    return h;
  endfunction

  typedef enum logic [1:0] {
    RIVET_FC_CLS_P   = 2'd0,
    RIVET_FC_CLS_NP  = 2'd1,
    RIVET_FC_CLS_CPL = 2'd2
  } rivet_fc_cls_e;

  function automatic logic [4:0] rivet_tlp_type5(input logic [7:0] b0);
    return b0[4:0];
  endfunction

  // A received TLP whose Fmt/Type this spec does not define (deprecated
  // TCfgRd/TCfgWr and TLP Prefixes included), or a Message other than
  // Vendor_Defined on a TC other than 0: Malformed (2.2.1, 2.2.8, 2.3).
  function automatic logic rivet_tlp_rx_malformed(input logic [7:0] b0, input logic [2:0] tc,
                                                  input logic [7:0] code);
    logic msg, defined;
    msg = ((b0[7:5] == 3'b001) || (b0[7:5] == 3'b011)) && (b0[4:3] == 2'b10);
    case (b0)
      8'h00, 8'h20, 8'h01, 8'h21, 8'h40, 8'h60, 8'h02, 8'h42,   // MRd, MRdLk, MWr, IO
      8'h04, 8'h44, 8'h05, 8'h45,                               // Configuration
      8'h0A, 8'h4A, 8'h0B, 8'h4B,                               // Completions
      8'h4C, 8'h4D, 8'h4E, 8'h6C, 8'h6D, 8'h6E:                // AtomicOps
        defined = 1'b1;
      default: defined = msg;
    endcase
    return !defined || (msg && (tc != 3'd0) && (code != 8'h7E) && (code != 8'h7F));
  endfunction

  function automatic logic rivet_tlp_has_data(input logic [7:0] b0);
    return b0[6];
  endfunction

  // PCIe Base 2.6.1: Posted is MemWr and every Message (type 10rrr, any
  // routing); Completion is Cpl/CplD/CplLk/CplDLk (type 0101x); every other
  // request is Non-Posted (reads, MRdLk, IO, Type 0/1 Cfg, AtomicOps).
  function automatic rivet_fc_cls_e rivet_tlp_fc_class(input logic [7:0] b0);
    if (b0[4:1] == RIVET_TLP_TYPE_CPL[4:1])
      return RIVET_FC_CLS_CPL;
    if (b0[4:3] == RIVET_TLP_TYPE_MSG[4:3])
      return RIVET_FC_CLS_P;
    if ((rivet_tlp_type5(b0) == RIVET_TLP_TYPE_MEM) && rivet_tlp_has_data(b0))
      return RIVET_FC_CLS_P;
    return RIVET_FC_CLS_NP;
  endfunction

  function automatic logic [11:0] rivet_tlp_data_credits(input logic [9:0] len_dw);
    // A 10-bit length of 0 is 1024 DW (4096 bytes), which is 256 data credits.
    if (len_dw == 10'd0)
      return 12'd256;
    return 12'((32'(len_dw) + 32'd3) / 32'd4);
  endfunction

  // Byte2 = {TD,EP,Attr[1:0],AT[1:0],Length[9:8]}; Byte3 = Length[7:0].
  function automatic logic [9:0] rivet_tlp_len_dw(input logic [7:0] b2, input logic [7:0] b3);
    return {b2[1:0], b3};
  endfunction

  function automatic logic [15:0] rivet_tlp_seq_bytes(input logic [11:0] seq);
    // Byte0: {Rsvd[3:0], Seq[11:8]}; Byte1: Seq[7:0]
    return {seq[7:0], 4'h0, seq[11:8]};
  endfunction

  // Serial LCRC reference for scoreboards and directed tests. Synthesis paths
  // use rivet_crc32_fold (flat XOR). This loop is data-dependent and must not
  // be called from a clocked datapath. Argument width covers REPLAY_SLOT_BYTES.
  function automatic logic [31:0] rivet_lcrc32_calc(
      input logic [8*160-1:0] bytes_le, // byte0 in [7:0]
      input int unsigned      nbytes);
    logic [31:0] crc;
    logic [7:0]  b;
    logic        din;
    logic        fb;
    int unsigned bi, bit_i;
    crc = 32'hFFFF_FFFF;
    for (bi = 0; bi < nbytes; bi++) begin
      b = bytes_le[8*bi +: 8];
      for (bit_i = 0; bit_i < 8; bit_i++) begin
        din = b[bit_i];
        fb  = crc[0] ^ din;
        crc = {1'b0, crc[31:1]};
        if (fb) crc = crc ^ 32'hEDB88320;
      end
    end
    // LSB-first remainder already matches the LCRC field — complement only.
    return ~crc;
  endfunction

  function automatic bit rivet_lanes_legal(int unsigned lanes);
    return (lanes == 1) || (lanes == 2) || (lanes == 4);
  endfunction

  // Gen1/Gen2 share the 16-bit pipe. Gen3 is 32 bits per lane. Gen4 is 64.
  // Gen5 stays rejected.
  function automatic bit rivet_pipe_width_ok(int unsigned gen, int unsigned width);
    if (gen == RIVET_GEN1 || gen == RIVET_GEN2)
      return (width == 16);
    if (gen == RIVET_GEN3)
      return (width == 32);
    if (gen == RIVET_GEN4)
      return (width == 64);
    return 0;
  endfunction

  // LTSSM timeouts in pclk cycles at the 2.5 GT/s training rate (125 MHz with a
  // 16-bit per-lane PIPE datapath). Simulation overrides these with far smaller
  // values; the numbers here are the silicon-intent defaults.
  localparam int unsigned RIVET_PCLK_GEN1_MHZ = 125;
  localparam int unsigned RIVET_T_12MS_CYC = 12 * RIVET_PCLK_GEN1_MHZ * 1000;
  localparam int unsigned RIVET_T_24MS_CYC = 24 * RIVET_PCLK_GEN1_MHZ * 1000;
  localparam int unsigned RIVET_T_48MS_CYC = 48 * RIVET_PCLK_GEN1_MHZ * 1000;
  localparam int unsigned RIVET_T_2MS_CYC  =  2 * RIVET_PCLK_GEN1_MHZ * 1000;
  localparam int unsigned RIVET_T_1MS_CYC  =  1 * RIVET_PCLK_GEN1_MHZ * 1000;

  // Width of the shared LTSSM timeout counter.
  localparam int unsigned RIVET_LTSSM_TIMER_W = 32;

  // Divide a silicon timeout down for simulation, never below one cycle.
  function automatic int unsigned rivet_scale_cyc(int unsigned cyc,
                                                  int unsigned scale);
    int unsigned s;
    int unsigned r;
    s = (scale == 0) ? 1 : scale;
    r = cyc / s;
    return (r == 0) ? 1 : r;
  endfunction

  // negotiated_width encoding in rivet_mac_dll_sb_t: raw lane count.
  function automatic logic [2:0] rivet_width_encode(int unsigned lanes);
    return lanes[2:0];
  endfunction

  // User-port width at a 4 ns clock. Gen2 x4 is 8 bytes, Gen3 x4 is 16,
  // Gen4 x4 is 32 (one pipe cycle of 8 bytes per lane).
  function automatic int unsigned rivet_axi_data_width(input int unsigned gen);
    if (gen >= RIVET_GEN4)
      return 256;
    if (gen >= RIVET_GEN3)
      return 128;
    return 64;
  endfunction

  // Default AXI-ST data width for Gen2 stub (widens with gen/lanes later).
  localparam int unsigned RIVET_AXI_DATA_WIDTH_DEFAULT = 64;
  // PG213 AXI-ST TKEEP marks valid Dwords, not bytes.
  localparam int unsigned RIVET_AXI_KEEP_WIDTH_DEFAULT = RIVET_AXI_DATA_WIDTH_DEFAULT / 32;

  // PIPE per-lane data width (bits). Gen2 default 16; US+ PHY pins up to 64.
  localparam int unsigned RIVET_PIPE_DATA_WIDTH_DEFAULT = 16;
  localparam int unsigned RIVET_PIPE_DATAK_WIDTH_PER_LANE = 2;
  localparam int unsigned RIVET_PIPE_RXSTATUS_WIDTH_PER_LANE = 3;

  // -------------------------------------------------------------------------
  // Gen2 scrambler LFSR (Base Spec §4.2.3): G(X)=X^16+X^5+X^4+X^3+1, seed FFFFh.
  // One Symbol: pad bit i ← lfsr[15-i] (D15→data bit0), then 8-bit parallel
  // advance (FFFF→E817→0328→…; scrambled 00h→FF,17,C0,14,…).
  // -------------------------------------------------------------------------
  localparam logic [15:0] RIVET_LFSR_SEED = 16'hFFFF;

  function automatic logic [23:0] rivet_lfsr_step(input logic [15:0] lfsr_in);
    logic [15:0] lfsr;
    logic [7:0]  pad;
    lfsr = lfsr_in;
    pad  = {lfsr[8],  lfsr[9],  lfsr[10], lfsr[11],
            lfsr[12], lfsr[13], lfsr[14], lfsr[15]};
    lfsr = {lfsr[7],
            lfsr[6],
            lfsr[5],
            lfsr[4]  ^ lfsr[15],
            lfsr[3]  ^ lfsr[15] ^ lfsr[14],
            lfsr[2]  ^ lfsr[15] ^ lfsr[14] ^ lfsr[13],
            lfsr[1]  ^ lfsr[14] ^ lfsr[13] ^ lfsr[12],
            lfsr[0]  ^ lfsr[13] ^ lfsr[12] ^ lfsr[11],
            lfsr[15] ^ lfsr[12] ^ lfsr[11] ^ lfsr[10],
            lfsr[14] ^ lfsr[11] ^ lfsr[10] ^ lfsr[9],
            lfsr[13] ^ lfsr[10] ^ lfsr[9]  ^ lfsr[8],
            lfsr[12] ^ lfsr[9]  ^ lfsr[8],
            lfsr[11] ^ lfsr[8],
            lfsr[10],
            lfsr[9],
            lfsr[8]};
    return {lfsr, pad};
  endfunction

  // 128b/130b scrambler (4.2.2.4): x^23 + x^21 + x^16 + x^8 + x^5 + x^2 + 1.
  // The output is D22, which also feeds the taps. One byte, bit 0 first. The
  // 2-bit sync header is not scrambled and does not advance the LFSR.
  function automatic logic [30:0] rivet_lfsr23_byte(input logic [22:0] lfsr_in);
    logic [22:0] lfsr;
    logic [7:0]  pad;
    lfsr = lfsr_in;
    for (int unsigned i = 0; i < 8; i++) begin
      pad[i] = lfsr[22];
      lfsr   = {lfsr[21:0], 1'b0} ^ (lfsr[22] ? 23'h210125 : 23'h0);
    end
    return {lfsr, pad};
  endfunction

  // Seed of each Lane, by Lane number (4.2.2.4). An EIEOS restores it.
  function automatic logic [22:0] rivet_lfsr23_seed(input int unsigned lane);
    case (lane % 8)
      0:       return 23'h1DBFBC;
      1:       return 23'h0607BB;
      2:       return 23'h1EC760;
      3:       return 23'h18C0DB;
      4:       return 23'h010F12;
      5:       return 23'h19CFC9;
      6:       return 23'h0277CE;
      default: return 23'h1BB807;
    endcase
  endfunction

  // Parallel DLLP CRC-16 and LCRC-32 folds (scripts/gen_crc_fold.py).
  // Quoted include is resolved from this file's directory. Vivado does that
  // before include_dirs, so a repo-root path does not open the header.
  `include "rivet_crc_fold.svh"

endpackage : rivet_pkg
