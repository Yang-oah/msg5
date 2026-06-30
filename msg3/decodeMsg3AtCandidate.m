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
%     .dmrs_corr   noncoherent DMRS correlation score at this delta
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

% ---- 2. CFO compensation -------------------------------------------------
if cfoHz ~= 0
    t_vec  = (0:sf_det-1).' / detFs;
    rx_sub = rx_sub .* exp(-1j * 2*pi * cfoHz * t_vec);
end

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
    result.dmrs_corr = dmrsCorrMetric(dmrsRef, rxGrid(dmrsIdx), 'noncoherent');
catch ME_dmrs
    result.dmrs_corr = 0;
    result.error = sprintf('DMRS index/ref failed: %s', ME_dmrs.message);
    return;
end

% ---- 5. DMRS channel estimation ------------------------------------------
try
    [hEst, noiseEst] = ltePUSCHDRSEstimate(candidate.ue, candidate.chs, rxGrid);
    result.noise = noiseEst;
catch ME
    result.error = sprintf('ltePUSCHDRSEstimate: %s', ME.message);
    return;
end

% ---- 6. Optional CPE correction ------------------------------------------
if ~strcmpi(cfg.decode.cpeCompMode, 'off') && ~isempty(dmrsIdx)
    rxGrid = applyCpe(rxGrid, dmrsIdx, dmrsRef, cfg.decode.cpeCompMode, cfg.NULRB);
    try
        [hEst, noiseEst] = ltePUSCHDRSEstimate(candidate.ue, candidate.chs, rxGrid);
        result.noise = noiseEst;
    catch
    end
end

% ---- Equalize + demodulate PUSCH symbols ----------------------------------
try
    rxSymbols = ltePUSCHDemodulate(candidate.ue, candidate.chs, rxGrid, hEst, noiseEst);
catch ME
    result.error = sprintf('ltePUSCHDemodulate: %s', ME.message);
    return;
end

% ---- Determine TBS -------------------------------------------------------
if isfinite(cfg.decode.tbsHint) && cfg.decode.tbsHint > 0
    tbsTarget = cfg.decode.tbsHint;
else
    try
        tbsTarget = ltePUSCHInfo(candidate.ue, candidate.chs).TBS;
    catch
        tbsTarget = NaN;
    end
end

% ---- 7. Turbo decode — try each RV in order ------------------------------
for rv = cfg.decode.rvCandidates(:).'
    chs_try    = candidate.chs;
    chs_try.RV = rv;
    if ~isnan(tbsTarget)
        chs_try.TrBlkSizes = tbsTarget;
    end
    try
        [bits, blkCRC] = ltePUSCHDecode(candidate.ue, chs_try, rxSymbols);
    catch
        continue;
    end
    if blkCRC ~= 0, continue; end

    % ---- 8. Sanity and LCID gates ----------------------------------------
    tbs = numel(bits);
    if tbs > cfg.decode.maxTbs, continue; end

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
end

if cfg.debug.verbose
    if result.crc_ok
        fprintf('  [Decode] OK   delta=%+d  TBS=%d  RV=%d  corr=%.4f  %s\n', ...
            delta, result.tbs, result.rv, result.dmrs_corr, result.decoded_hex);
    else
        fprintf('  [Decode] FAIL delta=%+d  corr=%.4f  noise=%.3e\n', ...
            delta, result.dmrs_corr, result.noise);
    end
end
end

% =========================================================================
%  Local helpers
% =========================================================================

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

function rxGrid = applyCpe(rxGrid, dmrsIdx, dmrsRef, mode, nULRB)
% Estimate and correct common phase error from DMRS pilots.
% 'common' — single rotation from mean DMRS phase, applied to whole grid.
% 'linear' — per-symbol phase ramp interpolated from DMRS symbol positions.

nSubcarriers = 12 * nULRB;
nSymbols     = 14;

rxDmrs   = rxGrid(dmrsIdx);
phaseErr = angle(rxDmrs ./ dmrsRef);

switch lower(mode)
    case 'common'
        rxGrid = rxGrid * exp(-1j * mean(phaseErr));

    case 'linear'
        % Determine which symbols contain DMRS pilots
        symIdx = mod(floor((dmrsIdx - 1) / nSubcarriers), nSymbols);
        uSyms  = unique(symIdx);

        if numel(uSyms) < 2
            rxGrid = rxGrid * exp(-1j * mean(phaseErr));
            return;
        end

        symPhase = arrayfun(@(s) mean(phaseErr(symIdx == s)), uSyms);
        allSyms  = 0:nSymbols-1;
        ramp     = interp1(double(uSyms), symPhase, allSyms, 'linear', 'extrap');

        for s = 1:nSymbols
            rxGrid(:, s, :) = rxGrid(:, s, :) * exp(-1j * ramp(s));
        end
end
end
