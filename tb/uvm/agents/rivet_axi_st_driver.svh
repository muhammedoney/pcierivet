// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// is_master=1: app->core (CC/RQ). is_master=0: core->app (CQ/RC), drive tready.

class rivet_axi_st_driver extends uvm_driver #(rivet_axi_st_item);
  `uvm_component_utils(rivet_axi_st_driver)

  rivet_axi_st_vif vif;
  bit              is_master;
  string           channel_name;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    is_master    = 0;
    channel_name = "cq";
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(rivet_axi_st_vif)::get(this, "", "vif", vif))
      `uvm_fatal(get_type_name(), "rivet_axi_st_vif not set")
    void'(uvm_config_db#(bit)::get(this, "", "is_master", is_master));
    void'(uvm_config_db#(string)::get(this, "", "channel_name", channel_name));
  endfunction

  task run_phase(uvm_phase phase);
    rivet_axi_st_item req;
    drive_reset_idle();
    wait (vif.aresetn === 1'b1);
    forever begin
      seq_item_port.get_next_item(req);
      drive_item(req);
      seq_item_port.item_done();
    end
  endtask

  task drive_reset_idle();
    if (is_master) begin
      vif.tdata  <= '0;
      vif.tkeep  <= '0;
      vif.tlast  <= 1'b0;
      vif.tvalid <= 1'b0;
      vif.tuser  <= '0;
    end else begin
      vif.tready <= 4'hF;
    end
  endtask

  // The user logic is reset with the core (PERST#): a packet in flight is
  // dropped, the port goes idle, and the item ends when reset is released.
  task abort_on_reset();
    drive_reset_idle();
    wait (vif.aresetn === 1'b1);
  endtask

  task drive_item(rivet_axi_st_item req);
    if (is_master && req.use_burst) begin
      int unsigned i;
      if (req.burst_data.size() == 0)
        return;
      if (vif.aresetn !== 1'b1) begin abort_on_reset(); return; end
      @(posedge vif.aclk);
      vif.tdata  <= $bits(vif.tdata)'(req.burst_data[0]);
      vif.tkeep  <= $bits(vif.tkeep)'(req.burst_keep[0]);
      vif.tlast  <= req.burst_last[0];
      vif.tuser  <= (req.burst_user_q.size() > 0) ? req.burst_user_q[0] : req.burst_user;
      vif.tvalid <= 1'b1;
      for (i = 1; i < req.burst_data.size(); i++) begin
        int unsigned guard;
        guard = 0;
        do begin
          @(posedge vif.aclk);
          guard++;
          if (vif.aresetn !== 1'b1) begin abort_on_reset(); return; end
          if (guard > 100_000)
            `uvm_fatal(get_type_name(),
              $sformatf("RQ burst beat %0d waited 100000 cycles", i))
        end while ((vif.tready & 4'hF) == 4'h0);
        // Same edge that accepts the previous beat. NBA publishes the next one.
        vif.tdata <= $bits(vif.tdata)'(req.burst_data[i]);
        vif.tkeep <= $bits(vif.tkeep)'(req.burst_keep[i]);
        vif.tlast <= req.burst_last[i];
        vif.tuser <= (req.burst_user_q.size() > i) ? req.burst_user_q[i] : req.burst_user;
      end
      do begin
        @(posedge vif.aclk);
        if (vif.aresetn !== 1'b1) begin abort_on_reset(); return; end
      end while ((vif.tready & 4'hF) == 4'h0);
      vif.tvalid <= 1'b0;
      vif.tlast  <= 1'b0;
    end else if (is_master) begin
      @(posedge vif.aclk);
      vif.tdata  <= $bits(vif.tdata)'(req.tdata);
      vif.tkeep  <= $bits(vif.tkeep)'(req.tkeep);
      vif.tlast  <= req.tlast;
      vif.tvalid <= req.tvalid;
      vif.tuser  <= req.tuser;
      if (req.tvalid) begin
        forever begin
          @(posedge vif.aclk);
          if (vif.aresetn !== 1'b1) begin abort_on_reset(); return; end
          if ((vif.tready & 4'hF) != 4'h0)
            break;
        end
        // Drop valid after accept so the beat is not re-sampled every cycle.
        vif.tvalid <= 1'b0;
        vif.tlast  <= 1'b0;
      end
    end else begin
      @(posedge vif.aclk);
      vif.tready <= req.tready;
    end
  endtask
endclass : rivet_axi_st_driver
