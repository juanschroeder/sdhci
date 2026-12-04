// Copyright 2025 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51

// Authors:
// - Anton Buchner <abuchner@student.ethz.ch>
// - Micha Wehrli <miwehrli@student.ethz.ch>

`include "common_cells/registers.svh"
`include "defines.svh"

module sd_clk_generator #(
  parameter int unsigned ClkPreDiv = 2,
  parameter bit          InsertRegClkBuf = 1'b0
)(
  input  logic clk_i,
  input  logic rst_ni,
  input  logic clear_i,

  input  sdhci_reg_pkg::sdhci_reg2hw_t reg2hw_i,

  input  logic pause_sd_clk_i,
  output logic sd_clk_o,

  output logic clk_en_p_o, // one clk_i cycle for a divider-generated rising edge
  output logic clk_en_n_o, // one clk_i cycle for a divider-generated falling edge

  output logic div_1_o,   // always low; hardware enforces a minimum divide-by-2 SD clock

  output `writable_reg_t() sd_clk_stable_o
);
  localparam int unsigned DivWidth = 16;
  localparam logic [DivWidth-1:0] MinDiv = {{(DivWidth-2){1'b0}}, 2'b10};

  if (ClkPreDiv == 0) begin : gen_invalid_prediv
    $error("ClkPreDiv must be at least 1");
  end

  function automatic logic freq_sel_valid(input logic [7:0] freq_sel);
    unique case (freq_sel)
      8'h00, 8'h01, 8'h02, 8'h04, 8'h08, 8'h10, 8'h20, 8'h40, 8'h80: begin
        freq_sel_valid = 1'b1;
      end
      default: begin
        freq_sel_valid = 1'b0;
      end
    endcase
  endfunction

  function automatic logic [8:0] decode_sdhci_div(input logic [7:0] freq_sel);
    unique case (freq_sel)
      8'h00: decode_sdhci_div = 9'd1;
      8'h01: decode_sdhci_div = 9'd2;
      8'h02: decode_sdhci_div = 9'd4;
      8'h04: decode_sdhci_div = 9'd8;
      8'h08: decode_sdhci_div = 9'd16;
      8'h10: decode_sdhci_div = 9'd32;
      8'h20: decode_sdhci_div = 9'd64;
      8'h40: decode_sdhci_div = 9'd128;
      8'h80: decode_sdhci_div = 9'd256;
      default: decode_sdhci_div = 9'd1;
    endcase
  endfunction

  logic [31:0] requested_div_full;
  assign requested_div_full = ClkPreDiv * decode_sdhci_div(
      reg2hw_i.clock_control.sdclk_frequency_select.q);

  logic [31:0] effective_div_full;
  // ClkPreDiv is arbitrary, so folding it into the SDHCI divider can produce
  // an odd effective divide. Round odd values up to keep sd_clk_o at 50% duty.
  assign effective_div_full = (requested_div_full < 32'd2) ? 32'd2 :
                              (requested_div_full[0] ? requested_div_full + 32'd1 :
                                                       requested_div_full);

  logic [DivWidth-1:0] requested_div;
  assign requested_div = effective_div_full[DivWidth-1:0];

  logic [DivWidth-1:0] div_d, div_q;
  always_comb begin
    div_d = div_q;
    if (!reg2hw_i.clock_control.sd_clock_enable.q &&
        freq_sel_valid(reg2hw_i.clock_control.sdclk_frequency_select.q) &&
        effective_div_full < (32'd1 << DivWidth)) begin
      div_d = requested_div;
    end
  end
  `FFARNC(div_q, div_d, clear_i, MinDiv, clk_i, rst_ni);

  // The SD clock is a registered data output, not an internal clock domain.
  // Count system-clock cycles directly. Pausing freezes both the pad level
  // and its phase, so it cannot create an edge or shorten a half period.
  logic divider_stable_q;
  `FFARNC(divider_stable_q, (div_d == div_q), clear_i, 1'b0, clk_i, rst_ni);

  logic [DivWidth-1:0] half_count_q, half_count_d;
  logic sd_clk_data_d, sd_clk_data_q;
  logic sd_clock_enabled, toggle_clock, edge_event_q;
  logic [DivWidth-1:0] half_period_reload;
  assign sd_clock_enabled = reg2hw_i.clock_control.sd_clock_enable.q;
  assign half_period_reload = (div_q >> 1) - 1'b1;
  always_comb begin
    half_count_d = half_count_q;
    sd_clk_data_d = sd_clk_data_q;
    toggle_clock = 1'b0;
    if (!sd_clock_enabled || !divider_stable_q) begin
      half_count_d = half_period_reload;
      sd_clk_data_d = 1'b1;
    end else if (!pause_sd_clk_i) begin
      if (half_count_q == '0) begin
        half_count_d = half_period_reload;
        sd_clk_data_d = !sd_clk_data_q;
        toggle_clock = 1'b1;
      end else begin
        half_count_d = half_count_q - 1'b1;
      end
    end
  end
  `FFARNC(half_count_q, half_count_d, clear_i, '0, clk_i, rst_ni);
  `FFARNC(sd_clk_data_q, sd_clk_data_d, clear_i, 1'b1, clk_i, rst_ni);
  `FFARNC(edge_event_q, toggle_clock, clear_i, 1'b0, clk_i, rst_ni);

  assign sd_clk_o    = sd_clk_data_q;
  // Report only divider-generated edges, not the return to idle on disable.
  // Consumers sample the event on the following system edge; a new pause
  // must not cancel it or enter their combinational clock-enable paths.
  assign clk_en_p_o  = edge_event_q &&  sd_clk_data_q;
  assign clk_en_n_o  = edge_event_q && !sd_clk_data_q;
  assign div_1_o     = 1'b0;

  assign sd_clk_stable_o = '{ de: '1, d: reg2hw_i.clock_control.internal_clock_enable.q && divider_stable_q};

`ifndef SYNTHESIS
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (rst_ni && !clear_i && !reg2hw_i.clock_control.sd_clock_enable.q) begin
      assert (freq_sel_valid(reg2hw_i.clock_control.sdclk_frequency_select.q))
        else $error("Unsupported SDHCI SDCLK frequency select value %02h",
                    reg2hw_i.clock_control.sdclk_frequency_select.q);
      assert (effective_div_full >= 32'd2 && !effective_div_full[0])
        else $error("SD clock effective divider must be even and at least 2");
      assert (effective_div_full < (32'd1 << DivWidth))
        else $error("SD clock effective divider %0d exceeds divider width", requested_div_full);
    end
  end
`endif

endmodule
