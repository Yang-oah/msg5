# Msg5 Extraction Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Decode LTE Msg5 (RRC Connection Setup Complete, uplink PUSCH) by reusing the existing `msg3/` decode core, delivered standalone first then integrated into `Run_Full_Auto_Msg1_Msg3.m`.

**Architecture:** Msg5 is an uplink PUSCH identical in channel structure to Msg3. A thin `msg5/` wrapper layer sets Msg5-specific parameters (later timing anchor via SFN/subframe delta from Msg1, C-RNTI scrambling, DCI-0 grant, larger TBS) and then calls the unchanged `decodeMsg3ManualConfig`. Phase 1 builds + verifies the decoder in isolation on synthetic PUSCH; Phase 2 wires it into the auto pipeline only after Phase 1 passes.

**Tech Stack:** MATLAB + LTE System Toolbox (`lteULSCH`, `ltePUSCH`, `ltePUSCHDRS`, `lteSCFDMAModulate`, `lteTBS`, `ltePUSCHDecode`, `lteULSCHDecode`). Tests are standalone `.m` scripts that `assert` and print `PASS`; run them from the MATLAB command window.

## Global Constraints

- MATLAB LTE System Toolbox is required for all decode/encode functions — copied verbatim from spec.
- `msg3/` code is **not edited** in any task; Msg5 reuses it via wrappers — copied verbatim from spec.
- IQ binary format: interleaved `float32` `[I0 Q0 I1 Q1 ...]`, 8 bytes/complex sample, 0-based offset (matches `utils/readIQBlock.m`).
- `detFs` must equal `lteSCFDMAModulate` SamplingRate for the chosen `NULRB` (NULRB=50 → 15.36 MHz).
- New Msg5 schedule params live under `cfg.msg5.*`; the wrapper maps them into the reused `cfg.msg3.*` fields. No `msg3/` function gains a new field lookup.
- Phase 2 starts only after Phase 1 synthetic verification passes (CRC pass + exact bit match).

---

# PHASE 1 — Standalone Msg5 decoder + synthetic verification

### Task 1: `calcMsg5StartSample` — Msg5 timing delay from the Msg1 anchor

**Files:**
- Create: `msg5/calcMsg5StartSample.m`
- Test: `msg5/tests/test_calcMsg5StartSample.m`

**Interfaces:**
- Consumes: `cfg.msg1.frame`, `cfg.msg1.subframe`, `cfg.msg5.frame`, `cfg.msg5.subframe` (integers).
- Produces: `[delayMs, biasDetSamples, dbg] = calcMsg5StartSample(cfg)` where `delayMs` (double, ms) goes into `cfg.msg3.delayMs`, `biasDetSamples` (double, default 0), `dbg` (struct with `.frameDelta`, `.delayMs`).

- [ ] **Step 1: Write the failing test**

Create `msg5/tests/test_calcMsg5StartSample.m`:

```matlab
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
```

- [ ] **Step 2: Run test to verify it fails**

Run in MATLAB: `test_calcMsg5StartSample`
Expected: error `Undefined function 'calcMsg5StartSample'`.

- [ ] **Step 3: Write minimal implementation**

Create `msg5/calcMsg5StartSample.m`:

```matlab
function [delayMs, biasDetSamples, dbg] = calcMsg5StartSample(cfg)
% calcMsg5StartSample  Msg5 timing delay relative to the Msg1 IQ anchor.
%
%   [delayMs, biasDetSamples, dbg] = calcMsg5StartSample(cfg)
%
%   Msg5 (RRC Connection Setup Complete) is anchored off the SAME Msg1 IQ
%   detection used for Msg3, with a delay derived from the eNB SFN/subframe
%   deltas in the MAC log (more principled than a fixed nominal delay because
%   the Msg1->Msg5 gap varies per event).
%
%       delayMs = mod(msg5_frame - msg1_frame, 1024)*10 + (msg5_sf - msg1_sf)
%
%   The returned delayMs is placed into cfg.msg3.delayMs; the existing
%   calcMsg3StartSample (called inside decodeMsg3ManualConfig) then applies
%   the Msg1 anchor, TA advance and bias. biasDetSamples is 0 here (timing
%   bias stays a search-config concern).
%
%   Required cfg fields:
%     cfg.msg1.frame, cfg.msg1.subframe   Msg1 SFN / subframe (from MAC CSV)
%     cfg.msg5.frame, cfg.msg5.subframe   Msg5 SFN / subframe (from MAC CSV)

frameDelta = mod(double(cfg.msg5.frame) - double(cfg.msg1.frame), 1024);
delayMs    = frameDelta*10 + (double(cfg.msg5.subframe) - double(cfg.msg1.subframe));

biasDetSamples = 0;
dbg.frameDelta = frameDelta;
dbg.delayMs    = delayMs;
end
```

- [ ] **Step 4: Run test to verify it passes**

Run in MATLAB: `test_calcMsg5StartSample`
Expected: `PASS test_calcMsg5StartSample`.

- [ ] **Step 5: Commit**

```bash
git add msg5/calcMsg5StartSample.m msg5/tests/test_calcMsg5StartSample.m
git commit -m "feat: add calcMsg5StartSample timing-delay helper"
```

---

### Task 2: `buildMsg5ManualConfig` — Msg5 defaults on top of the Msg3 config

**Files:**
- Create: `msg5/buildMsg5ManualConfig.m`
- Test: `msg5/tests/test_buildMsg5ManualConfig.m`

**Interfaces:**
- Consumes: `buildMsg3ManualConfig()` from `msg3/` (returns the base cfg struct).
- Produces: `cfg = buildMsg5ManualConfig()` — same struct shape as the Msg3 cfg, PLUS `cfg.msg1.frame`, `cfg.msg1.subframe`, `cfg.msg5.frame`, `cfg.msg5.subframe`, `cfg.msg5.rbStart`, `cfg.msg5.rbCount`, `cfg.msg5.mcs`, `cfg.msg5.riv`; with `cfg.decode.maxTbs=2048` and `cfg.search.halfWidthSamples=4800`.

- [ ] **Step 1: Write the failing test**

Create `msg5/tests/test_buildMsg5ManualConfig.m`:

```matlab
function test_buildMsg5ManualConfig()
addpath(fullfile(fileparts(mfilename('fullpath')), '..'));        % msg5/
addpath(fullfile(fileparts(mfilename('fullpath')), '..', '..', 'msg3'));
cfg = buildMsg5ManualConfig();
ok = true;
% Msg5-specific additions exist
ok = ok && isfield(cfg.msg1,'frame') && isfield(cfg.msg1,'subframe');
ok = ok && isfield(cfg.msg5,'frame') && isfield(cfg.msg5,'subframe');
ok = ok && isfield(cfg.msg5,'rbStart') && isfield(cfg.msg5,'rbCount');
ok = ok && isfield(cfg.msg5,'mcs') && isfield(cfg.msg5,'riv');
% Msg5 default overrides applied
ok = ok && (cfg.decode.maxTbs >= 2048);
ok = ok && (cfg.search.halfWidthSamples >= 4800);
% Base Msg3 shape preserved (sample of required fields)
ok = ok && isfield(cfg,'binFile') && isfield(cfg,'NULRB') && isfield(cfg.rar,'taCmd');
if ok, fprintf('PASS test_buildMsg5ManualConfig\n');
else   error('FAIL test_buildMsg5ManualConfig'); end
end
```

- [ ] **Step 2: Run test to verify it fails**

Run in MATLAB: `test_buildMsg5ManualConfig`
Expected: error `Undefined function 'buildMsg5ManualConfig'`.

- [ ] **Step 3: Write minimal implementation**

Create `msg5/buildMsg5ManualConfig.m`:

```matlab
function cfg = buildMsg5ManualConfig()
% buildMsg5ManualConfig  Msg5 (RRC Connection Setup Complete) decoder config.
%
%   cfg = buildMsg5ManualConfig()
%
%   Starts from the Msg3 config defaults (so the reused msg3/ decode functions
%   accept the struct verbatim) and applies Msg5-specific overrides:
%     - larger maxTbs (Msg5 carries the NAS payload, larger than Msg3)
%     - wider timing search window (the Msg1->Msg5 gap is longer, more drift)
%     - Msg5 schedule fields under cfg.msg5.* (mapped into cfg.msg3.* by
%       decodeMsg5ManualConfig)
%     - Msg1 SFN/subframe fields (needed by calcMsg5StartSample)
%
%   Fill required fields then call decodeMsg5ManualConfig:
%     cfg = buildMsg5ManualConfig();
%     cfg.binFile        = 'capture.bin';
%     cfg.rawFs = 30.72e6; cfg.detFs = 15.36e6; cfg.NULRB = 50;
%     cfg.NCellID = 153;   cfg.RNTI = 0x0C90;   % C-RNTI (= TC-RNTI)
%     cfg.msg1.timeSec   = 2.4553;              % IQ anchor (Stage A CSV)
%     cfg.msg1.frame     = 228; cfg.msg1.subframe = 9;
%     cfg.msg5.frame     = 240; cfg.msg5.subframe = 3;
%     cfg.msg5.rbStart   = 2;   cfg.msg5.rbCount  = 3;  cfg.msg5.mcs = 4;
%     cfg.rar.taCmd      = 48;                  % cumulative TA if known
%     result = decodeMsg5ManualConfig(cfg);

cfg = buildMsg3ManualConfig();   % base Msg3 defaults (msg3/ on path)

% ---- Msg1 SFN/subframe (required for calcMsg5StartSample) ----------------
cfg.msg1.frame    = NaN;   % Msg1 SFN     (MAC CSV: msg1_frame)
cfg.msg1.subframe = NaN;   % Msg1 subframe (MAC CSV: msg1_subframe)

% ---- Msg5 schedule (required) --------------------------------------------
cfg.msg5.frame    = NaN;   % Msg5 SFN      (MAC CSV: msg5_target_frame)
cfg.msg5.subframe = NaN;   % Msg5 subframe (MAC CSV: msg5_target_subframe)
cfg.msg5.rbStart  = 0;     % UL grant RB start (MAC CSV: msg5_rb_start)
cfg.msg5.rbCount  = 1;     % UL grant RB count (MAC CSV: msg5_rb_count)
cfg.msg5.mcs      = 0;     % MCS index (MAC CSV: msg5_mcs)
cfg.msg5.riv      = NaN;   % optional RIV; if finite, overrides rbStart/rbCount

% ---- Msg5 decode overrides -----------------------------------------------
cfg.decode.maxTbs          = 2048;  % Msg5 + NAS payload exceeds the Msg3 512 cap
cfg.search.halfWidthSamples = 4800; % wider window absorbs Msg1->Msg5 timing drift
end
```

- [ ] **Step 4: Run test to verify it passes**

Run in MATLAB: `test_buildMsg5ManualConfig`
Expected: `PASS test_buildMsg5ManualConfig`.

- [ ] **Step 5: Commit**

```bash
git add msg5/buildMsg5ManualConfig.m msg5/tests/test_buildMsg5ManualConfig.m
git commit -m "feat: add buildMsg5ManualConfig defaults"
```

---

### Task 3: `decodeMsg5ManualConfig` + synthetic PUSCH round-trip verification

This is the core task: the wrapper that maps Msg5 params into the reused Msg3
decode core, verified end-to-end by encoding a known PUSCH, writing it to a
temp `.bin`, and asserting the decoder recovers the exact bits with CRC pass.

**Files:**
- Create: `msg5/decodeMsg5ManualConfig.m`
- Test: `msg5/tests/test_msg5_synthetic.m`

**Interfaces:**
- Consumes: `buildMsg5ManualConfig()` (Task 2), `calcMsg5StartSample()` (Task 1), `decodeMsg3ManualConfig()` from `msg3/`, `readIQBlock` from `utils/`.
- Produces: `result = decodeMsg5ManualConfig(cfg)` returning the same result struct as `decodeMsg3ManualConfig` (`.decode_ok`, `.decoded_bits`, `.decoded_hex`, `.best_corr`, `.best_decode_tbs`, `.best_decode_delta`, ...).

- [ ] **Step 1: Write the failing test**

Create `msg5/tests/test_msg5_synthetic.m`:

```matlab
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
```

- [ ] **Step 2: Run test to verify it fails**

Run in MATLAB: `test_msg5_synthetic`
Expected: error `Undefined function 'decodeMsg5ManualConfig'`.

- [ ] **Step 3: Write minimal implementation**

Create `msg5/decodeMsg5ManualConfig.m`:

```matlab
function result = decodeMsg5ManualConfig(cfg)
% decodeMsg5ManualConfig  Decode LTE Msg5 (RRC Connection Setup Complete).
%
%   result = decodeMsg5ManualConfig(cfg)
%
%   Msg5 is an uplink PUSCH structurally identical to Msg3, so this is a thin
%   wrapper: it maps the Msg5 schedule (cfg.msg5.*) and timing into the fields
%   the Msg3 decode core consumes (cfg.msg3.*), then calls the unchanged
%   decodeMsg3ManualConfig. All Msg3 rescues (NSubframe / NCellID / RNTI / CFO)
%   are available unchanged.
%
%   Build cfg with buildMsg5ManualConfig(); see that file for required fields.

% ---- Map Msg5 schedule into the reused cfg.msg3.* fields -----------------
cfg.msg3.rbStart = cfg.msg5.rbStart;
cfg.msg3.rbCount = cfg.msg5.rbCount;
cfg.msg3.mcs     = cfg.msg5.mcs;
if isfield(cfg.msg5,'riv') && isfinite(cfg.msg5.riv)
    cfg.rar.riv = cfg.msg5.riv;   % decodeMsg3ManualConfig resolves RIV when finite
end

% ---- Msg5 timing: delay from the Msg1 anchor via SFN/subframe delta ------
[delayMs, biasDet] = calcMsg5StartSample(cfg);
cfg.msg3.delayMs          = delayMs;
cfg.msg3.frame            = cfg.msg5.frame;     % informational (anchor uses delay)
cfg.msg3.subframe         = cfg.msg5.subframe;
cfg.search.biasDetSamples = cfg.search.biasDetSamples + biasDet;

% ---- Reuse the Msg3 decode core unchanged --------------------------------
result = decodeMsg3ManualConfig(cfg);
end
```

- [ ] **Step 4: Run test to verify it passes**

Run in MATLAB: `test_msg5_synthetic`
Expected: `PASS test_msg5_synthetic (TBS=..., corr=0.9xx, delta=+0)`.
If CRC does not pass, confirm: (a) `detFs` matches `lteSCFDMAModulate` SamplingRate for NULRB=50 (15.36 MHz), (b) `result.best_corr` is high (signal found → timing OK) vs low (timing/anchor bug).

- [ ] **Step 5: Commit**

```bash
git add msg5/decodeMsg5ManualConfig.m msg5/tests/test_msg5_synthetic.m
git commit -m "feat: add decodeMsg5ManualConfig with synthetic round-trip test"
```

---

### Task 4: `Run_Manual_Msg5.m` — standalone single-event harness

**Files:**
- Create: `Run_Manual_Msg5.m`
- Reference pattern: `Run_Manual_Msg3_Params.m`

**Interfaces:**
- Consumes: `buildMsg5ManualConfig()`, `decodeMsg5ManualConfig()`.
- Produces: console output of one Msg5 decode (hex, corr, delta, TBS). No automated test — verified by running on the synthetic `.bin` from Task 3 and (later) a real `.bin`.

- [ ] **Step 1: Write the script**

Create `Run_Manual_Msg5.m`:

```matlab
%% Run_Manual_Msg5  Standalone single-event Msg5 decode harness.
%  Fill the USER CONFIG block for ONE event and run. Mirrors
%  Run_Manual_Msg3_Params.m. Uses an existing Msg1 IQ anchor time.
clear; clc;
thisDir = fileparts(mfilename('fullpath'));
addpath(fullfile(thisDir, 'msg5'), fullfile(thisDir, 'msg3'), fullfile(thisDir, 'utils'));

%% ===================== USER CONFIG =====================
cfg = buildMsg5ManualConfig();

% [A] Files / radio
cfg.binFile = '';            % path to float32 IQ .bin
cfg.rawFs   = 30.72e6;
cfg.detFs   = 15.36e6;       % must match SamplingRate for NULRB
cfg.NULRB   = 50;

% [B] Cell / UE identity
cfg.NCellID = 0;             % PCI
cfg.RNTI    = 0;             % C-RNTI (= TC-RNTI / rar_rnti_hex), decimal

% [C] Msg1 anchor (from Stage A CSV) + SFN/subframe (from MAC log)
cfg.msg1.timeSec  = NaN;     % IQ-domain Msg1 anchor seconds
cfg.msg1.frame    = NaN;     % msg1_frame
cfg.msg1.subframe = NaN;     % msg1_subframe

% [D] Msg5 schedule (from OAI log / pcap UL grant)
cfg.msg5.frame    = NaN;     % msg5_target_frame
cfg.msg5.subframe = NaN;     % msg5_target_subframe
cfg.msg5.rbStart  = 0;
cfg.msg5.rbCount  = 1;
cfg.msg5.mcs      = 0;
% cfg.msg5.riv    = NaN;     % set instead of rbStart/rbCount if using RIV

% [E] PHY hints (from SIB2 / DCI)
cfg.rar.taCmd          = 0;  % cumulative TA if known, else RAR TA
cfg.dmrs.seqGroup      = 0;
cfg.dmrs.cyclicShift   = 0;
cfg.dmrs.dynCyclicShift = 0; % n_DMRS_2 from DCI-0 (sweep 0:7 below if unknown)

% [F] Rescues (enable if unsure of a parameter)
cfg.rescue.rntiEnable   = false;  cfg.rescue.rntiCandidates = [];
cfg.rescue.ncellIDEnable = false; cfg.rescue.ncellIDRange   = [];

cfg.debug.verbose = true;
%% =======================================================

result = decodeMsg5ManualConfig(cfg);

fprintf('\n==== Msg5 result ====\n');
fprintf('decode_ok : %d\n', result.decode_ok);
fprintf('hex       : %s\n', result.decoded_hex);
fprintf('best_corr : %.4f\n', result.best_corr);
fprintf('delta     : %+d\n', result.best_decode_delta);
fprintf('TBS       : %d\n', result.best_decode_tbs);
```

- [ ] **Step 2: Verify by running on the synthetic bin**

In MATLAB, temporarily point `cfg.binFile` at the `msg5_synth.bin` written by
Task 3 (or just re-run `test_msg5_synthetic` which exercises the same path) and
confirm `decode_ok = 1`. Expected: a non-empty hex and `best_corr > 0.9`.

- [ ] **Step 3: Commit**

```bash
git add Run_Manual_Msg5.m
git commit -m "feat: add Run_Manual_Msg5 standalone decode harness"
```

**PHASE 1 GATE:** Do not start Phase 2 until `test_msg5_synthetic` passes
(CRC pass + exact bit match). This proves the Msg5 decoder works before the
auto pipeline is touched.

---

# PHASE 2 — Integrate into the auto pipeline

> Real-data verification (an `rrc_setup_complete=1` capture) happens here when
> available; until then Phase 2 is verified structurally (columns flow through,
> Msg3 path unbroken, Msg5 step runs and tags its outcome).

### Task 5: MAC CSV schema — carry Msg5 columns through job building

**Files:**
- Modify: `Run_Full_Auto_Msg1_Msg3.m` — the MAC CSV template writer (helper near line 591) and `buildDecodeJobs` (line 1112).
- Test: `msg5/tests/test_msg5_jobfields.m`

**Interfaces:**
- Consumes: MAC CSV with optional columns `msg5_target_frame`, `msg5_target_subframe`, `msg5_rb_start`, `msg5_rb_count`, `msg5_mcs`, `msg5_crnti_hex`, and the existing `msg1_frame`, `msg1_subframe`, `timing_offset`.
- Produces: each job row `jr` gains `jr.msg5_frame`, `jr.msg5_subframe`, `jr.msg5_rbStart`, `jr.msg5_rbCount`, `jr.msg5_mcs`, `jr.msg5_crnti_hex` (NaN/"" when the column is absent), plus `jr.msg1_frame`, `jr.msg1_subframe` if not already carried.

- [ ] **Step 1: Write the failing test**

Create `msg5/tests/test_msg5_jobfields.m`:

```matlab
function test_msg5_jobfields()
% Verify buildDecodeJobs surfaces Msg5 columns when present and tolerates
% their absence. Uses a tiny synthetic MAC CSV + detection CSV.
here = fileparts(mfilename('fullpath'));
root = fullfile(here, '..', '..');
addpath(root, fullfile(root,'msg3'), fullfile(root,'utils'));

tmp = tempname; mkdir(tmp);
macCsv = fullfile(tmp, 'mac.csv');
detCsv = fullfile(tmp, 'det.csv');

% Minimal MAC CSV with Msg5 columns
macHdr = ['seq,preamble_index,rar_rnti_hex,msg3_target_frame,msg3_target_subframe,' ...
          'msg3_rb_start,msg1_timestamp,msg1_frame,msg1_subframe,timing_offset,' ...
          'msg5_target_frame,msg5_target_subframe,msg5_rb_start,msg5_rb_count,msg5_mcs'];
macRow = '1,8,0C90,230,2,2,0.0,228,9,48,240,3,2,3,4';
writeLines(macCsv, {macHdr, macRow});

% Minimal detection CSV (one reliable hit for preamble 8) -- align column
% names to what buildDecodeJobs reads from the Stage-A CSV.
detHdr = 'preamble_index,time_sec,timing_score,hit_score,is_reliable_for_msg3';
detRow = '8,2.4553,0.9,0.9,1';
writeLines(detCsv, {detHdr, detRow});

hints = struct('tbs_bits',NaN,'cs',0,'ncellid',88,'cshift_base',0,'seq_group',0);
% Argument order MUST match Run_Full_Auto_Msg1_Msg3.m:1112-1114 -- confirm before running.
[jobs, ~] = buildDecodeJobs(macCsv, macCsv, detCsv, [], [], ...
    false, 50, 30.72e6, 15.36e6, 2, "FDD", hints, 0);

assert(~isempty(jobs), 'no jobs built');
assert(ismember('msg5_frame', jobs.Properties.VariableNames), 'msg5_frame missing');
assert(jobs.msg5_frame(1) == 240, 'msg5_frame value wrong');
assert(jobs.msg5_rbCount(1) == 3, 'msg5_rbCount value wrong');
assert(jobs.msg5_mcs(1) == 4, 'msg5_mcs value wrong');
fprintf('PASS test_msg5_jobfields\n');
end

function writeLines(p, lines)
f = fopen(p,'w'); for i=1:numel(lines), fprintf(f,'%s\n',lines{i}); end; fclose(f);
end
```

> NOTE for implementer: confirm the exact `buildDecodeJobs` argument order and
> the Stage-A detection-CSV column names from `Run_Full_Auto_Msg1_Msg3.m`
> (signature at line 1112-1114; detection columns read inside the function).
> Adjust `detHdr` and the call above to match before running.

- [ ] **Step 2: Run test to verify it fails**

Run in MATLAB: `test_msg5_jobfields`
Expected: FAIL — `msg5_frame missing` (columns not yet surfaced).

- [ ] **Step 3: Add Msg5 (+ Msg1 SFN) fields to the job row**

Open `Run_Full_Auto_Msg1_Msg3.m` and locate where `jr.*` hint fields are set
inside `buildDecodeJobs` (around line 1228, `jr.msg3_hint_tbs_first = ...`).
Add, right after the existing `jr.*` assignments for that row, using the
`toDoubleScalarIfPresent` accessor already defined at line 938:

```matlab
% ---- Msg1 SFN/subframe (carry through for Msg5 anchoring) -------------
jr.msg1_frame      = toDoubleScalarIfPresent(T, rowIdx, 'msg1_frame',    NaN);
jr.msg1_subframe   = toDoubleScalarIfPresent(T, rowIdx, 'msg1_subframe', NaN);
% ---- Msg5 schedule columns (optional; NaN/'' when absent) -------------
jr.msg5_frame      = toDoubleScalarIfPresent(T, rowIdx, 'msg5_target_frame',    NaN);
jr.msg5_subframe   = toDoubleScalarIfPresent(T, rowIdx, 'msg5_target_subframe', NaN);
jr.msg5_rbStart    = toDoubleScalarIfPresent(T, rowIdx, 'msg5_rb_start',        NaN);
jr.msg5_rbCount    = toDoubleScalarIfPresent(T, rowIdx, 'msg5_rb_count',        NaN);
jr.msg5_mcs        = toDoubleScalarIfPresent(T, rowIdx, 'msg5_mcs',             NaN);
jr.msg5_crnti_hex  = stringColOrDefault(T, rowIdx, 'msg5_crnti_hex', "");
```

> Match `T` and `rowIdx` to the actual MAC-table variable and row-index names
> used in that loop. If a value is already carried under a different field name
> (e.g. `jr.msg1_frame` exists), do not duplicate — reuse it.

Add this local helper near `toDoubleScalarIfPresent` (only if no string
accessor already exists in the file):

```matlab
function v = stringColOrDefault(T, rowIdx, colName, defaultVal)
v = defaultVal;
if ismember(colName, T.Properties.VariableNames)
    raw = T.(colName)(rowIdx);
    if ~ismissing(raw) && strlength(string(raw)) > 0
        v = string(raw);
    end
end
end
```

Then extend the MAC CSV template writer (helper near line 591) to append the
Msg5 column names to the emitted header and example row:
`,msg5_target_frame,msg5_target_subframe,msg5_rb_start,msg5_rb_count,msg5_mcs,msg5_crnti_hex`
with matching example values, so a generated template prompts for Msg5 fields.

- [ ] **Step 4: Run test to verify it passes**

Run in MATLAB: `test_msg5_jobfields`
Expected: `PASS test_msg5_jobfields`.

- [ ] **Step 5: Commit**

```bash
git add Run_Full_Auto_Msg1_Msg3.m msg5/tests/test_msg5_jobfields.m
git commit -m "feat: carry Msg5 + Msg1 SFN columns through buildDecodeJobs + CSV template"
```

---

### Task 6: Stage D — run Msg5 decode per event and write `msg5_*` summary columns

**Files:**
- Modify: `Run_Full_Auto_Msg1_Msg3.m` — per-event decode loop (after the Msg3 decode, before `summaryRows(end+1)=...` near line 510), `makeEmptySummaryRow`, and `buildConsoleSummaryTable` (line 1087).

**Interfaces:**
- Consumes: the job row fields from Task 5; the Msg1 anchor seconds for the event (`cfgEffectiveMsg1Sec`, line 1065); `decodeMsg5ManualConfig` (Task 3); `binFile`, `ue`, `rawFs`, `detFs`, `msg3UserHints` from the pipeline scope.
- Produces: summary row fields `msg5_decode_ok` (logical), `msg5_decoded_hex` (string), `msg5_best_corr` (double), `msg5_tbs` (double), `msg5_delta` (double), `msg5_status` (string: `ok` / `crc_fail` / `no_signal` / `skipped_no_schedule`).

- [ ] **Step 1: Add Msg5 fields to the empty summary row**

In `makeEmptySummaryRow` (find it in `Run_Full_Auto_Msg1_Msg3.m`), add:

```matlab
row.msg5_decode_ok   = false;
row.msg5_decoded_hex = "";
row.msg5_best_corr   = 0;
row.msg5_tbs         = 0;
row.msg5_delta       = 0;
row.msg5_status      = "skipped_no_schedule";
```

- [ ] **Step 2: Add the Stage D helper**

Add this local function near `buildMsg3CfgFromJobCfg` (line 749):

```matlab
function sumRow = runStageDMsg5(sumRow, jobRow, binFile, msg1Sec, ue, rawFs, detFs, msg3UserHints)
% Stage D: decode Msg5 for one event if the job carries a Msg5 schedule.
if ~isfield(jobRow,'msg5_frame') || ~isfinite(jobRow.msg5_frame) ...
        || ~isfinite(jobRow.msg5_rbStart) || ~isfinite(jobRow.msg5_mcs)
    sumRow.msg5_status = "skipped_no_schedule";
    return;
end
cfg = buildMsg5ManualConfig();
cfg.binFile = binFile;
cfg.rawFs = rawFs; cfg.detFs = detFs; cfg.NULRB = ue.NULRB;
cfg.duplexMode = char(ue.DuplexMode);
cfg.NCellID = msg3UserHints.ncellid;
% C-RNTI: explicit msg5_crnti_hex if present, else the TC-RNTI used for Msg3.
if isfield(jobRow,'msg5_crnti_hex') && strlength(string(jobRow.msg5_crnti_hex)) > 0
    cfg.RNTI = hex2dec(char(jobRow.msg5_crnti_hex));
else
    cfg.RNTI = sumRow.tc_rnti_dec;        % decimal TC-RNTI already on the row
end
cfg.msg1.timeSec  = msg1Sec;
cfg.msg1.frame    = jobRow.msg1_frame;
cfg.msg1.subframe = jobRow.msg1_subframe;
cfg.msg5.frame    = jobRow.msg5_frame;
cfg.msg5.subframe = jobRow.msg5_subframe;
cfg.msg5.rbStart  = jobRow.msg5_rbStart;
cfg.msg5.rbCount  = jobRow.msg5_rbCount;
cfg.msg5.mcs      = jobRow.msg5_mcs;
cfg.dmrs.seqGroup    = msg3UserHints.seq_group;
cfg.dmrs.cyclicShift = msg3UserHints.cs;
cfg.rar.taCmd        = jobRow.timing_offset;   % cumulative TA proxy
cfg.debug.verbose    = false;

r = decodeMsg5ManualConfig(cfg);
sumRow.msg5_decode_ok   = r.decode_ok;
sumRow.msg5_decoded_hex = string(r.decoded_hex);
sumRow.msg5_best_corr   = r.best_corr;
sumRow.msg5_tbs         = r.best_decode_tbs;
sumRow.msg5_delta       = r.best_decode_delta;
if r.decode_ok,           sumRow.msg5_status = "ok";
elseif r.best_corr > 0.7, sumRow.msg5_status = "crc_fail";
else                      sumRow.msg5_status = "no_signal";
end
end
```

> NOTE for implementer: confirm `sumRow.tc_rnti_dec` exists (the summary row
> already stores the TC-RNTI for Msg3 — reuse that field; if it is stored as
> hex string `tc_rnti_hex`, convert with `hex2dec`). Confirm
> `jobRow.timing_offset`, `jobRow.msg1_frame`, `jobRow.msg1_subframe` are
> present (added in Task 5). Confirm the Msg1-anchor accessor name
> `cfgEffectiveMsg1Sec` and its argument.

- [ ] **Step 3: Call Stage D in the per-event loop**

In the per-event loop, immediately before `summaryRows(end+1,1) = sumRow;`
(line ~510), add (matching the loop's real variable names for the job row,
selected cfg, and bin path):

```matlab
sumRow = runStageDMsg5(sumRow, jobs(rowIdx,:), binFile, ...
    cfgEffectiveMsg1Sec(selectedCfg), ue, rawFs, detFs, msg3UserHints);
```

- [ ] **Step 4: Show Msg5 in the console summary**

In `buildConsoleSummaryTable` (line 1087), add `summaryT.msg5_status` and
`summaryT.msg5_decode_ok` to the table construction and the column-name list so
each event prints its Msg5 outcome alongside Msg3.

- [ ] **Step 5: Verify Msg3 path unbroken + Msg5 tagging**

Run the existing pipeline on a capture/CSV WITHOUT Msg5 columns: confirm it
runs unchanged and every row shows `msg5_status = skipped_no_schedule`. Then on
a CSV WITH Msg5 columns pointed at the synthetic bin (reuse Task 3 fixture),
confirm `msg5_*` columns populate and the summary CSV contains them.

- [ ] **Step 6: Commit**

```bash
git add Run_Full_Auto_Msg1_Msg3.m
git commit -m "feat: add Stage D Msg5 decode + msg5_* summary columns"
```

---

### Task 7: pcap extractor — emit Msg5 grant columns

**Files:**
- Modify: `Pcap_To_Msg3_Csv.m` and/or `Extract_Lte_Config_From_Pcap.m`.

**Interfaces:**
- Consumes: the OAI MAC-LTE pcap / log already parsed for Msg3 fields.
- Produces: the written CSV gains `msg5_target_frame`, `msg5_target_subframe`, `msg5_rb_start`, `msg5_rb_count`, `msg5_mcs`, `msg5_crnti_hex` columns (filled where extractable, blank otherwise).

- [ ] **Step 1: Locate the Msg5/RRC-Setup-Complete event in the parser**

Open `Extract_Lte_Config_From_Pcap.m` and find where Msg3 / RAR / Msg4 events
are parsed. The MAC CSV already tracks `msg4_gen_frame` and
`rrc_setup_complete`, so the RRC-Setup-Complete event boundary is already
located. Identify the UL-grant fields for the first UL PUSCH PDU after Msg4
contention resolution (DCI-0: RB allocation/RIV, MCS, subframe).

> NOTE for implementer: exact field names depend on the pcap dissector and the
> OAI build. This MUST be confirmed against a REAL capture (the
> `rrc_setup_complete=1` recording the user will provide). Until then, add the
> columns and populate the unambiguous ones; leave the rest blank for manual
> fill (same pattern as the existing Msg3 template flow).

- [ ] **Step 2: Add the Msg5 columns to the emitted table**

Add the six `msg5_*` columns to the table/struct that `Pcap_To_Msg3_Csv.m`
writes, populated from the Step-1 fields. Where a value is not extractable,
write empty so the user can fill it (the pipeline treats empty as "skip Msg5").

- [ ] **Step 3: Verify against a real capture (deferred)**

When the user provides an `rrc_setup_complete=1` pcap + bin: run
`Pcap_To_Msg3_Csv` and confirm the `msg5_*` columns populate correctly, then
run the full pipeline and confirm `msg5_status = ok` with a sane hex.

- [ ] **Step 4: Commit**

```bash
git add Pcap_To_Msg3_Csv.m Extract_Lte_Config_From_Pcap.m
git commit -m "feat: extract Msg5 UL-grant columns from pcap"
```

---

## Verification status (to report at delivery)

- Phase 1: **synthetic-verified** — `test_msg5_synthetic` asserts CRC pass +
  exact bit match through the real decode core; timing arithmetic unit-tested.
- Phase 2: **structurally verified** — Msg3 path unbroken, Msg5 columns flow
  through, Stage D tags outcomes; **real-data end-to-end pending** the user's
  `rrc_setup_complete=1` capture.
- State the level reached precisely; do not claim real-data validation until a
  real capture decodes (per the project verification rule).

## Out of scope (from spec)

Msg2/Msg4 decoding; blind Msg5 search; Msg4-time anchoring; PDCCH/DCI-0 blind
decode from IQ; full PUSCH frequency-hopping decode path (v1 assumes hopping
disabled, the common OAI default; confirm against the real config).
