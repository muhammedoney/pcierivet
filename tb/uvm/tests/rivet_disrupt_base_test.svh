// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Base for the link-disruption tests (rivet_disrupt_vseq). Subclasses pick
// the disruption in configure(). Every MemWr the partner accepted must be
// whole: Length matches the bytes and DW d is 0xA500_0000 + d.

class rivet_disrupt_base_test extends rivet_base_test;
  `uvm_component_utils(rivet_disrupt_base_test)

  rivet_disrupt_vseq::disrupt_e kind = rivet_disrupt_vseq::DISRUPT_RECOVERY;
  rivet_disrupt_vseq vseq;

  // Tags of the whole MemWr the partner accepted, in arrival order.
  bit [7:0] wr_tags[$];

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  virtual function void configure();
  endfunction

  function void build_phase(uvm_phase phase);
    lanes = 4;
    gen   = 2;
    uvm_config_db#(int unsigned)::set(null, "*", "peer_skp_interval", 1180);
    configure();
    uvm_config_db#(int unsigned)::set(this, "*", "lanes", lanes);
    uvm_config_db#(int unsigned)::set(this, "*", "gen", gen);
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.pipe_agent", "is_active", UVM_PASSIVE);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "ltssm_peer_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "dllp_fc_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "speed_change_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "hot_reset_enable",
                               kind == rivet_disrupt_vseq::DISRUPT_HOT_RESET);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "disable_link_enable",
                               kind == rivet_disrupt_vseq::DISRUPT_DISABLE);
    uvm_config_db#(bit)::set(this, "env.dllp_mon", "dllp_mon_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "ltssm_l0_mode", 1'b1);
    super.build_phase(phase);
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vseq = rivet_disrupt_vseq::type_id::create("disrupt_vseq");
    vseq.kind = kind;
    vseq.start(env.vsqr);
    phase.drop_objection(this);
  endtask

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (!vseq.disrupted)
      `uvm_error(get_type_name(), "The disruption did not happen")
    foreach (env.ltssm_peer.rx_tlps[k]) begin
      rivet_pipe_ltssm_peer::tlp_bytes_t t;
      int unsigned dw;
      bit whole;
      t = env.ltssm_peer.rx_tlps[k];
      if ((t.size() < 12) || (t[0] != 8'h40)) continue;
      dw = {t[2][1:0], t[3]};
      if (dw == 0) dw = 1024;
      whole = (t.size() == 12 + 4 * dw);
      for (int unsigned d = 0; whole && (d < dw); d++)
        if ({t[12 + 4*d + 3], t[12 + 4*d + 2], t[12 + 4*d + 1], t[12 + 4*d]} !== 32'hA500_0000 + d)
          whole = 1'b0;
      if (!whole)
        `uvm_error(get_type_name(), $sformatf("MemWr %0d (tag 0x%02h, %0d DW, %0d bytes) is not intact",
                   k, t[6], dw, t.size()))
      else
        wr_tags.push_back(t[6]);
    end
    check_disrupt();
  endfunction

  // Times tag g appears among the whole MemWr.
  function int unsigned n_tag(bit [7:0] g);
    int unsigned n;
    n = 0;
    foreach (wr_tags[i]) if (wr_tags[i] == g) n++;
    return n;
  endfunction

  // The new MemWr after L0 (tag 0x50) arrived once, and DW0 and Command read
  // as after a reset.
  function void check_after_reset();
    if (!vseq.after_ok || (n_tag(8'h50) != 1))
      `uvm_error(get_type_name(), $sformatf("MemWr after L0: reached=%0b, seen %0d times",
                 vseq.after_ok, n_tag(8'h50)))
    if (vseq.id_after !== 32'hA5E0_10EE)
      `uvm_error(get_type_name(), $sformatf("DW0 0x%08h after the reset, expected 0xA5E0_10EE", vseq.id_after))
    if (vseq.cmd_after[15:0] !== 16'h0000)
      `uvm_error(get_type_name(), $sformatf("Command 0x%04h after the reset, expected 0x0000", vseq.cmd_after[15:0]))
  endfunction

  virtual function void check_disrupt();
  endfunction
endclass : rivet_disrupt_base_test

// PERST# for 2 us while the RQ is in the middle of a 64-DW MemWr.
class smoke_perst_traffic_gen2_x4 extends rivet_disrupt_base_test;
  `uvm_component_utils(smoke_perst_traffic_gen2_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
  function void configure();
    kind = rivet_disrupt_vseq::DISRUPT_PERST;
  endfunction
  function void check_disrupt();
    check_after_reset();
  endfunction
endclass : smoke_perst_traffic_gen2_x4

// Recovery during an 8-TLP MemWr burst: each TLP once, in order.
class smoke_recovery_traffic_gen2_x4 extends rivet_disrupt_base_test;
  `uvm_component_utils(smoke_recovery_traffic_gen2_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
  function void configure();
    kind = rivet_disrupt_vseq::DISRUPT_RECOVERY;
  endfunction
  function void check_disrupt();
    bit [7:0] exp_tags[$];
    for (int unsigned i = 0; i < vseq.burst_pkts; i++) exp_tags.push_back(8'h40 + 8'(i));
    if (wr_tags != exp_tags) begin
      string s;
      s = "";
      foreach (wr_tags[i]) s = {s, $sformatf(" %02h", wr_tags[i])};
      `uvm_error(get_type_name(), $sformatf("MemWr tags across Recovery:%s; expected 40..%02h once each, in order",
                 s, 8'h40 + 8'(vseq.burst_pkts - 1)))
    end
  endfunction
endclass : smoke_recovery_traffic_gen2_x4

// Hot Reset during an 8-TLP MemWr burst. TLPs in flight may be lost; the
// link retrains and the function works again once re-enabled.
class smoke_hot_reset_traffic_gen2_x4 extends rivet_disrupt_base_test;
  `uvm_component_utils(smoke_hot_reset_traffic_gen2_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
  function void configure();
    kind = rivet_disrupt_vseq::DISRUPT_HOT_RESET;
  endfunction
  // A request the user gave before the reset must not reach the partner
  // after it: the function was reset and its Bus Master Enable cleared.
  function void check_disrupt();
    check_after_reset();
    for (int unsigned k = vseq.n_rx_at_reset; k < env.ltssm_peer.rx_tlps.size(); k++) begin
      rivet_pipe_ltssm_peer::tlp_bytes_t t;
      t = env.ltssm_peer.rx_tlps[k];
      if ((t.size() >= 12) && (t[0] == 8'h40) && (t[6] != 8'h50))
        `uvm_error(get_type_name(), $sformatf("MemWr tag 0x%02h from before the reset reached the partner after it", t[6]))
    end
  endfunction
endclass : smoke_hot_reset_traffic_gen2_x4

// Link Disable during an 8-TLP MemWr burst, then the partner enables the link
// again. DL_Down resets the function, so the checks are those of Hot Reset.
class smoke_disabled_traffic_gen2_x4 extends smoke_hot_reset_traffic_gen2_x4;
  `uvm_component_utils(smoke_disabled_traffic_gen2_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
  function void configure();
    kind = rivet_disrupt_vseq::DISRUPT_DISABLE;
  endfunction
endclass : smoke_disabled_traffic_gen2_x4
