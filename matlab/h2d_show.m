function T = h2d_show(boardIP, A, B)
% H2D_SHOW  Send a few A,B pairs to the board and SHOW the adder's answers in a table.
%
%   T = h2d_show("192.168.10.10")                  % 8 example pairs
%   T = h2d_show("192.168.10.10", [5 100], [7 23]) % your own pairs (up to 180)
%
% Columns:
%   A, B          : what MATLAB sent
%   Board_Sum     : the 32-bit sum computed by the adder in the FPGA
%   Board_Carry   : 1 if the true sum needed a 33rd bit
%   Board_Ovf     : 1 if signed overflow
%   Board_Full    : Board_Sum + Board_Carry*2^32  (the complete answer)
%   MATLAB_Sum    : the same sum computed by MATLAB, for comparison
%   Match         : true if board and MATLAB agree on sum, carry and overflow
%
% Uses Java UDP (built into MATLAB, no toolbox needed).

arguments
    boardIP (1,1) string = "192.168.10.10"
    A (1,:) double = [5 1000 4294967295 4294967295 2147483647 2147483648 123456789 0]
    B (1,:) double = [7 2345 1          4294967295 1          2147483648 987654321 0]
end
if numel(A) ~= numel(B) || isempty(A) || numel(A) > 180
    error("h2d_show:n", "A and B must have the same length, 1 to 180 values");
end
if any(A < 0 | A > 4294967295 | A ~= round(A) | B < 0 | B > 4294967295 | B ~= round(B))
    error("h2d_show:range", "A and B must be whole numbers 0 .. 4294967295 (32-bit)");
end
A = uint32(A);  B = uint32(B);  n = numel(A);

% ---- build the request packet: 12-byte header + n x [A B] ----
magic = uint32(hex2dec("31443248"));            % "H2D1"
id    = uint32(777);
hdr   = [typecast(magic, "uint8"), typecast(id, "uint8"), ...
         typecast(uint16(n), "uint8"), typecast(uint16(0), "uint8")];
ab    = [A; B];
pkt   = [hdr, typecast(ab(:).', "uint8")];

% ---- send it and wait for the reply ----
sock = java.net.DatagramSocket();
cleanup = onCleanup(@() sock.close());
sock.setSoTimeout(1000);                          % 1 s
addr = java.net.InetAddress.getByName(char(boardIP));
sock.send(java.net.DatagramPacket(typecast(pkt, "int8"), numel(pkt), addr, 5001));

buf = java.net.DatagramPacket(zeros(1, 2048, 'int8'), 2048);
try
    sock.receive(buf);
catch
    error("h2d_show:timeout", "No reply from %s within 1 s (is the board program running?)", boardIP);
end
d = typecast(int8(buf.getData()), "uint8");
d = d(1:buf.getLength()).';

% ---- read the reply ----
if numel(d) < 12 || typecast(d(1:4), "uint32") ~= magic || typecast(d(5:8), "uint32") ~= id
    error("h2d_show:reply", "Reply is not a valid answer to this packet");
end
status = d(12);
cnt    = double(typecast(d(9:10), "uint16"));
if status ~= 0 || cnt ~= n || numel(d) ~= 12 + 8*n
    error("h2d_show:status", "Board replied with status %d, count %d", status, cnt);
end
bSum = zeros(n, 1, "uint32");  bCarry = zeros(n, 1);  bOvf = zeros(n, 1);
for i = 1:n
    o = 12 + (i-1)*8;
    bSum(i)   = typecast(d(o+1:o+4), "uint32");
    bCarry(i) = double(bitand(d(o+5), 1));
    bOvf(i)   = double(bitand(d(o+5), 2) > 0);
end

% ---- MATLAB's own answer, for comparison ----
full   = uint64(A(:)) + uint64(B(:));
mSum   = uint32(bitand(full, uint64(4294967295)));
mCarry = double(full > uint64(4294967295));
s64    = int64(typecast(A(:), "int32")) + int64(typecast(B(:), "int32"));
mOvf   = double(s64 > int64(intmax("int32")) | s64 < int64(intmin("int32")));

T = table(A(:), B(:), bSum, bCarry, bOvf, ...
          uint64(bSum) + uint64(bCarry) * uint64(4294967296), mSum, ...
          bSum == mSum & bCarry == mCarry & bOvf == mOvf, ...
          'VariableNames', {'A','B','Board_Sum','Board_Carry','Board_Ovf', ...
                            'Board_Full','MATLAB_Sum','Match'});
disp(T)
fprintf("%d of %d results from the FPGA match MATLAB.\n", nnz(T.Match), n);
end
