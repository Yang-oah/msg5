function [bestDelta, corrCurve, dbg] = searchMsg3DeltaByDmrs(rxWin, cfoHz, candidate, cfg)
% searchMsg3DeltaByDmrs  Find best Msg3 timing offset by DMRS correlation.
%
%   [bestDelta, corrCurve, dbg] = searchMsg3DeltaByDmrs(rxWin, cfoHz, candidate, cfg)
%
%   Sweeps integer offsets delta in [-halfWidth, +maxDelta] relative to the
%   centre of rxWin.  For each delta:
%     1. Extract one subframe starting at centre + delta
%     2. Apply CFO compensation (cfoHz)
%     3. SC-FDMA demodulate with candidate.ue
%     4. Compute noncoherent DMRS correlation score
%
%   Returns the delta with the highest correlation.
%
%   Inputs
%     rxWin     - complex IQ vector at cfg.detFs; centre = halfWidth+1
%     cfoHz     - CFO in Hz from estimateMsg3Cfo (0 = no correction)
%     candidate - struct from makeMsg3Candidate() with .ue and .chs
%     cfg       - config struct from buildMsg3ManualConfig()
%
%   Outputs
%     bestDelta - integer sample offset with highest DMRS correlation
%     corrCurve - DMRS correlation score per evaluated delta
%     dbg.deltaVec   vector of evaluated delta values
%     dbg.bestCorr   peak DMRS correlation score
%     dbg.maxDelta   right search boundary actually used

detFs  = cfg.detFs;
sf_det = round(detFs / 1000);
halfW  = cfg.search.halfWidthSamples;

maxDelta = min(halfW, numel(rxWin) - sf_det - halfW);
if maxDelta < -halfW
    error('searchMsg3DeltaByDmrs: rxWin too short (len=%d, need>=%d)', ...
        numel(rxWin), sf_det + 2*halfW);
end
if maxDelta < halfW && cfg.debug.verbose
    fprintf('  [DeltaSearch] right boundary clipped: %+d -> %+d samples\n', halfW, maxDelta);
end

try
    dmrsIdx = ltePUSCHDRSIndices(candidate.ue, candidate.chs);
    dmrsRef = ltePUSCHDRS(candidate.ue, candidate.chs);
catch ME
    error('searchMsg3DeltaByDmrs: DMRS generation failed: %s', ME.message);
end

t_vec  = (0:sf_det-1).' / detFs;
cfoVec = exp(-1j * 2*pi * cfoHz * t_vec);

searchEnabled = isfield(cfg.search, 'enable') && cfg.search.enable;

if ~searchEnabled
    % Fast path: evaluate at delta=0 only (no sweep).
    s1 = halfW + 1;
    e1 = s1 + sf_det - 1;
    if s1 >= 1 && e1 <= numel(rxWin)
        try
            rg = lteSCFDMADemodulate(candidate.ue, rxWin(s1:e1) .* cfoVec);
            c0 = dmrsCorrMetric(dmrsRef, rg(dmrsIdx), 'hybrid');
        catch
            c0 = 0;
        end
    else
        c0 = 0;
    end
    bestDelta = 0;
    corrCurve = c0;
    dbg.deltaVec = 0;
    dbg.bestCorr = c0;
    dbg.maxDelta = 0;
    return;
end

coarseStep = max(1, cfg.search.coarseStepSamples);

% Coarse pass
coarseDeltaVec  = -halfW : coarseStep : maxDelta;
nCoarse         = numel(coarseDeltaVec);
coarseCorr      = zeros(1, nCoarse);
for k = 1:nCoarse
    coarseCorr(k) = evalCorrAt(coarseDeltaVec(k), halfW, sf_det, rxWin, cfoVec, candidate, dmrsRef, dmrsIdx);
end

% Fine pass: ±coarseStep around coarse peak
[~, peakIdx] = max(coarseCorr);
peakDelta    = coarseDeltaVec(peakIdx);
fineMin      = max(-halfW,    peakDelta - coarseStep);
fineMax      = min(maxDelta,  peakDelta + coarseStep);
fineDeltaVec = fineMin : fineMax;
fineCorr     = zeros(1, numel(fineDeltaVec));
for k = 1:numel(fineDeltaVec)
    fineCorr(k) = evalCorrAt(fineDeltaVec(k), halfW, sf_det, rxWin, cfoVec, candidate, dmrsRef, dmrsIdx);
end

% Merge and return best
deltaVec  = [coarseDeltaVec, fineDeltaVec];
corrCurve = [coarseCorr,     fineCorr];
[bestCorr, bestIdx] = max(corrCurve);
bestDelta = deltaVec(bestIdx);

dbg.deltaVec = deltaVec;
dbg.bestCorr = bestCorr;
dbg.maxDelta = maxDelta;

if cfg.debug.verbose
    fprintf('  [DeltaSearch] best delta=%+d  corr=%.4f  (%d coarse + %d fine = %d evals)\n', ...
        bestDelta, bestCorr, nCoarse, numel(fineDeltaVec), numel(deltaVec));
end
end

function c = evalCorrAt(delta, halfW, sf_det, rxWin, cfoVec, candidate, dmrsRef, dmrsIdx)
s1 = halfW + 1 + delta;
e1 = s1 + sf_det - 1;
if s1 < 1 || e1 > numel(rxWin)
    c = 0;
    return;
end
try
    rg = lteSCFDMADemodulate(candidate.ue, rxWin(s1:e1) .* cfoVec);
    c  = dmrsCorrMetric(dmrsRef, rg(dmrsIdx), 'hybrid');
catch
    c = 0;
end
end
