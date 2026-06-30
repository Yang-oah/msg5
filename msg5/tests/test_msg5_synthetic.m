function test_msg5_synthetic()
% Synthetic round-trip: encode a known Msg5-sized PUSCH, embed it in a temp
% .bin at a known sample offset, and assert decodeMsg5ManualConfig recovers
% the exact transport block with CRC pass.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..'));               % msg5/
addpath(fullfile(here, '..', '..', 'msg3')); % msg3/
addpath(fullfile(here, '..', '..', 'utils'));% utils/

rng(7);

% ---- Chosen ground-truth parameters --------------------------------------
NULRB   = 50;          detFs = 15.36e6;   sf_det = round(detFs/1000);  % 15360
NCellID = 88;          RNTI  = 4660;      % 0x1234, plays the C-RNTI role
nsubGT  = 3;           % over-the-air subframe used to build the waveform
rbStart = 2;           rbCount = 3;
itbs    = 5;           % QPSK ITBS -> a clean lteTBS value
TBS     = lteTBS(rbCount, itbs);
trblk   = randi([0 1], TBS, 1);

% ---- Build ue/chs exactly as makeMsg3Candidate would --------------------
ue.NULRB = NULRB; ue.DuplexMode = 'FDD'; ue.NCellID = NCellID; ue.RNTI = RNTI;
ue.NFrame = 0; ue.NSubframe = nsubGT; ue.SeqGroup = 0; ue.CyclicShift = 0;
ue.NTxAnts = 1; ue.CyclicPrefixUL = 'Normal'; ue.Shortened = 0; ue.Hopping = 'Group';
chs.PRBSet = (rbStart:rbStart+rbCount-1).'; chs.Modulation = 'QPSK';
chs.NLayers = 1; chs.RV = 0; chs.Shortened = 0;
chs.CyclicShift = 0; chs.DynCyclicShift = 0; chs.Hopping = 'Off';

% ---- Encode one subframe -------------------------------------------------
cw      = lteULSCH(ue, chs, trblk);          % UL-SCH coded bits (3-arg form;
                                             % coded length G derived from ue/chs grid)
sym     = ltePUSCH(ue, chs, cw);             % PUSCH symbols
drs     = ltePUSCHDRS(ue, chs);              % DMRS
grid    = lteULResourceGrid(ue);
grid(ltePUSCHIndices(ue, chs))    = sym;
grid(ltePUSCHDRSIndices(ue, chs)) = drs;
wave    = lteSCFDMAModulate(ue, grid);       % length == sf_det

% ---- Embed in a buffer at a known offset, add light noise ----------------
delayMs   = 20;                       % Msg1->Msg5 gap for the test
offset    = delayMs * sf_det;         % sample index of subframe start
buf       = zeros(offset + sf_det + 4000, 1);
buf(offset+1 : offset+numel(wave)) = wave;
buf = buf + (1e-3)*(randn(size(buf)) + 1j*randn(size(buf)));

% ---- Write temp .bin (float32 interleaved I,Q) ---------------------------
binPath = fullfile(tempdir, 'msg5_synth.bin');
iq = zeros(2*numel(buf), 1, 'single');
iq(1:2:end) = single(real(buf));
iq(2:2:end) = single(imag(buf));
f = fopen(binPath, 'wb'); fwrite(f, iq, 'float32'); fclose(f);

% ---- Decode --------------------------------------------------------------
cfg = buildMsg5ManualConfig();
cfg.binFile = binPath; cfg.rawFs = detFs; cfg.detFs = detFs; cfg.NULRB = NULRB;
cfg.NCellID = NCellID; cfg.RNTI = RNTI;
cfg.msg1.timeSec = 0; cfg.msg1.frame = 0; cfg.msg1.subframe = 0;
cfg.msg5.frame = delayMs; cfg.msg5.subframe = 0;   % -> delayMs ms, offset samples
cfg.msg5.rbStart = rbStart; cfg.msg5.rbCount = rbCount; cfg.msg5.mcs = 4; % QPSK
cfg.rar.taCmd = 0;
cfg.dmrs.seqGroup = 0; cfg.dmrs.cyclicShift = 0; cfg.dmrs.dynCyclicShift = 0;
cfg.decode.tbsHint = TBS;     % deterministic + fast
cfg.decode.maxTbs  = max(2048, TBS);
cfg.debug.verbose  = false;

result = decodeMsg5ManualConfig(cfg);

assert(result.decode_ok, 'decode_ok was false (CRC never passed)');
assert(isequal(result.decoded_bits(:), trblk(:)), 'decoded bits != transmitted trblk');
fprintf('PASS test_msg5_synthetic (TBS=%d, corr=%.3f, delta=%+d)\n', ...
    result.best_decode_tbs, result.best_corr, result.best_decode_delta);
end
