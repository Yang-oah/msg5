function result = decodeMsg3AtCandidate(rxWin, cfoHz, delta, candidate, cfg)
% decodeMsg3AtCandidate  Decode Msg3 at a single timing delta and candidate.
%
%   result = decodeMsg3AtCandidate(rxWin, cfoHz, delta, candidate, cfg)
%
%   Pipeline:
%     1. Extract one subframe from rxWin at (centre + delta)
%     2. Apply CFO compensation
%     3. SC-FDMA demodulate  -> resource grid
%     4. DMRS correlation score  (stored in result.dmrs_corr)
%     5. DMRS-based channel estimation + equalization
%     6. Optional CPE correction (cfg.decode.cpeCompMode)
%     7. Turbo decode for each RV in cfg.decode.rvCandidates
%     8. On CRC pass: optional LCID and TBS sanity gates
%
%   Inputs
%     rxWin     - complex IQ vector at cfg.detFs; centre index = halfWidth+1
%     cfoHz     - CFO estimate in Hz (0 = no correction)
%     delta     - integer timing offset in samples from rxWin centre
%     candidate - struct from makeMsg3Candidate() with .ue and .chs
%     cfg       - config struct from buildMsg3ManualConfig()
%
%   Output fields
%     .crc_ok      logical — true when CRC-passing decode found
%     .bits        decoded bit vector ([] if crc_ok=false)
%     .decoded_hex hex string ('0000...' if crc_ok=false)
%     .tbs         transport block size in bits of accepted decode
%     .rv          redundancy version that passed CRC
%     .dmrs_corr   hybrid DMRS correlation score at this delta
%     .noise       noise power estimate from ltePUSCHDRSEstimate
%     .delta       timing offset used
%     .meta        copy of candidate.meta (ncellID, rbStart, etc.)
%     .error       non-empty string if a hard error occurred

result = makeEmptyResult();
result.delta = delta;
result.meta  = candidate.meta;

detFs  = cfg.detFs;
sf_det = round(detFs / 1000);
halfW  = cfg.search.halfWidthSamples;

% ---- 1. Extract subframe -------------------------------------------------
s1 = halfW + 1 + delta;
e1 = s1 + sf_det - 1;
if s1 < 1 || e1 > numel(rxWin)
    result.error = sprintf('delta=%d places subframe outside rxWin bounds', delta);
    return;
end
rx_sub = rxWin(s1:e1);
rx_sub = rx_sub(:);

% ---- 2. CFO compensation (choose CP-based vs DMRS-based by DMRS corr) -----
% Two CFO sources, neither reliable alone:
%   (a) CP-based lteFrequencyOffset — accurate at high CP SNR, but at low CP
%       SNR (weak/edge Msg3) it returns a bad estimate that smears the data and
%       drops DMRS corr (~0.99 -> ~0.51), failing CRC. This is exactly why
%       strong seqs decoded but weak ones failed at high search-corr.
%   (b) DMRS-based cfoHz from the delta search — reliable when DMRS is strong.
% A *large* CFO error is NOT removed by the hybrid metric's CFO-invariance (it
% smears across symbols), so DMRS corr after demodulation does distinguish a
% bad correction from a good one. Demodulate under each and keep the higher-corr
% signal. Strong seqs still pick the CP-based path; weak seqs fall back to cfoHz.
ultimateCfo = ~isfield(cfg.decode,'ultimateCfoCorrect') || cfg.decode.ultimateCfoCorrect;

rxSubOfficial = [];
if ultimateCfo
    try
        foffExact     = lteFrequencyOffset(candidate.ue, rx_sub);
        rxSubOfficial = lteFrequencyCorrect(candidate.ue, rx_sub, foffExact);
    catch
        rxSubOfficial = [];
    end
end
rxSubDmrs = rx_sub;
if cfoHz ~= 0
    t_vec     = (0:sf_det-1).' / detFs;
    rxSubDmrs = rx_sub .* exp(-1j * 2*pi * cfoHz * t_vec);
end
rx_sub = pickBetterCfoSubframe(rxSubOfficial, rxSubDmrs, candidate.ue, candidate.chs);

% ---- 3. SC-FDMA demodulate -----------------------------------------------
try
    rxGrid = lteSCFDMADemodulate(candidate.ue, rx_sub);
catch ME
    result.error = sprintf('lteSCFDMADemodulate: %s', ME.message);
    return;
end

% ---- 4. DMRS correlation score -------------------------------------------
dmrsIdx = [];  dmrsRef = [];
try
    dmrsIdx = ltePUSCHDRSIndices(candidate.ue, candidate.chs);
    dmrsRef = ltePUSCHDRS(candidate.ue, candidate.chs);
    result.dmrs_corr = dmrsCorrMetric(dmrsRef, rxGrid(dmrsIdx), 'hybrid');
catch ME_dmrs
    result.dmrs_corr = 0;
    result.error = sprintf('DMRS index/ref failed: %s', ME_dmrs.message);
    return;
end

% ---- 5. UL channel estimation (full grid, robust to partial DMRS match) --
try
    [hEst, noiseEst] = lteULChannelEstimate(candidate.ue, candidate.chs, rxGrid);
    if noiseEst <= 0 || ~isfinite(noiseEst)
        noiseEst = max(1e-12, 1e-4 * mean(abs(rxGrid(:)).^2));
    end
    result.noise = noiseEst;
catch ME
    result.error = sprintf('lteULChannelEstimate: %s', ME.message);
    return;
end

% ---- MMSE equalization at PUSCH resource elements ------------------------
try
    puschInd = ltePUSCHIndices(candidate.ue, candidate.chs);
    rxEq     = lteEqualizeMMSE(rxGrid(puschInd), hEst(puschInd), noiseEst);
catch ME
    result.error = sprintf('lteEqualizeMMSE: %s', ME.message);
    return;
end

% ---- 6. CPE correction (post-equalization residual phase) ----------------
% Measure residual common-phase error on the EQUALIZED DMRS (channel removed),
% then de-rotate the equalized data symbols — matching baseline
% applyDmrsCpeCorrection. Applied only when DMRS is reliable (> 0.7) so a
% partial/rescue match cannot inject a random rotation into the data.
if ~strcmpi(cfg.decode.cpeCompMode, 'off') && ~isempty(dmrsIdx) && result.dmrs_corr > 0.7
    try
        rxEq = applyCpePostEq(rxEq, puschInd, rxGrid, hEst, noiseEst, ...
            dmrsIdx, dmrsRef, cfg.decode.cpeCompMode, size(rxGrid));
    catch
        % keep rxEq unchanged on failure
    end
end

% ---- Determine the single TBS for this allocation ------------------------
% Msg3 uses one fixed eNB MCS for the whole recording, so TBS is a single fixed
% value (cfg.decode.tbsHint, e.g. 144) — NOT swept. When no hint is given, fall
% back to the per-modulation TBS table.
if isfinite(cfg.decode.tbsHint) && cfg.decode.tbsHint > 0
    tbsCandidates = cfg.decode.tbsHint;
else
    tbsCandidates = buildTbsCandidates(candidate.ue, candidate.chs);
    if isempty(tbsCandidates)
        result.error = sprintf('no TBS table for nPRB=%d (>10): set msg3UserHints.tbs_bits explicitly', ...
            numel(candidate.chs.PRBSet));
        return;
    end
end

% ---- 7. Turbo decode — codeword via ltePUSCHDecode, TB via lteULSCHDecode -
% ltePUSCHDecode without TrBlkSizes returns rate-matched soft bits (codeword).
% lteULSCHDecode performs turbo decode + CRC with the explicit TBS.
% Descrambling NSubframe is swept independently of the DMRS NSubframe: the
% cyclic-shift PRS can alias so DMRS correlates best at one subframe while the
% true PUSCH scrambling c_init uses another. candidate.ue (DMRS subframe) drives
% demod/equalization; only ltePUSCHDecode/lteULSCHDecode use the decode subframe.
if isfield(cfg.decode,'nsubframeList') && ~isempty(cfg.decode.nsubframeList)
    decNsfList = cfg.decode.nsubframeList(:).';
else
    decNsfList = candidate.ue.NSubframe;
end
% ltePUSCHDecode returns soft LLR bits for the coded sequence; it does NOT
% depend on TBS (TBS only affects lteULSCHDecode's Turbo decode block
% structure).  Compute the codeword once per (decNsf, rv) pair and reuse
% it across all TBS candidates — this gives a 27× speedup on the inner
% loop, which is critical when sweeping the full 27-entry TBS table.
lastDecodeErr = '';
lastTbs       = tbsCandidates(1);
for decNsf = decNsfList
    ueDec           = candidate.ue;
    ueDec.NSubframe = decNsf;
    for rv = cfg.decode.rvCandidates(:).'
        chs_try    = candidate.chs;
        chs_try.RV = rv;
        try
            cw = ltePUSCHDecode(ueDec, chs_try, rxEq);
        catch ME_cw
            lastDecodeErr = sprintf('ltePUSCHDecode(nsf=%d,rv=%d): %s', decNsf, rv, ME_cw.message);
            continue;
        end
        for tbsTarget = tbsCandidates(:).'
            try
                [bits, blkCRC] = lteULSCHDecode(ueDec, chs_try, tbsTarget, cw);
            catch ME_tb
                lastDecodeErr = sprintf('lteULSCHDecode(nsf=%d,rv=%d,tbs=%d): %s', decNsf, rv, tbsTarget, ME_tb.message);
                continue;
            end
            if blkCRC ~= 0
                lastDecodeErr = sprintf('CRC_FAIL(nsf=%d,rv=%d,tbs=%d)', decNsf, rv, tbsTarget);
                lastTbs = tbsTarget;
                continue;
            end

            % ---- 8. Sanity and LCID gates --------------------------------
            tbs = numel(bits);
            if tbs > cfg.decode.maxTbs, continue; end

            % CRC-24A is a linear code: the all-zero bit vector always
            % satisfies the CRC polynomial regardless of TBS.
            if all(bits == 0), continue; end

            if cfg.decode.lcidGateEnable && numel(bits) >= 8
                lcidVal = sum(double(bits(4:8)).' .* [16 8 4 2 1]);
                if cfg.decode.strictMode && (lcidVal ~= cfg.decode.expectedLcid)
                    continue;
                end
            end

            result.crc_ok      = true;
            result.bits        = bits(:);
            result.tbs         = tbs;
            result.rv          = rv;
            result.decoded_hex = string(bits2hex(bits));
            break;
        end  % tbsTarget
        if result.crc_ok, break; end
    end  % rv
    if result.crc_ok, break; end
end  % decNsf

% Decode-level diagnostics are gated behind verbose to keep batch output clean;
% the per-seq summary ([AUTO][FAIL]/[SUCCESS]) already reports best_corr/delta.
% Only the shortened==0 pass prints a high-corr CRC failure (the shortened==1
% pass produces an identical DMRS-corr line — no need to double it).
if result.crc_ok
    if cfg.debug.verbose
        fprintf('  [Decode] OK   delta=%+d  TBS=%d  RV=%d  corr=%.4f  ncellid=%d  rnti=%d  %s\n', ...
            delta, result.tbs, result.rv, result.dmrs_corr, candidate.ue.NCellID, candidate.ue.RNTI, result.decoded_hex);
    end
elseif cfg.debug.verbose && result.dmrs_corr > 0.7 && ~logical(candidate.ue.Shortened)
    % High-corr CRC failure: signal present but a scrambling parameter is wrong.
    fprintf('  [Decode] FAIL(hi-corr) delta=%+d  corr=%.4f  ncellid=%d  rnti=%d  tbs=%d  why="%s"\n', ...
        delta, result.dmrs_corr, candidate.ue.NCellID, candidate.ue.RNTI, lastTbs, lastDecodeErr);
end
end

% =========================================================================
%  Local helpers
% =========================================================================

function tbsList = buildTbsCandidates(~, chs)
% Return TBS candidates consistent with the configured UL grant.
% The ITBS range is restricted by chs.Modulation so that only TBS values
% achievable at the configured modulation order are tried — prevents
% impossible code rates (>1 with QPSK) and structured-garbage false
% positives that would otherwise arise from out-of-range ITBS values.
%   QPSK  → ITBS 0-9    (3GPP 36.213 Table 7.1.7.1-1)
%   16QAM → ITBS 0-15
%   64QAM → ITBS 0-26
switch upper(char(string(chs.Modulation)))
    case {'QPSK', '4QAM'}
        itbsMax = 9;
    case '16QAM'
        itbsMax = 15;
    otherwise    % 64QAM or unknown
        itbsMax = 26;
end
nPRB = numel(chs.PRBSet);
try
    tbsList = arrayfun(@(itbs) lteTBS(nPRB, itbs), 0:itbsMax);
    tbsList = unique(tbsList(tbsList > 0), 'stable');
    return;
catch
end
% Hardcoded fallback: 3GPP TS 36.213 Table 7.1.7.2.1-1, nPRB 1-10.
TBS = [ ...
  16,  24,  32,  40,  56,  72,  88, 104, 120, 136, 144, 176, 208, 224, 256, 280, 328, 336, 376, 408, 440, 488, 520, 552, 584, 616, 680; ...
  32,  56,  72, 104, 120, 144, 176, 224, 256, 296, 328, 376, 440, 488, 552, 600, 632, 696, 776, 840, 904,1000,1064,1128,1192,1256,1384; ...
  56,  88, 144, 176, 208, 224, 256, 328, 392, 456, 504, 584, 680, 744, 840, 904, 968,1064,1160,1288,1384,1544,1608,1736,1800,1864,2024; ...
  88, 144, 176, 224, 256, 328, 392, 472, 536, 616, 680, 776, 904,1000,1128,1224,1288,1416,1544,1736,1864,2024,2152,2280,2408,2536,2792; ...
 120, 176, 208, 256, 328, 424, 488, 568, 648, 744, 840, 968,1096,1224,1352,1480,1544,1736,1864,2088,2216,2408,2600,2728,2984,3112,3368; ...
 152, 208, 256, 328, 408, 504, 600, 712, 808, 936,1032,1192,1352,1480,1672,1800,1928,2152,2344,2600,2792,2984,3112,3368,3624,3752,4008; ...
 176, 232, 296, 376, 488, 600, 712, 840, 968,1096,1224,1384,1544,1736,1992,2152,2280,2600,2792,3112,3368,3624,3880,4136,4392,4584,4968; ...
 208, 280, 328, 424, 552, 680, 808, 968,1096,1256,1384,1608,1800,2024,2280,2472,2600,2984,3240,3624,3880,4136,4392,4648,4968,5160,5544; ...
 224, 296, 376, 488, 600, 776, 936,1096,1256,1416,1544,1800,2024,2280,2536,2728,2984,3368,3624,4008,4264,4584,4968,5160,5544,5736,6200; ...
 256, 328, 424, 536, 680, 872,1032,1224,1416,1544,1736,2024,2280,2536,2856,3112,3240,3752,4008,4584,4776,5160,5544,5992,6200,6456,6968; ...
];
if nPRB >= 1 && nPRB <= size(TBS, 1)
    tbsList = TBS(nPRB, 1:itbsMax+1);
else
    % nPRB > 10 with no lteTBS: restrict to values consistent with the
    % modulation order (≤512 bits covers QPSK Msg3 for typical nPRB).
    tbsList = unique(TBS(TBS <= 512));
    tbsList = tbsList(1:min(numel(tbsList), itbsMax+1));
end
end

function rxSel = pickBetterCfoSubframe(rxOfficial, rxDmrs, ue, chs)
% Return the CFO-corrected subframe (time domain) whose demodulated grid scores
% higher DMRS correlation. rxOfficial may be [] (CP-based estimate unavailable);
% rxDmrs is always provided. On any failure, prefer rxDmrs, then rxOfficial.
    rxSel = rxDmrs;
    if isempty(rxOfficial)
        return;
    end
    try
        di = ltePUSCHDRSIndices(ue, chs);
        dr = ltePUSCHDRS(ue, chs);
        gOff = lteSCFDMADemodulate(ue, rxOfficial);
        gDm  = lteSCFDMADemodulate(ue, rxDmrs);
        cOff = dmrsCorrMetric(dr, gOff(di), 'hybrid');
        cDm  = dmrsCorrMetric(dr, gDm(di),  'hybrid');
        if cOff >= cDm
            rxSel = rxOfficial;   % strong CP SNR: CP-based wins (v8 baseline)
        else
            rxSel = rxDmrs;       % weak CP SNR: CP estimate corrupted the data
        end
    catch
        rxSel = rxDmrs;
    end
end

function r = makeEmptyResult()
r.crc_ok      = false;
r.bits        = [];
r.decoded_hex = '';
r.tbs         = 0;
r.rv          = 0;
r.dmrs_corr   = 0;
r.noise       = NaN;
r.delta       = 0;
r.meta        = struct();
r.error       = '';
end

function rxEq = applyCpePostEq(rxEq, puschInd, rxGrid, hEst, noiseEst, dmrsIdx, dmrsRef, mode, gridSize)
% Post-equalization common-phase-error correction (matches baseline
% applyDmrsCpeCorrection). Equalize the DMRS REs to remove the channel, measure
% the residual phase per DMRS symbol, interpolate to the data-symbol positions,
% and de-rotate the equalized data symbols.
%   'common' — single rotation from the first DMRS symbol's residual phase.
%   'linear' — phase interpolated/extrapolated across DMRS symbol positions.

rxDmrsEq = lteEqualizeMMSE(rxGrid(dmrsIdx), hEst(dmrsIdx), noiseEst);

[~, symDmrs] = ind2sub(gridSize, dmrsIdx(:));
[~, symData] = ind2sub(gridSize, puschInd(:));
uSym = unique(symDmrs.');
if isempty(uSym) || isempty(symData)
    return;
end

ph = zeros(1, numel(uSym));
for ii = 1:numel(uSym)
    m   = (symDmrs == uSym(ii));
    acc = sum(rxDmrsEq(m) .* conj(dmrsRef(m)));
    if abs(acc) < eps
        return;   % degenerate; leave rxEq unchanged
    end
    ph(ii) = angle(acc);
end
ph = unwrap(ph);

if strcmpi(mode, 'common') || numel(uSym) < 2
    phData = ph(1) * ones(size(symData));
else
    phData = interp1(double(uSym), ph, double(symData), 'linear', 'extrap');
end

rxEq = rxEq .* exp(-1j * phData(:));
end
