`timescale 1ns/1ps
module tb_adder_axis;

    localparam N = 64;                       // total (A,B) pairs across all tests

    // ---------------- DUT signals ----------------
    reg         aclk = 0;
    reg         aresetn = 0;
    reg  [63:0] s_axis_tdata = 0;
    reg         s_axis_tvalid = 0;
    reg         s_axis_tlast = 0;
    wire        s_axis_tready;
    wire [63:0] m_axis_tdata;
    wire        m_axis_tvalid;
    wire        m_axis_tlast;
    reg         m_axis_tready = 0;

    adder_axis dut (
        .aclk(aclk), .aresetn(aresetn),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tlast(s_axis_tlast), .s_axis_tready(s_axis_tready),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready)
    );

    always #5 aclk = ~aclk;                  // 100 MHz

    // ---------------- Test data and bookkeeping ----------------
    reg  [31:0] A    [0:N-1];
    reg  [31:0] B    [0:N-1];
    reg         LAST [0:N-1];                // expected TLAST for each pair
    integer     in_cyc  [0:N-1];             // clock number when input k was accepted
    integer     out_cyc [0:N-1];             // clock number when output k came out
    integer     cyc = 0, out_idx = 0, errors = 0, seed = 1, i;
    reg  [1:0]  sink_mode = 0;               // 0 = always ready, 1 = random, 2 = never ready

    always @(posedge aclk) cyc <= cyc + 1;

    // ---------------- Reference model ----------------
    // Deliberately computed a DIFFERENT way from the RTL, so the same mistake
    // can't hide in both places.
    function [33:0] model;
        input [31:0] a, b;
        reg   [31:0] s;
        reg          c, v;
        begin
            s = a + b;                                   // 32-bit result, wraps around
            c = (s < a);                                 // unsigned: wrapped iff result < operand
            v = ($signed(a) >= 0 && $signed(b) >= 0 && $signed(s) <  0) ||
                ($signed(a) <  0 && $signed(b) <  0 && $signed(s) >= 0);
            model = {v, c, s};
        end
    endfunction

    // ---------------- Receiver: drives m_axis_tready ----------------
    // Changed on the FALLING edge so it is stable at every rising edge.
    always @(negedge aclk)
        case (sink_mode)
            2'd0:    m_axis_tready = 1'b1;
            2'd1:    m_axis_tready = (($random(seed) & 3) != 0);   // ready ~75% of clocks
            default: m_axis_tready = 1'b0;
        endcase

    // ---------------- Scoreboard: checks every output beat ----------------
    reg [33:0] expd;
    always @(posedge aclk) begin
        if (aresetn && m_axis_tvalid && m_axis_tready) begin       // a beat transfers HERE
            expd = model(A[out_idx], B[out_idx]);
            out_cyc[out_idx] = cyc;
            if (m_axis_tdata !== {30'b0, expd} || m_axis_tlast !== LAST[out_idx]) begin
                errors = errors + 1;
                $display("FAIL #%0d a=%h b=%h | got data=%h last=%b | exp data=%h last=%b",
                         out_idx, A[out_idx], B[out_idx], m_axis_tdata, m_axis_tlast,
                         {30'b0, expd}, LAST[out_idx]);
            end
            out_idx = out_idx + 1;
        end
    end

    // ---------------- AXI rule checker ----------------
    // If the output is valid but not taken, it must stay EXACTLY the same next clock.
    reg        stall = 0;
    reg [63:0] stall_data;
    reg        stall_last;
    always @(posedge aclk) begin
        if (stall && (!m_axis_tvalid || m_axis_tdata !== stall_data || m_axis_tlast !== stall_last)) begin
            errors = errors + 1;
            $display("FAIL: output changed while receiver was not ready (t=%0t)", $time);
        end
        stall      <= m_axis_tvalid && !m_axis_tready;
        stall_data <= m_axis_tdata;
        stall_last <= m_axis_tlast;
    end

    // ---------------- Sender tasks ----------------
    // Present pair k and keep it on the bus until the DUT accepts it (AXI rule).
    task send(input integer k, input last, input gaps);
        begin
            if (gaps && (($random(seed) & 3) == 0)) begin  // ~25%: insert one idle clock
                @(negedge aclk);  s_axis_tvalid = 0;
            end
            LAST[k] = last;
            @(negedge aclk);
            s_axis_tdata  = {B[k], A[k]};
            s_axis_tlast  = last;
            s_axis_tvalid = 1;
            @(posedge aclk);
            while (!s_axis_tready) @(posedge aclk);       // wait for TVALID && TREADY
            in_cyc[k] = cyc;
        end
    endtask

    task stop_input;
        begin
            @(negedge aclk);  s_axis_tvalid = 0;  s_axis_tlast = 0;
        end
    endtask

    // ---------------- Watchdog: catches a hung pipeline ----------------
    initial begin
        #200000;
        $display("TIMEOUT: pipeline stuck, only %0d of %0d outputs received", out_idx, N);
        $finish;
    end

    // ---------------- The tests ----------------
    initial begin
        // Corner cases first (your table), then random values
        A[0] = 32'h00000005;  B[0] = 32'h00000003;
        A[1] = 32'hFFFFFFFF;  B[1] = 32'h00000001;
        A[2] = 32'h7FFFFFFF;  B[2] = 32'h00000001;
        A[3] = 32'h80000000;  B[3] = 32'h80000000;
        A[4] = 32'h80000000;  B[4] = 32'h7FFFFFFF;
        A[5] = 32'hFFFFFFFF;  B[5] = 32'hFFFFFFFF;
        A[6] = 32'h00000000;  B[6] = 32'h00000000;
        for (i = 7; i < N; i = i + 1) begin
            A[i] = $random(seed);  B[i] = $random(seed);
        end

        repeat (5) @(posedge aclk);
        @(negedge aclk) aresetn = 1;
        repeat (2) @(posedge aclk);

        // TEST 1: back-to-back inputs, receiver always ready -> must be 1 result per clock
        $display("--- Test 1: free-running (back-to-back, always ready) ---");
        sink_mode = 0;
        for (i = 0; i < 16; i = i + 1) send(i, i == 15, 0);
        stop_input;
        wait (out_idx == 16);
        if (out_cyc[15] - out_cyc[0] != 15) begin
            errors = errors + 1;
            $display("FAIL: 16 outputs took %0d clocks (expected 15)", out_cyc[15] - out_cyc[0]);
        end else
            $display("OK: 16 results on 16 consecutive clocks, latency = %0d clocks",
                     out_cyc[0] - in_cyc[0]);

        // TEST 2: random gaps on the input + random back-pressure on the output
        $display("--- Test 2: random input gaps + random back-pressure ---");
        sink_mode = 1;
        for (i = 16; i < 48; i = i + 1) send(i, (i % 16) == 15, 1);
        stop_input;
        wait (out_idx == 48);

        // TEST 3: receiver completely stops for 20 clocks in the middle of a packet
        $display("--- Test 3: 20-clock receiver stall mid-packet ---");
        sink_mode = 0;
        fork
            for (i = 48; i < N; i = i + 1) send(i, i == N-1, 0);
            begin
                repeat (4)  @(posedge aclk);  sink_mode = 2;   // stop taking outputs
                repeat (20) @(posedge aclk);  sink_mode = 0;   // resume
            end
        join
        stop_input;
        wait (out_idx == N);

        repeat (5) @(posedge aclk);
        if (errors == 0) $display("ALL TESTS PASSED (%0d results checked)", out_idx);
        else             $display("%0d ERROR(S)", errors);
        $finish;
    end

endmodule