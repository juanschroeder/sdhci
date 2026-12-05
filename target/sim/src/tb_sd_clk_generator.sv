// Copyright 2026. SPDX-License-Identifier: SHL-0.51
// Every divider-generated SDCLK edge must be reported exactly once.
`include "defines.svh"
`timescale 1ns/1ps
module tb_sd_clk_generator #(
  parameter int unsigned PreDiv = 2
);
  logic clk = 0;
  always #5 clk = !clk;
  logic rst_n = 0, clear = 0, pause = 0;
  sdhci_reg_pkg::sdhci_reg2hw_t regs = '0;
  logic sd, ep, en, div1;
  `writable_reg_t() stable;
  sd_clk_generator #(.ClkPreDiv(PreDiv)) dut (
    .clk_i(clk), .rst_ni(rst_n), .clear_i(clear), .reg2hw_i(regs),
    .pause_sd_clk_i(pause), .sd_clk_o(sd), .clk_en_p_o(ep),
    .clk_en_n_o(en), .div_1_o(div1), .sd_clk_stable_o(stable));

  int unsigned half_period, left;
  logic expected_sd, previous_sd;
  int unsigned seed = 32'h51dc10c;
  int edges = 0;

  task automatic step(input logic stop);
    @(negedge clk); #1;
    pause = stop;
    previous_sd = expected_sd;
    @(posedge clk); #1;
    if (!stop) begin
      if (left == 0) begin
        expected_sd = !expected_sd;
        left = half_period - 1;
      end else left--;
    end
    assert(sd == expected_sd) else $fatal(1,"incorrect pad phase prediv=%0d",PreDiv);
    assert(ep == (!previous_sd && expected_sd)) else $fatal(1,"lost/extra rising event");
    assert(en == (previous_sd && !expected_sd)) else $fatal(1,"lost/extra falling event");
    assert(!div1) else $fatal(1,"divide by one unsupported");
    edges += int'(ep) + int'(en);
  endtask

  // Check lifecycle events separately from divider-generated protocol edges.
  task automatic tick;
    @(posedge clk); #1;
  endtask

  task automatic lifecycle;
    int unsigned fastest_half_period;
    logic last_sd;
    fastest_half_period = (PreDiv + 1) / 2;
    if (fastest_half_period == 0) fastest_half_period = 1;
    @(negedge clk); #1;
    regs.clock_control.sd_clock_enable.q = 0;
    regs.clock_control.internal_clock_enable.q = 0;
    clear = 1;
    tick();
    assert(sd && !ep && !en && !stable.d && stable.de)
      else $fatal(1,"clear must discard events and stable status");
    @(negedge clk); #1; clear = 0;
    tick();
    assert(!stable.d) else $fatal(1,"internal clock disabled");
    @(negedge clk); #1;
    regs.clock_control.internal_clock_enable.q = 1;
    tick();
    assert(stable.d) else $fatal(1,"divider must settle without SDCLK running");
    // Change the divider while disabled: one settling cycle, then stable.
    @(negedge clk); #1;
    regs.clock_control.sdclk_frequency_select.q = 8'h02;
    tick();
    assert(!stable.d && sd && !ep && !en) else $fatal(1,"divider loading");
    tick();
    assert(stable.d && sd && !ep && !en) else $fatal(1,"divider loaded");
    @(negedge clk); #1;
    regs.clock_control.sdclk_frequency_select.q = 0;
    repeat(3) tick();
    @(negedge clk); #1;
    regs.clock_control.sd_clock_enable.q = 1;
    do tick(); while(sd);
    assert(en && !ep) else $fatal(1,"first edge must be falling");
    // A real falling edge has occurred. New pause/disable inputs cannot
    // retract its event before consumers sample it on the next system edge.
    @(negedge clk); #1;
    pause = 1;
    regs.clock_control.sd_clock_enable.q = 0;
    assert(en && !ep) else $fatal(1,"pending falling edge was cancelled");
    tick();
    assert(sd && !ep && !en) else $fatal(1,"disable must not generate a rising event");
    repeat(3) begin
      tick();
      assert(sd && !ep && !en && stable.d) else $fatal(1,"disabled idle");
    end
    @(negedge clk); #1;
    regs.clock_control.sd_clock_enable.q = 1;
    repeat(3) begin
      tick();
      assert(sd && !ep && !en) else $fatal(1,"re-enable while paused");
    end
    @(negedge clk); #1; pause = 0;
    for (int cycle = 1; cycle <= fastest_half_period; cycle++) begin
      tick();
      assert(sd == (cycle < fastest_half_period) && !ep &&
             en == (cycle == fastest_half_period))
        else $fatal(1,"re-enable must start with a complete high half period");
    end
    // Reprogramming while enabled is ignored; the running period is unchanged.
    @(negedge clk); #1;
    regs.clock_control.sdclk_frequency_select.q = 8'h08;
    for (int cycle = 1; cycle <= 2*fastest_half_period; cycle++) begin
      last_sd = sd;
      tick();
      assert(stable.d && sd == ((cycle / fastest_half_period) % 2 == 1) &&
             ep == (!last_sd && sd) && en == (last_sd && !sd))
        else $fatal(1,"divider writes while enabled must be ignored");
    end
    // Reset from an active low clock: no synthetic protocol event or stale status.
    do tick(); while(sd);
    @(negedge clk); #1; rst_n = 0;
    #1;
    assert(sd && !ep && !en && !stable.d) else $fatal(1,"reset from low");
    regs = '0;
    @(negedge clk); #1; rst_n = 1;
    repeat(3) tick();
    assert(sd && !ep && !en && !stable.d) else $fatal(1,"reset recovery");
  endtask

  initial begin
    repeat(4) @(negedge clk);
    rst_n = 1;
    regs.clock_control.internal_clock_enable.q = 1;
    for (int sel = 0; sel <= 8; sel++) begin
      @(negedge clk); #1;
      regs.clock_control.sd_clock_enable.q = 0;
      regs.clock_control.sdclk_frequency_select.q = (sel == 0) ? 0 : 8'(1 << (sel-1));
      pause = 0;
      repeat(80) @(negedge clk);
      #1;
      half_period = (PreDiv * (1 << sel) + 1) / 2;
      if (half_period == 0) half_period = 1;
      left = half_period - 1;
      expected_sd = 1;
      regs.clock_control.sd_clock_enable.q = 1;
      // Account for the first active cycle before step's next negedge.
      @(posedge clk); #1;
      if (left == 0) begin expected_sd = 0; left = half_period-1; end
      else left--;
      // All phases, including immediately before/after an edge, at every divider.
      repeat(half_period * 12 + 50) begin
        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5;
        step(seed[2:0] == 0);
      end
      step(1);
      repeat(5) step(1);
      step(0);
      // Full-controller reset may arrive with a paused clock.
      @(negedge clk); #1; clear = 1;
      @(posedge clk); #1;
      assert(sd && !ep && !en) else $fatal(1,"clear must restore idle clock");
      @(negedge clk); #1; clear = 0;
    end
    lifecycle();
    $display("SD CLOCK PASS prediv=%0d edges=%0d",PreDiv,edges);
    $finish;
  end
endmodule
