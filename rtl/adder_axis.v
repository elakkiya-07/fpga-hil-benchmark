`timescale 1ns/1ps
// Free-running 2-stage pipelined 32-bit adder with AXI4-Stream interfaces.
//   Input  beat: s_axis_tdata[31:0] = A, [63:32] = B
//   Output beat: m_axis_tdata[31:0] = A+B, [32] = carry (unsigned), [33] = overflow (signed)
// Accepts one (A,B) pair per clock; latency = 2 clocks; never drops data under back-pressure.
module adder_axis (
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis:m_axis, ASSOCIATED_RESET aresetn" *)
    input  wire        aclk,
    input  wire        aresetn,          // active-LOW reset (AXI convention)

    input  wire [63:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    output wire [63:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    output wire        m_axis_tlast,
    input  wire        m_axis_tready
);
    // ---------------- Pipeline control ----------------
    // v1, v2 = "this stage holds real data".
    // The whole pipeline advances (ce=1) when the output stage is empty
    // OR the receiver is taking the output this clock. Otherwise everything holds.
    reg  v1, v2;
    wire ce = m_axis_tready || !v2;
    assign s_axis_tready = ce;           // we can take a new input exactly when we can advance

    // ---------------- Stage 1: register inputs ----------------
    reg [31:0] a1, b1;
    reg        last1;
    always @(posedge aclk) begin
        if (!aresetn) begin
            v1 <= 1'b0;  a1 <= 32'd0;  b1 <= 32'd0;  last1 <= 1'b0;
        end else if (ce) begin
            v1    <= s_axis_tvalid;      // a bubble (tvalid=0) also moves forward as v1=0
            a1    <= s_axis_tdata[31:0];
            b1    <= s_axis_tdata[63:32];
            last1 <= s_axis_tlast;       // TLAST travels WITH its data
        end
    end

    // ---------------- Stage 2: add + flags (your adder32 logic) ----------------
    wire [32:0] full_sum = {1'b0, a1} + {1'b0, b1};
    wire        ovf      = (a1[31] == b1[31]) && (full_sum[31] != a1[31]);

    reg [31:0] sum2;
    reg        carry2, ovf2, last2;
    always @(posedge aclk) begin
        if (!aresetn) begin
            v2 <= 1'b0;  sum2 <= 32'd0;  carry2 <= 1'b0;  ovf2 <= 1'b0;  last2 <= 1'b0;
        end else if (ce) begin
            v2     <= v1;
            sum2   <= full_sum[31:0];
            carry2 <= full_sum[32];
            ovf2   <= ovf;
            last2  <= last1;
        end
    end

    // ---------------- Outputs (all straight from registers) ----------------
    assign m_axis_tdata  = {30'b0, ovf2, carry2, sum2};
    assign m_axis_tvalid = v2;
    assign m_axis_tlast  = last2;
endmodule