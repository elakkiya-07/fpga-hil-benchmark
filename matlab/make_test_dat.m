function make_test_dat(fileName, nPairs, seed)
% MAKE_TEST_DAT  Write a .dat file of A,B pairs for the H2D/D2H adder benchmark.
%
%   make_test_dat                         -> test_vectors.dat, 10000 pairs, seed 1
%   make_test_dat("my.dat", 50000, 7)
%
% File format: lines starting with '#' are comments; every other line is
%   A B
% as unsigned 32-bit decimal numbers (0 .. 4294967295).
%
% The first 7 pairs are corner cases for carry and overflow; the rest are random.

arguments
    fileName (1,1) string = "test_vectors.dat"
    nPairs   (1,1) double {mustBeInteger, mustBePositive} = 10000
    seed     (1,1) double = 1
end

%            A            B             what it tests
corner = uint32([ ...
             5,           3;        ... plain add, no flags
    4294967295,           1;        ... FFFFFFFF+1      -> carry
    2147483647,           1;        ... 7FFFFFFF+1      -> signed overflow
    2147483648,  2147483648;        ... 80000000+80000000 -> carry + overflow
    2147483648,  2147483647;        ... 80000000+7FFFFFFF -> no flags
    4294967295,  4294967295;        ... FFFFFFFF+FFFFFFFF -> carry only
             0,           0]);      %   0+0

rng(seed);
nRand = max(nPairs - size(corner, 1), 0);
% rand*2^32 is in [0, 2^32); floor gives every uint32 value exactly (doubles hold 53 bits).
randPairs = uint32(floor(rand(nRand, 2) * 2^32));

data = [corner; randPairs];
data = data(1:nPairs, :);

fid = fopen(fileName, "w");
if fid < 0
    error("make_test_dat:open", "Cannot create %s", fileName);
end
fprintf(fid, "# H2D/D2H adder test vectors\n");
fprintf(fid, "# format: A B  (unsigned 32-bit decimal)\n");
fprintf(fid, "# pairs: %d   seed: %d\n", nPairs, seed);
fprintf(fid, "%u %u\n", double(data.'));
fclose(fid);

fprintf("make_test_dat: wrote %d pairs to %s\n", nPairs, fileName);
end
