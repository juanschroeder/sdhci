// Copyright 2026. SPDX-License-Identifier: SHL-0.51
// Exercise software-visible Internal Clock Stable through the register interface.
`timescale 1ns/1ps
module tb_clock_control;
  sdhci_fixture #(.ClkPeriod(10ns), .ClkPreDiv(4)) fixture();
  logic [31:0] value;
  task automatic control(input logic [15:0] data);
    fixture.vip.obi.obi_write('h02c, 4'b0011, {16'b0, data}, 1);
  endtask
  task automatic status(input logic stable);
    fixture.vip.obi.obi_read('h02c, 4'b1111, value);
    assert (value[1]==stable) else $fatal(1, "Internal Clock Stable readback=%h", value);
  endtask
  initial begin
    fixture.vip.wait_for_reset();
    status(0);
    control('h0001); // Internal Clock Enable, SDCLK disabled.
    status(1);
    control('h0201); // Load a new divisor while disabled.
    status(1);      // Bus read follows the one-cycle settling/readback latency.
    control('h0205);
    repeat (10) fixture.vip.wait_for_sdclk();
    control('h0001); // Disable and load fastest board divider.
    status(1);
    control('h0005);
    repeat (10) fixture.vip.wait_for_sdclk();
    control('h0000);
    status(0);
    fixture.vip.obi.obi_write('h02c, 4'b1000, 32'h01000000, 1);
    repeat (5) fixture.vip.wait_for_clk();
    status(0);
    control('h0001);
    status(1);
    $display("CLOCK CONTROL REGISTER PASS");
    $finish;
  end
  initial begin #1ms; $fatal(1, "clock control watchdog"); end
endmodule
