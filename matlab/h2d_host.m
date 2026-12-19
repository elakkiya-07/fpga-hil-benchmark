function R = h2d_host(datFile, boardIP, opts)
% H2D_HOST  MATLAB host for the H2D/D2H adder benchmark.
%
%   R = h2d_host("test_vectors.dat", "127.0.0.1")        % emulation (virtual board)
%   R = h2d_host("test_vectors.dat", "192.168.10.10")    % real PYNQ-Z2 (later)
%   R = h2d_host(..., TestBadPackets=false, PairsPerPacket=100)
%
% What it does:
%   1. reads the A,B pairs from the .dat file
%   2. computes the golden answer (sum, carry, overflow) in MATLAB
%   3. sends the pairs in UDP packets (12-byte header + up to 180 pairs),
%      one packet at a time: send -> wait for the reply with the same packet ID
%      (stop-and-wait). No reply in TimeoutSec -> resend, up to MaxRetries times.
%   4. checks every reply and every result against the golden answer
%   5. optionally sends deliberately broken packets and checks the board rejects them
%   6. prints a summary; R.pass is true only if everything is correct
%
% Packet format: see sw/core/h2d_protocol.h (the same format the board code uses).

arguments
    datFile (1,1) string = "test_vectors.dat"
    boardIP (1,1) string = "127.0.0.1"
    opts.Port           (1,1) double  = 5001
    opts.PairsPerPacket (1,1) double  = 180
    opts.TimeoutSec     (1,1) double  = 0.5
    opts.MaxRetries     (1,1) double  = 3
    opts.TestBadPackets (1,1) logical = true
end

MAGIC = uint32(0x31443248);          % "H2D1"
FLAG_LAST = uint16(1);
P = opts.PairsPerPacket;
if P < 1 || P > 180 || P ~= round(P)
    error("h2d_host:pairs", "PairsPerPacket must be an integer 1..180");
end

%% 1. Read the .dat file
fid = fopen(datFile, "r");
if fid < 0
    error("h2d_host:open", "Cannot open %s", datFile);
end
C = textscan(fid, "%u32 %u32", "CommentStyle", "#");
fclose(fid);
A = C{1};  B = C{2};
N = numel(A);
if N == 0 || numel(B) ~= N
    error("h2d_host:data", "Bad .dat file: %d A values, %d B values", numel(A), numel(B));
end

%% 2. Golden reference (computed independently of the board code)
full   = uint64(A) + uint64(B);
gSum   = uint32(bitand(full, uint64(0xFFFFFFFF)));
gCarry = full > uint64(0xFFFFFFFF);                              % unsigned overflow
s64    = int64(typecast(A, "int32")) + int64(typecast(B, "int32"));
gOvf   = s64 > int64(intmax("int32")) | s64 < int64(intmin("int32"));   % signed overflow

%% 3. Open the UDP socket
net = openNet(boardIP, opts.Port);
cleanup = onCleanup(@() net.close());
fprintf("h2d_host: %d pairs, %d per packet, board %s:%d (%s)\n", ...
        N, P, boardIP, opts.Port, net.kind);

%% 4. Send all data, packet by packet
nPk = ceil(N / P);
correct = 0; wrong = 0; missing = 0; badReplies = 0;
retries = 0; lostPackets = 0; stray = 0;
firstErrors = strings(0);

tStart = tic;
for k = 1:nPk
    idx   = (k-1)*P + 1 : min(k*P, N);
    cnt   = numel(idx);
    id    = uint32(k);
    flags = uint16(0);
    if k == nPk, flags = FLAG_LAST; end

    ab  = [A(idx).'; B(idx).'];                 % 2 x cnt: A1 B1 A2 B2 ... after (:)
    pkt = [header(MAGIC, id, cnt, flags), typecast(ab(:).', "uint8")];

    [reply, nRetry, nStray] = sendAndWait(net, pkt, id, opts.TimeoutSec, opts.MaxRetries);
    retries = retries + nRetry;  stray = stray + nStray;

    if isempty(reply)
        lostPackets = lostPackets + 1;
        missing = missing + cnt;
        firstErrors = noteErr(firstErrors, sprintf("packet %d: no reply after %d tries", k, opts.MaxRetries + 1));
        continue
    end

    [ok, why, rs] = parseReply(reply, MAGIC, id, cnt, flags);
    if ~ok
        badReplies = badReplies + 1;
        wrong = wrong + cnt;
        firstErrors = noteErr(firstErrors, sprintf("packet %d: bad reply (%s)", k, why));
        continue
    end

    good = rs.sum(:) == gSum(idx) & rs.carry(:) == gCarry(idx) & rs.ovf(:) == gOvf(idx);
    correct = correct + nnz(good);
    wrong   = wrong + nnz(~good);
    for j = find(~good).'
        i = idx(j);
        firstErrors = noteErr(firstErrors, sprintf( ...
            "pair %d: %u+%u -> got sum=%u c=%d v=%d, expected sum=%u c=%d v=%d", ...
            i, A(i), B(i), rs.sum(j), rs.carry(j), rs.ovf(j), gSum(i), gCarry(i), gOvf(i)));
    end
end
elapsed = toc(tStart);

%% 5. Deliberately broken packets (the board must reject them)
badTests = struct("name", {}, "pass", {});
if opts.TestBadPackets
    badTests = runBadPacketTests(net, MAGIC, opts.TimeoutSec);
end

%% 6. Summary
R = struct();
R.pairs = N;              R.packets = nPk;
R.correct = correct;      R.wrong = wrong;          R.missing = missing;
R.badReplies = badReplies; R.retries = retries;     R.lostPackets = lostPackets;
R.strayReplies = stray;   R.seconds = elapsed;
R.pairsPerSec = N / elapsed;  R.packetsPerSec = nPk / elapsed;
R.badPacketTests = badTests;
R.firstErrors = firstErrors;
R.pass = correct == N && wrong == 0 && missing == 0 && badReplies == 0 && ...
         all([badTests.pass]);

fprintf("\n================ RESULT ================\n");
fprintf("pairs     : %d correct, %d wrong, %d missing (of %d)\n", correct, wrong, missing, N);
fprintf("packets   : %d sent, %d retries, %d lost, %d bad replies, %d stray replies\n", ...
        nPk, retries, lostPackets, badReplies, stray);
fprintf("speed     : %.0f pairs/s, %.0f packets/s (%.3f s)\n", R.pairsPerSec, R.packetsPerSec, elapsed);
for t = badTests
    fprintf("bad packet: %-34s %s\n", t.name, passFail(t.pass));
end
for e = firstErrors
    fprintf("  error: %s\n", e);
end
fprintf("OVERALL   : %s\n", passFail(R.pass));
fprintf("========================================\n");
end

%% ===================== helpers =====================

function h = header(magic, id, count, flags)
% 12-byte header, little-endian (typecast on Windows/x86 is little-endian).
h = [typecast(uint32(magic), "uint8"), typecast(uint32(id), "uint8"), ...
     typecast(uint16(count), "uint8"), typecast(uint16(flags), "uint8")];
end

function [reply, nRetry, nStray] = sendAndWait(net, pkt, id, timeout, maxRetries)
% Stop-and-wait: send, wait for the reply with this packet ID, resend on timeout.
reply = []; nRetry = 0; nStray = 0;
for attempt = 0:maxRetries
    if attempt > 0, nRetry = nRetry + 1; end
    net.send(pkt);
    t0 = tic;
    while toc(t0) < timeout
        b = net.recv(timeout - toc(t0));
        if isempty(b), break; end
        if numel(b) >= 8 && typecast(b(5:8), "uint32") == id
            reply = b;
            return
        end
        nStray = nStray + 1;     % late reply to an earlier try, or not ours: ignore
    end
end
end

function [ok, why, rs] = parseReply(b, magic, id, count, flags)
% Check a data reply completely; on success rs has fields sum, carry, ovf.
ok = false; rs = struct();
if numel(b) < 12,                                  why = "shorter than header"; return; end
if typecast(b(1:4), "uint32") ~= magic,            why = "wrong magic";         return; end
if typecast(b(5:8), "uint32") ~= id,               why = "wrong packet ID";     return; end
rCount = typecast(b(9:10), "uint16");
rFlags = typecast(b(11:12), "uint16");
status = bitshift(rFlags, -8);
if status ~= 0,                                    why = sprintf("status %d", status); return; end
if rCount ~= count,                                why = sprintf("count %d, expected %d", rCount, count); return; end
if bitand(rFlags, uint16(1)) ~= bitand(flags, uint16(1)), why = "LAST flag not echoed"; return; end
if numel(b) ~= 12 + 8*double(count),               why = sprintf("length %d", numel(b)); return; end

items = reshape(b(13:end), 8, []);                 % one column per result
fl    = items(5, :);
if any(bitand(fl, uint8(252))) || any(items(6:8, :), "all")
    why = "unused result bits not zero"; return;
end
rs.sum   = typecast(reshape(items(1:4, :), 1, []), "uint32");
rs.carry = bitand(fl, uint8(1)) > 0;
rs.ovf   = bitand(fl, uint8(2)) > 0;
ok = true; why = "";
end

function tests = runBadPacketTests(net, magic, timeout)
% Each broken packet must come back with the right error status (or no reply at all
% for a packet too short to carry a packet ID).
fprintf("h2d_host: sending deliberately broken packets...\n");
one = zeros(1, 8, "uint8");
cases = {
  % name                                  packet                                              expected status (-1 = no reply)
  "wrong magic       -> status 1",  [header(uint32(0xDEADBEEF), 900001, 1, 0), one],           1
  "count 0           -> status 2",   header(magic, 900002, 0, 0),                              2
  "count 181         -> status 2",  [header(magic, 900003, 181, 0), zeros(1, 181*8, "uint8")], 2
  "length mismatch   -> status 3",  [header(magic, 900004, 2, 0), one],                        3
  "8-byte packet     -> no reply",   zeros(1, 8, "uint8"),                                     -1
};
tests = struct("name", {}, "pass", {});
for c = 1:size(cases, 1)
    [name, pkt, expected] = cases{c, :};
    if expected < 0
        net.send(pkt);
        b = net.recv(timeout);
        pass = isempty(b);
    else
        id = typecast(pkt(5:8), "uint32");
        b = sendAndWait(net, pkt, id, timeout, 1);
        pass = numel(b) == 12 && typecast(b(9:10), "uint16") == 0 && ...
               bitshift(typecast(b(11:12), "uint16"), -8) == expected;
    end
    tests(end+1) = struct("name", name, "pass", pass); %#ok<AGROW>
end
end

function net = openNet(ip, port)
% UDP socket. Uses udpport (Instrument Control Toolbox) if available,
% otherwise Java's DatagramSocket, which is built into MATLAB.
if ~isempty(which("udpport")) && license("test", "Instrument_Control_Toolbox")
    u = udpport("datagram", "IPV4");
    net.kind  = "udpport";
    net.send  = @(bytes) write(u, uint8(bytes), "uint8", ip, port);
    net.recv  = @(t) udpRecv(u, t);
    net.close = @() delete(u);
else
    s = java.net.DatagramSocket();
    addr = java.net.InetAddress.getByName(char(ip));
    net.kind  = "java DatagramSocket";
    net.send  = @(bytes) s.send(java.net.DatagramPacket( ...
                    typecast(uint8(bytes), "int8"), numel(bytes), addr, port));
    net.recv  = @(t) javaRecv(s, t);
    net.close = @() s.close();
end
end

function b = udpRecv(u, t)
% Wait up to t seconds for one datagram; [] on timeout.
t0 = tic;
while u.NumDatagramsAvailable == 0
    if toc(t0) >= t, b = []; return; end
    pause(0.001);
end
d = read(u, 1, "uint8");
b = uint8(d.Data(:).');
end

function b = javaRecv(s, t)
% Wait up to t seconds for one datagram; [] on timeout.
s.setSoTimeout(int32(max(1, round(t * 1000))));
p = java.net.DatagramPacket(zeros(1, 2048, "int8"), 2048);
try
    s.receive(p);
catch err
    if contains(err.message, "SocketTimeout")
        b = []; return;
    end
    rethrow(err);
end
data = p.getData();
b = typecast(int8(data(1:p.getLength())).', "uint8");
end

function list = noteErr(list, msg)
if numel(list) < 10, list(end+1) = string(msg); end
end

function s = passFail(tf)
if tf, s = "PASS"; else, s = "FAIL"; end
end
