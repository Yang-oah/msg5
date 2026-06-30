function test_calcMsg5StartSample()
% Unit test: Msg5 delay arithmetic (frame delta + SFN wrap).
addpath(fullfile(fileparts(mfilename('fullpath')), '..'));   % msg5/
ok = true;

% Case 1: simple same-frame delta
cfg.msg1.frame = 100; cfg.msg1.subframe = 2;
cfg.msg5.frame = 100; cfg.msg5.subframe = 7;
[delayMs, bias, dbg] = calcMsg5StartSample(cfg);
ok = ok && assertEq(delayMs, 5,  'case1 delayMs');
ok = ok && assertEq(bias,    0,  'case1 bias');
ok = ok && assertEq(dbg.frameDelta, 0, 'case1 frameDelta');

% Case 2: multi-frame delta
cfg.msg1.frame = 100; cfg.msg1.subframe = 8;
cfg.msg5.frame = 103; cfg.msg5.subframe = 1;
[delayMs] = calcMsg5StartSample(cfg);
ok = ok && assertEq(delayMs, 3*10 + (1-8), 'case2 delayMs');   % 23

% Case 3: SFN wrap (msg5 frame < msg1 frame, wrapped past 1023)
cfg.msg1.frame = 1022; cfg.msg1.subframe = 0;
cfg.msg5.frame = 1;    cfg.msg5.subframe = 5;
[delayMs] = calcMsg5StartSample(cfg);
% mod(1 - 1022, 1024) = 3 frames -> 30ms + 5 = 35
ok = ok && assertEq(delayMs, 35, 'case3 wrap delayMs');

if ok, fprintf('PASS test_calcMsg5StartSample\n');
else   error('FAIL test_calcMsg5StartSample'); end
end

function ok = assertEq(got, want, label)
ok = isequal(got, want);
if ~ok, fprintf('  MISMATCH %s: got %g want %g\n', label, got, want); end
end
