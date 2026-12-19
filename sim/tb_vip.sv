`timescale 1ns / 1ps
// tb_vip.sv - Zynq-7000 VIP simulation of the COMPLETE block design (design_1_wrapper).
//
// What is real here:   AXI DMA, AXI interconnect, SmartConnect, reset block, adder_axis
//                      (exactly the RTL/IP that the bitstream is built from)
// What is a model:     the PS (processing_system7 VIP): its DDR memory, its GP0 master port
//                      (used to program the DMA, like the ARM would) and its HP0 slave port
//                      (where the DMA reads/writes DDR).
//
// For every "packet" the test does what the board's C program will do:
//   1. put A,B pairs in DDR at SRC            (on the board: lwIP payload copied to a buffer)
//   2. fill the result area at DST with a marker value, so stale data cannot pass
//   3. program the DMA through GP0: S2MM first (receive), then MM2S (send)
//   4. wait until both DMA channels report "done", check no DMA error bits
//   5. check S2MM reports exactly n*8 bytes received (proves TLAST arrived at the right beat)
//   6. read the n results from DDR, compare with the golden model, and check the word after
//      the last result still holds the marker (no extra beats written)
//
// Packet sizes include 1 pair, 180 pairs (largest UDP packet) and odd sizes.

module tb_vip;

  // ---------------- PS clock and resets (the only real inputs of the wrapper) ----------------
  reg ps_clk_r = 1'b0, ps_porb_r = 1'b0, ps_srstb_r = 1'b0;
  always #10 ps_clk_r = ~ps_clk_r;            // 50 MHz, same as PYNQ-Z2 PS_CLK

  wire ps_clk = ps_clk_r, ps_porb = ps_porb_r, ps_srstb = ps_srstb_r;

  design_1_wrapper dut (
    .DDR_addr(), .DDR_ba(), .DDR_cas_n(), .DDR_ck_n(), .DDR_ck_p(), .DDR_cke(), .DDR_cs_n(),
    .DDR_dm(), .DDR_dq(), .DDR_dqs_n(), .DDR_dqs_p(), .DDR_odt(), .DDR_ras_n(), .DDR_reset_n(),
    .DDR_we_n(), .FIXED_IO_ddr_vrn(), .FIXED_IO_ddr_vrp(), .FIXED_IO_mio(),
    .FIXED_IO_ps_clk(ps_clk), .FIXED_IO_ps_porb(ps_porb), .FIXED_IO_ps_srstb(ps_srstb)
  );

  `define PS tb_vip.dut.design_1_i.processing_system7_0.inst

  // ---------------- addresses (same as xparameters.h / Address Editor) ----------------
  localparam [31:0] DMA  = 32'h4040_0000;     // XPAR_XAXIDMA_0_BASEADDR
  localparam [31:0] SRC  = 32'h0010_0000;     // A,B input buffer in DDR
  localparam [31:0] DST  = 32'h0020_0000;     // result buffer in DDR
  localparam [63:0] MARK = 64'hDEAD_BEEF_DEAD_BEEF;

  // AXI DMA register offsets (simple mode, PG021)
  localparam MM2S_DMACR = 32'h00, MM2S_DMASR = 32'h04, MM2S_SA = 32'h18, MM2S_LENGTH = 32'h28;
  localparam S2MM_DMACR = 32'h30, S2MM_DMASR = 32'h34, S2MM_DA = 32'h48, S2MM_LENGTH = 32'h58;

  integer errors = 0, checked = 0, packets_ok = 0;
  reg [2047:0] rdata;
  reg [1:0]    resp;

  // ---------------- register access through the PS GP0 port ----------------
  task reg_wr(input [31:0] off, input [31:0] val);
    begin
      `PS.write_data(DMA + off, 4, val, resp);
      if (resp !== 2'b00) begin
        $display("ERROR: write to DMA+0x%02h got AXI response %b", off, resp);
        errors = errors + 1;
      end
    end
  endtask

  task reg_rd(input [31:0] off, output [31:0] val);
    begin
      `PS.read_data(DMA + off, 4, rdata, resp);
      val = rdata[31:0];
      if (resp !== 2'b00) begin
        $display("ERROR: read of DMA+0x%02h got AXI response %b", off, resp);
        errors = errors + 1;
      end
    end
  endtask

  // ---------------- golden model (independent of adder_axis.v) ----------------
  function [63:0] golden(input [31:0] a, input [31:0] b);
    reg [32:0] full;
    reg ovf;
    begin
      full = {1'b0, a} + {1'b0, b};
      ovf  = (a[31] == b[31]) && (full[31] != a[31]);
      golden = {30'b0, ovf, full[32], full[31:0]};
    end
  endfunction

  // ---------------- one packet through PS -> DMA -> adder_axis -> DMA -> PS ----------------
  reg [31:0] A [0:179];
  reg [31:0] B [0:179];

  // results as seen on the PS HP0 write channel (filled by the bus monitor)
  reg [63:0] bus_mem [0:255];
  integer bus_beats = 0, bus_bad = 0;

  task run_packet(input integer pkt, input integer n);
    integer i, polls, pkt_err, vip_have;
    reg [31:0] sr_mm2s, sr_s2mm, rx_len;
    reg [63:0] got, exp;
    begin
      pkt_err = 0;

      // 1 + 2: input pairs and marker-filled result area (+1 extra word after the end)
      for (i = 0; i < n; i = i + 1) `PS.write_mem({B[i], A[i]}, SRC + 8*i, 8);
      for (i = 0; i <= n; i = i + 1) `PS.write_mem(MARK, DST + 8*i, 8);
      for (i = 0; i < 256; i = i + 1) bus_mem[i] = MARK;   // bus capture also starts as marker
      bus_beats = 0; bus_bad = 0;

      // 3: program the DMA: receive side first, then the send side (writing LENGTH starts it)
      reg_wr(S2MM_DMASR, 32'h0000_7000);      // clear old IOC/Dly/Err interrupt flags (W1C)
      reg_wr(MM2S_DMASR, 32'h0000_7000);
      reg_wr(S2MM_DMACR, 32'h0000_0001);      // RS = 1 (run)
      reg_wr(S2MM_DA,    DST);
      reg_wr(S2MM_LENGTH, n * 8);
      reg_wr(MM2S_DMACR, 32'h0000_0001);
      reg_wr(MM2S_SA,    SRC);
      reg_wr(MM2S_LENGTH, n * 8);

      // 4: wait until both channels are done: IOC (bit 12) or Idle (bit 1)
      polls = 0;
      sr_mm2s = 0; sr_s2mm = 0;
      while (!((sr_mm2s[12] || sr_mm2s[1]) && (sr_s2mm[12] || sr_s2mm[1])) && polls < 2000) begin
        reg_rd(MM2S_DMASR, sr_mm2s);
        reg_rd(S2MM_DMASR, sr_s2mm);
        polls = polls + 1;
      end
      if (polls >= 2000) begin
        $display("ERROR: packet %0d (%0d pairs): DMA did not finish. MM2S_SR=%08h S2MM_SR=%08h",
                 pkt, n, sr_mm2s, sr_s2mm);
        pkt_err = pkt_err + 1;
      end
      if (sr_mm2s[6:4] != 0 || sr_s2mm[6:4] != 0) begin
        $display("ERROR: packet %0d: DMA error bits set. MM2S_SR=%08h S2MM_SR=%08h",
                 pkt, sr_mm2s, sr_s2mm);
        pkt_err = pkt_err + 1;
      end

      repeat (200) @(posedge ps_clk_r);       // let every write response settle

      // 5: bytes actually received by S2MM (ends at TLAST)
      reg_rd(S2MM_LENGTH, rx_len);
      if (rx_len != n * 8) begin
        $display("ERROR: packet %0d: S2MM received %0d bytes, expected %0d (TLAST position wrong)",
                 pkt, rx_len, n * 8);
        pkt_err = pkt_err + 1;
      end

      // 6: compare every result DELIVERED TO THE PS HP0 PORT (captured from the AXI write
      //    channel by the bus monitor below), and check nothing was written past the end.
      //    Why not read the VIP's DDR model: runs 1-2 showed the model only stores full
      //    16-beat bursts - the monitor proved the short last burst reaches HP0 with all bytes
      //    enabled and an OKAY response, yet the model memory did not change.
      for (i = 0; i < n; i = i + 1) begin
        got = bus_mem[i];
        exp = golden(A[i], B[i]);
        checked = checked + 1;
        if (got !== exp) begin
          if (pkt_err < 5)
            $display("ERROR: packet %0d pair %0d: %08h + %08h -> got %016h, expected %016h",
                     pkt, i, A[i], B[i], got, exp);
          pkt_err = pkt_err + 1;
        end
      end
      if (bus_mem[n] !== MARK) begin
        $display("ERROR: packet %0d: a write went past the last result (%016h)", pkt, bus_mem[n]);
        pkt_err = pkt_err + 1;
      end
      if (bus_bad != 0) begin
        $display("ERROR: packet %0d: %0d HP0 write beats were outside the result buffer or not full-width",
                 pkt, bus_bad);
        pkt_err = pkt_err + 1;
      end

      // information only: how many results the VIP DDR model itself holds
      vip_have = 0;
      for (i = 0; i < n; i = i + 1) begin
        `PS.read_mem(DST + 8*i, 8, rdata);
        if (rdata[63:0] === golden(A[i], B[i])) vip_have = vip_have + 1;
      end
      $display("[%0t] packet %0d: HP0 port received %0d write beats; VIP DDR model holds %0d of %0d results",
               $time, pkt, bus_beats, vip_have, n);

      errors = errors + pkt_err;
      if (pkt_err == 0) packets_ok = packets_ok + 1;
      $display("[%0t] packet %0d: %0d pairs, %0d bytes received, polls=%0d -> %s",
               $time, pkt, n, rx_len, polls, (pkt_err == 0) ? "PASS" : "FAIL");
    end
  endtask

  // ---------------- test sequence ----------------
  integer p, i, seed;
  integer sizes [0:5];

  initial begin
    sizes[0] = 7;      // the 7 corner cases alone
    sizes[1] = 180;    // largest packet
    sizes[2] = 1;      // smallest packet
    sizes[3] = 57;     // odd size
    sizes[4] = 180;    // largest again (back-to-back, DMA re-used)
    sizes[5] = 2;
    seed = 1;

    $display("==== tb_vip: Zynq VIP + AXI DMA + adder_axis ====");
    `PS.set_debug_level_info(0);
    `PS.set_stop_on_error(1);

    // power-on reset, then release; then FPGA reset pulse like the FSBL/ps7_init does
    ps_porb_r = 1'b0; ps_srstb_r = 1'b0;
    repeat (20) @(posedge ps_clk_r);
    ps_porb_r = 1'b1; ps_srstb_r = 1'b1;
    repeat (5) @(posedge ps_clk_r);
    `PS.fpga_soft_reset(32'h1);
    repeat (20) @(posedge ps_clk_r);
    `PS.fpga_soft_reset(32'h0);
    repeat (100) @(posedge ps_clk_r);       // let proc_sys_reset release aresetn

    for (p = 0; p < 6; p = p + 1) begin
      for (i = 0; i < sizes[p]; i = i + 1) begin
        A[i] = $random(seed);
        B[i] = $random(seed);
      end
      if (p == 0) begin                       // corner cases (same as the .dat file)
        A[0] = 32'd5;          B[0] = 32'd3;
        A[1] = 32'hFFFF_FFFF;  B[1] = 32'h0000_0001;
        A[2] = 32'h7FFF_FFFF;  B[2] = 32'h0000_0001;
        A[3] = 32'h8000_0000;  B[3] = 32'h8000_0000;
        A[4] = 32'h8000_0000;  B[4] = 32'h7FFF_FFFF;
        A[5] = 32'hFFFF_FFFF;  B[5] = 32'hFFFF_FFFF;
        A[6] = 32'h0000_0000;  B[6] = 32'h0000_0000;
      end
      run_packet(p + 1, sizes[p]);
    end

    $display("");
    $display("================ VIP RESULT ================");
    $display("packets   : %0d of 6 passed", packets_ok);
    $display("pairs     : %0d checked, %0d errors", checked, errors);
    if (errors == 0 && packets_ok == 6) $display("OVERALL   : PASS");
    else                                $display("OVERALL   : FAIL");
    $display("============================================");
    $finish;
  end

  // ---------------- debug monitors: every WRITE burst, at the DMA and at the PS HP0 port ----
  `define HP  tb_vip.dut.design_1_i.processing_system7_0
  `define DM  tb_vip.dut.design_1_i      // DMA S2MM nets in the (Verilog) block design netlist
  integer hp_beats = 0, dm_beats = 0;
  reg [31:0] awq [$];                    // write-burst start addresses, in order
  reg [31:0] beat_addr;
  always @(posedge `HP.S_AXI_HP0_ACLK) begin
    if (`HP.S_AXI_HP0_AWVALID && `HP.S_AXI_HP0_AWREADY) begin
      awq.push_back(`HP.S_AXI_HP0_AWADDR);
      $display("[%0t] HP0  AW addr=%08h len=%0d size=%0d burst=%0d", $time,
               `HP.S_AXI_HP0_AWADDR, `HP.S_AXI_HP0_AWLEN, `HP.S_AXI_HP0_AWSIZE, `HP.S_AXI_HP0_AWBURST);
    end
    if (`HP.S_AXI_HP0_WVALID && `HP.S_AXI_HP0_WREADY) begin
      // capture the beat: address = burst start + 8 * beat number (INCR, 8-byte beats)
      if (awq.size() == 0) begin
        bus_bad = bus_bad + 1;
        $display("[%0t] HP0  W  beat with no address yet", $time);
      end else begin
        beat_addr = awq[0] + 8 * hp_beats;
        if (beat_addr >= DST && beat_addr < DST + 8*256 && `HP.S_AXI_HP0_WSTRB == 8'hFF)
          bus_mem[(beat_addr - DST) >> 3] = `HP.S_AXI_HP0_WDATA[63:0];
        else
          bus_bad = bus_bad + 1;
        bus_beats = bus_beats + 1;
      end
      if (`HP.S_AXI_HP0_WLAST && awq.size() != 0) void'(awq.pop_front());
      hp_beats = hp_beats + 1;
      if (`HP.S_AXI_HP0_WLAST) begin
        $display("[%0t] HP0  W  burst done: %0d beats, last wstrb=%02h", $time, hp_beats, `HP.S_AXI_HP0_WSTRB);
        hp_beats = 0;
      end
    end
    if (`HP.S_AXI_HP0_BVALID && `HP.S_AXI_HP0_BREADY)
      $display("[%0t] HP0  B  resp=%0d", $time, `HP.S_AXI_HP0_BRESP);
  end
  always @(posedge `DM.processing_system7_0_FCLK_CLK0) begin
    if (`DM.axi_dma_0_M_AXI_S2MM_AWVALID && `DM.axi_dma_0_M_AXI_S2MM_AWREADY)
      $display("[%0t] DMA  AW addr=%08h len=%0d size=%0d", $time,
               `DM.axi_dma_0_M_AXI_S2MM_AWADDR, `DM.axi_dma_0_M_AXI_S2MM_AWLEN, `DM.axi_dma_0_M_AXI_S2MM_AWSIZE);
    if (`DM.axi_dma_0_M_AXI_S2MM_WVALID && `DM.axi_dma_0_M_AXI_S2MM_WREADY) begin
      dm_beats = dm_beats + 1;
      if (`DM.axi_dma_0_M_AXI_S2MM_WLAST) begin
        $display("[%0t] DMA  W  burst done: %0d beats, last wstrb=%02h", $time, dm_beats, `DM.axi_dma_0_M_AXI_S2MM_WSTRB);
        dm_beats = 0;
      end
    end
    if (`DM.axi_dma_0_M_AXI_S2MM_BVALID && `DM.axi_dma_0_M_AXI_S2MM_BREADY)
      $display("[%0t] DMA  B  resp=%0d", $time, `DM.axi_dma_0_M_AXI_S2MM_BRESP);
  end

  // safety net: never hang forever
  initial begin
    #20_000_000;   // 20 ms of simulated time
    $display("ERROR: watchdog timeout - simulation stopped");
    $display("OVERALL   : FAIL");
    $finish;
  end

endmodule
