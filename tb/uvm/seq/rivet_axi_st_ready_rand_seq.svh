// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Random tready on CQ or RC: runs of ready and not-ready, each 1 to max_run
// cycles long and equally likely, so tready is low about half the time and
// never low for more than max_run cycles in a row.

class rivet_axi_st_ready_rand_seq extends uvm_sequence #(rivet_axi_st_item);
  `uvm_object_utils(rivet_axi_st_ready_rand_seq)

  int unsigned cycles  = 20;
  int unsigned max_run = 64;

  function new(string name = "rivet_axi_st_ready_rand_seq");
    super.new(name);
  endfunction

  task body();
    rivet_axi_st_item item;
    int unsigned run_left;
    bit          ready;
    run_left = 0;
    ready    = 1'b1;
    repeat (cycles) begin
      if (run_left == 0) begin
        ready    = $urandom_range(1, 0);
        run_left = $urandom_range(max_run, 1);
      end
      run_left--;
      item = rivet_axi_st_item::type_id::create("rdy");
      start_item(item);
      item.set_idle();
      item.tready = ready ? 4'hF : 4'h0;
      finish_item(item);
    end
  endtask
endclass : rivet_axi_st_ready_rand_seq
