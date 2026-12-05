// Copyright 2026. SPDX-License-Identifier: SHL-0.51
// Independent physical-bus data/CRC scoreboard with deliberate FIFO starvation.
`timescale 1ns/1ps
module tb_block_write_checked #(
  parameter time ClkPeriod = 10ns,
  parameter int BlockSize = 512,
  parameter int Blocks = 2,
  parameter int Wide = 1,
  parameter int Divider = 1,
  parameter int BufferWords = 256,
  parameter int PreDiv = 2,
  parameter bit Noncompliant = 0
);
  sdhci_fixture #(
    .ClkPeriod(ClkPeriod),
    .ClkPreDiv(PreDiv),
    .BufferNumWords(BufferWords),
    .AllowNoncompliantBufferSizes(Noncompliant)
  ) fixture ();
  localparam int WordsPerBlock = (BlockSize+3)/4;
  function automatic logic [31:0] pattern_word(input int index);
    return 32'ha1b2c3d4 ^ (32'h9e3779b9 * 32'(index+1));
  endfunction
  // The edge notifications are consumed one system cycle after the pad edge.
  // Observe physical launch/setup separately from the post-edge payload check.
  // Match the divider actually encoded in the clock-control register.
  localparam logic [7:0] FrequencySelect = 8'(Divider >> 1);
  localparam int RequestedDiv = PreDiv * ((FrequencySelect == 0) ? 1 : 2 * int'(FrequencySelect));
  localparam int EffectiveDiv = (RequestedDiv < 2) ? 2 : ((RequestedDiv + 1) / 2) * 2;
  realtime last_rise = 0, last_fall = 0, last_cmd_change = 0, last_dat_change = 0;
  realtime last_card_cmd_change = 0, last_card_dat_change = 0;
  realtime min_cmd_setup = 1s, min_dat_setup = 1s, min_input_setup = 1s;
  int cmd_launches = 0, dat_launches = 0, input_samples = 0, card_changes = 0;
  always @(posedge fixture.sd_clk) begin
    last_rise = $realtime;
    #1ps;
    if (fixture.rst_n && fixture.sdhc_cmd_en) begin
      if (last_rise-last_cmd_change < min_cmd_setup)
        min_cmd_setup = last_rise-last_cmd_change;
      assert (last_rise-last_cmd_change >= (EffectiveDiv/2-1)*ClkPeriod)
        else $fatal(1, "CMD setup shorter than divider phase permits");
    end
    if (fixture.rst_n && fixture.sdhc_dat_en) begin
      if (last_rise-last_dat_change < min_dat_setup)
        min_dat_setup = last_rise-last_dat_change;
      assert (last_rise-last_dat_change >= (EffectiveDiv/2-1)*ClkPeriod)
        else $fatal(1, "DAT setup shorter than divider phase permits");
    end
  end
  always @(negedge fixture.sd_clk) last_fall = $realtime;
  always @(fixture.sdhc_cmd) begin
    last_cmd_change = $realtime;
    if (fixture.rst_n && fixture.sdhc_cmd_en) begin
      assert ($realtime-last_fall == ClkPeriod) else $fatal(1, "CMD launch phase");
      cmd_launches++;
    end
  end
  always @(fixture.sdhc_dat) begin
    last_dat_change = $realtime;
    if (fixture.rst_n && fixture.sdhc_dat_en) begin
      assert ($realtime-last_fall == ClkPeriod) else $fatal(1, "DAT launch phase");
      dat_launches++;
    end
  end
  initial forever begin
    @(fixture.tb_cmd);
    last_card_cmd_change = $realtime;
    card_changes++;
  end
  initial forever begin
    @(fixture.tb_dat);
    last_card_dat_change = $realtime;
  end
  always @(posedge fixture.clk) begin
    if (fixture.rst_n) begin
      if (fixture.i_sdhci_top.i_sdhci_impl.sd_clk_en_p) begin
        assert ($realtime-last_rise == ClkPeriod) else $fatal(1, "rising sample phase");
        if (!fixture.sdhc_cmd_en && $realtime-last_card_cmd_change < min_input_setup)
          min_input_setup = $realtime-last_card_cmd_change;
        if (!fixture.sdhc_dat_en && $realtime-last_card_dat_change < min_input_setup)
          min_input_setup = $realtime-last_card_dat_change;
        assert ($realtime > last_card_cmd_change && $realtime > last_card_dat_change)
          else $fatal(1, "card input changes on capture edge");
        input_samples++;
      end
      if (fixture.i_sdhci_top.i_sdhci_impl.sd_clk_en_n)
        assert ($realtime-last_fall == ClkPeriod) else $fatal(1, "falling launch enable phase");
    end
  end
  logic card_done = 0;
  function automatic logic [15:0] crc_step(logic [15:0] crc, logic bit_in);
    return {crc[14:0], 1'b0} ^ ((crc[15]^bit_in) ? 16'h1021 : 16'h0);
  endfunction
  task automatic sample(output logic [3:0] value);
    @(posedge fixture.sd_clk); #1; value = fixture.sdhc_dat;
  endtask
  initial begin : card
    logic [3:0] value, expected;
    logic [3:0][15:0] crc;
    int byte_idx, bit_idx, word_idx;
    logic [31:0] expected_word;
    fixture.vip.wait_for_reset();
    fixture.vip.sd.wait_for_cmd_held();
    fixture.vip.sd.wait_for_cmd_released();
    fixture.vip.wait_for_sdclk();
    fixture.vip.sd.send_response_48(Blocks==1 ? 24 : 25, Blocks==1 ? 7'h7d : 7'h4b);
    for (int block_idx = 0;block_idx<Blocks;block_idx++) begin
      do sample(value); while (!fixture.sdhc_dat_en || (Wide ? value!=0 : value[0]!=0));
      crc = '0;
      for (int symbol = 0;symbol<BlockSize*(Wide ? 2 : 8);symbol++) begin
        sample(value);
        word_idx = block_idx*WordsPerBlock+symbol/(Wide ? 8 : 32);
        expected_word = pattern_word(word_idx);
        byte_idx = (symbol/(Wide ? 2 : 8))%4;
        bit_idx = Wide ? (symbol%2==0 ? 4 : 0) : (7-symbol%8);
        expected = Wide ? 4'(expected_word>>(byte_idx*8+bit_idx)) : {3'b111, 1'((expected_word>>(byte_idx*8+bit_idx)))};
        assert (value==expected) else $fatal(1, "write data block=%0d symbol=%0d got=%h expected=%h", block_idx, symbol, value, expected);
        for (int lane = 0;lane<(Wide ? 4 : 1);lane++) crc[lane] = crc_step(crc[lane], value[lane]);
      end
      repeat (16) begin
        sample(value);
        for (int lane = 0;lane<(Wide ? 4 : 1);lane++) crc[lane] = crc_step(crc[lane], value[lane]);
      end
      for (int lane = 0;lane<(Wide ? 4 : 1);lane++) assert (crc[lane]==0) else $fatal(1, "write CRC lane %0d", lane);
      sample(value);
      assert (value==4'hf) else $fatal(1, "write end bit");
      $display("captured write block %0d at %0t", block_idx, $time);
      fixture.vip.sd.wait_for_dat_released();
      fixture.vip.wait_for_sdclk();
      fixture.vip.sd.send_response_dat(1);
      fixture.vip.sd.claim_busy();
      repeat (8) fixture.vip.wait_for_sdclk();
      fixture.vip.sd.release_busy();
    end
    card_done = 1;
    $display("card completed at %0t", $time);
  end
  initial begin : host
    logic [15:0] normal_status, error_status, seen;
    logic completed;
    fixture.vip.wait_for_reset();
    fixture.vip.obi.set_interrupt_status_enable(.normal_interrupt_status_enable('hffff), .error_interrupt_status_enable('hffff), .finish_transaction(0));
    fixture.vip.obi.set_interrupt_signal_enable(.normal_interrupt_signal_enable('hffff), .error_interrupt_signal_enable('hffff), .finish_transaction(0));
    fixture.vip.obi.set_host_control_1(0, 1, Wide, 0);
    fixture.vip.obi.set_frequency_select(FrequencySelect, 0);
    fixture.vip.obi.set_clock_enable(1, 0);
    fixture.vip.obi.set_transfer_mode(Blocks>1, 0, 0, 1, 0, 0);
    fixture.vip.obi.set_block_size_count(.block_size(BlockSize), .block_count(Blocks), .finish_transaction(0));
    fixture.vip.obi.launch_command(Blocks==1 ? 24 : 25, 0, 1, 1, 1, 2'b10, 1);
    // Wait for the command response before filling blocks: the existing DAT
    // wrapper reloads its transmitted-block counter while WAIT_FOR_RSP.
    do begin
      fixture.vip.obi.get_interrupt_status(normal_status, error_status);
      assert (error_status==0) else $fatal(1, "write command error %h", error_status);
    end while (!normal_status[0]);
    for (int word_idx = 0;word_idx<Blocks*WordsPerBlock;word_idx++) begin
      // Intentionally starve the FIFO, including while a block is in flight.
      if (word_idx%4==0) repeat (400) fixture.vip.wait_for_clk();
      fixture.vip.obi.write_buffer_data(pattern_word(word_idx), 1);
    end
    seen = 0; completed = 0;
    for (int poll = 0;poll<20000 && !completed;poll++) begin
      fixture.vip.obi.get_interrupt_status(normal_status, error_status);
      assert (error_status==0) else $fatal(1, "write error status %h", error_status);
      seen|=normal_status;
      fixture.vip.obi.clear_interrupt_status(normal_status, error_status);
      if (seen[1] && seen[0] && card_done) completed = 1;
    end
    assert (completed) else $fatal(1, "write completion timed out status=%h", seen);
    assert (cmd_launches>0 && dat_launches>0 && input_samples>0 && card_changes>5)
      else $fatal(1, "phase coverage missing");
    $display("BUS PHASE period=%0t effective_div=%0d CMD setup=%0.3fns DAT setup=%0.3fns input margin=%0.3fns launches=%0d/%0d samples=%0d",
      ClkPeriod, EffectiveDiv, min_cmd_setup, min_dat_setup, min_input_setup, cmd_launches, dat_launches, input_samples);
    $display("CHECKED WRITE PASS bytes=%0d blocks=%0d wide=%0d divider=%0d buffer=%0d", BlockSize, Blocks, Wide, Divider, BufferWords);
    $finish;

  end
  initial begin
    #100ms; $fatal(1, "write watchdog");
  end
endmodule
