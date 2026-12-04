// Copyright 2026. SPDX-License-Identifier: SHL-0.51
// Legacy SD initialization against the downloaded SD card model.
`timescale 1ns/1ps
module tb_sd_init;
 `include "obi/typedef.svh"
 localparam obi_pkg::obi_cfg_t Cfg=obi_pkg::obi_default_cfg(32,32,1,'0);
 `OBI_TYPEDEF_DEFAULT_ALL(bus,Cfg)
 logic clk=0,rst_n=0;
 always #25 clk=!clk;
 bus_req_t req;
 bus_rsp_t rsp;
 logic sd_clk,cmd_en,cmd_o,cmd_i,dat_en,irq;
 logic [3:0] dat_o,dat_i;
 sdhci_top_obi #(.ObiCfg(Cfg),.obi_req_t(bus_req_t),.obi_rsp_t(bus_rsp_t),.NumDebounceCycles(2)) dut(
  .clk_i(clk),.rst_ni(rst_n),.obi_req_i(req),.obi_rsp_o(rsp),.sd_clk_o(sd_clk),.sd_cd_ni(1'b0),
  .sd_cmd_i(cmd_i),.sd_cmd_o(cmd_o),.sd_cmd_en_o(cmd_en),.sd_dat_i(dat_i),.sd_dat_o(dat_o),.sd_dat_en_o(dat_en),.interrupt_o(irq));
 sdhci_obi_driver #(.obi_req_t(bus_req_t),.obi_rsp_t(bus_rsp_t)) host(
  .clk_i(clk),.rst_ni(rst_n),.obi_req_o(req),.obi_rsp_i(rsp));
 sd_card card(.sd_clk_i(sd_clk),.cmd_en_i(cmd_en),.cmd_i(cmd_o),.cmd_o(cmd_i),.dat_en_i(dat_en),.dat_i(dat_o),.dat_o(dat_i));
 task automatic command(input logic[5:0] index,input logic[31:0] arg,input logic[1:0] kind,input logic check_crc=1,input logic check_index=1);
  logic [15:0] n,e;
  host.obi_write('h008,4'hf,arg,0);
  host.launch_command(index,0,0,check_index,check_crc,kind,1);
  for(int poll=0;poll<200000;poll++) begin
   host.get_interrupt_status(n,e);
   assert(e==0) else $fatal(1,"init CMD%0d errors %h",index,e);
   if(n[0]) begin
    host.clear_interrupt_status(n,e);
    $display("CMD%0d complete at %0t",index,$time);
    return;
   end
  end
  $fatal(1,"CMD%0d init watchdog",index);
 endtask
 initial begin
  logic [31:0] response;
  repeat(4) @(negedge clk);rst_n=1;
  repeat(8) @(negedge clk);
  host.set_interrupt_status_enable(.normal_interrupt_status_enable('hffff),.error_interrupt_status_enable('hffff));
  host.set_interrupt_signal_enable(.normal_interrupt_signal_enable('hffff),.error_interrupt_signal_enable('hffff));
  host.set_frequency_select('h20,0);
  host.set_clock_enable(1,1);
  repeat(80) @(posedge sd_clk);
  command(0,0,0,0,0);
  command(55,0,2);
  command(41,'h40ff8000,2,0,0);
  host.obi_read('h010,4'hf,response);
  assert(response[31]) else $fatal(1,"card OCR not ready: %h",response);
  command(2,0,1,1,0);
  command(3,0,2);
  host.obi_read('h010,4'hf,response);
  assert(response[31:16]=='h2000) else $fatal(1,"unexpected RCA %h",response);
  command(7,'h20000000,3);
  $display("SD CARD INITIALIZATION PASS");$finish;
 end
 initial begin #100ms;$fatal(1,"SD init timeout");end
endmodule
