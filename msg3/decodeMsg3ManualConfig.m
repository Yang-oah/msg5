function result = decodeMsg3ManualConfig(cfg)
% decodeMsg3ManualConfig  Decode LTE Msg3 from an explicit cfg struct.
%
%   result = decodeMsg3ManualConfig(cfg)
%
%   Build cfg with buildMsg3ManualConfig(), fill required fields, call this.
%   No AUTO_CFG injection, no Excel/CSV, no parameter search sweeps.
%
%   Pipeline
%     1.  Validate required cfg fields
%     2.  Resolve RIV -> rbStart/rbCount  (if cfg.rar.riv is finite)
%     3.  Compute TA-corrected Msg3 search centre  (calcMsg3StartSample)
%     4.  Read IQ window from cfg.binFile  (with resample guard)
%     5.  Build base LTE candidate  (makeMsg3Candidate)
%     6.  Estimate CFO  (estimateMsg3Cfo)
%     7.  Delta search by DMRS correlation  (searchMsg3DeltaByDmrs)
%     8.  Decode top-K delta × shortened × RV candidates
%     9.  NCellID rescue  (cfg.rescue.ncellIDEnable)
%    10.  CFO rescue  (cfg.rescue.cfoEnable)
%
%   Minimum required cfg fields:
%     cfg.binFile, cfg.rawFs, cfg.detFs, cfg.NULRB
%     cfg.NCellID, cfg.RNTI
%     cfg.msg1.timeSec  (IQ-domain Msg1 anchor in seconds, from Stage A CSV)
%     cfg.msg3.frame, cfg.msg3.subframe
%     cfg.rar.taCmd, cfg.msg3.mcs, cfg.msg3.rbStart, cfg.msg3.rbCount
%
%   Result fields
%     .decode_ok            logical
%     .best_decode_delta    sample offset of accepted decode
%     .best_decode_tbs      TBS in bits
%     .best_decode_rv       redundancy version accepted
%     .best_decode_rb_start
%     .best_decode_rb_count
%     .decoded_hex          uppercase hex string ('' if failed)
%     .decoded_bits         bit vector ([] if failed)
%     .best_corr            peak DMRS correlation seen
%     .best_delta           delta at peak DMRS correlation
%     .cfo_final_hz         CFO applied for the accepted decode
%     .debug                struct with intermediate values

result = emptyResult();

% ---- 1. Validate ---------------------------------------------------------
checkRequired(cfg);

% ---- 2. Resolve RIV ------------------------------------------------------
if isfield(cfg.rar,'riv') && isfinite(cfg.rar.riv)
    [cfg.msg3.rbStart, cfg.msg3.rbCount] = decodeRivToRbAlloc(cfg.rar.riv, cfg.NULRB);
    if cfg.debug.verbose
        fprintf('  [RIV] %d -> rbStart=%d rbCount=%d\n', ...
            cfg.rar.riv, cfg.msg3.rbStart, cfg.msg3.rbCount);
    end
end

% ---- 3. Timing -----------------------------------------------------------
[centreDetSample, timingDbg] = calcMsg3StartSample(cfg);
result.debug.timing = timingDbg;

% ---- 4. Read IQ window ---------------------------------------------------
rxWin = readMsg3IqWindow(cfg, centreDetSample);
result.debug.rxWinLen = numel(rxWin);

% ---- 5. Base candidate ---------------------------------------------------
baseCandidate = makeMsg3Candidate(cfg);

% ---- 6. CFO estimate -----------------------------------------------------
[cfoHz, cfoDbg] = estimateMsg3Cfo(rxWin, baseCandidate.ue, baseCandidate.chs, cfg);
result.cfo_final_hz = cfoHz;
result.debug.cfo    = cfoDbg;
if cfg.debug.verbose
    fprintf('  [CFO] %.1f Hz  source=%s\n', cfoHz, cfoDbg.cfo_source);
end

% ---- 7. Delta search -----------------------------------------------------
[bestDelta, corrCurve, searchDbg] = searchMsg3DeltaByDmrs(rxWin, cfoHz, baseCandidate, cfg);
result.best_delta        = bestDelta;
result.best_corr         = searchDbg.bestCorr;
result.debug.corrCurve   = corrCurve;
result.debug.deltaSearch = searchDbg;

[topDeltas, topCorrs] = topKDeltas(corrCurve, searchDbg.deltaVec, 5);

% ---- 8. Main decode pass -------------------------------------------------
% cfg.decode.minCorrForDecode (default 0.10) gates CRC acceptance on the
% actual per-candidate r.dmrs_corr.  Lower than the rescue threshold so
% weak but genuine signals are not discarded, while random CRC collisions
% on near-zero-correlation candidates are rejected.
result = tryDecodeList(result, rxWin, cfoHz, topDeltas, topCorrs, ...
    cfg.decode.minCorrForDecode, cfg);

% ---- 9. NCellID rescue ---------------------------------------------------
% bestNcellIDForCfo tracks the NCellID with the highest observed best_corr
% during this sweep so step 10 (CFO rescue) can use the correct DMRS
% sequence even when no CRC pass was achieved here.
bestNcellIDForCfo   = NaN;
bestNcellIDCorrSeen = result.best_corr;

if ~result.decode_ok && cfg.rescue.ncellIDEnable
    ncRange = cfg.rescue.ncellIDRange;
    ncRange = ncRange(ncRange ~= cfg.NCellID);   % skip already-tried value
    if cfg.debug.verbose && ~isempty(ncRange)
        fprintf('  [Rescue-NCellID] trying %d NCellIDs\n', numel(ncRange));
    end
    for ncid = ncRange(:).'
        ncidOvr.ncellID = ncid;
        cand  = makeMsg3Candidate(cfg, ncidOvr);
        [~, rc, rDbg] = searchMsg3DeltaByDmrs(rxWin, cfoHz, cand, cfg);
        [rDeltas, rCorrs] = topKDeltas(rc, rDbg.deltaVec, 3);
        % Pass ncidOvr as extraOverrides so the ncellID reaches every
        % makeMsg3Candidate call inside tryDecodeList.
        result = tryDecodeList(result, rxWin, cfoHz, rDeltas, rCorrs, ...
            cfg.rescue.minCorrForDecode, cfg, ncidOvr);
        % Track highest-correlation NCellID regardless of CRC outcome so
        % step 10 can reuse it with the correct DMRS sequence.
        if result.best_corr > bestNcellIDCorrSeen
            bestNcellIDCorrSeen = result.best_corr;
            bestNcellIDForCfo   = ncid;
        end
        if result.decode_ok
            result.debug.rescueNcellID = ncid;
            break;
        end
    end
end

% ---- 10. CFO rescue -------------------------------------------------------
if ~result.decode_ok && cfg.rescue.cfoEnable
    spanHz = cfg.rescue.cfoSpanHz;
    stepHz = cfg.rescue.cfoStepHz;
    cfoSweep = -spanHz : stepHz : spanHz;
    cfoSweep = cfoSweep(abs(cfoSweep - cfoHz) > stepHz * 0.4);  % exclude already-tried
    if cfg.debug.verbose && ~isempty(cfoSweep)
        fprintf('  [Rescue-CFO] trying %d CFO candidates\n', numel(cfoSweep));
    end
    % Use the best NCellID found during step 9 (highest correlation, with or
    % without CRC pass) so that CFO rescue searches with the correct DMRS
    % sequence.  baseCandidate uses cfg.NCellID which may be wrong, making
    % CFO rescue useless when both NCellID and CFO deviate.
    if isfinite(bestNcellIDForCfo)
        cfoRescCand = makeMsg3Candidate(cfg, struct('ncellID', bestNcellIDForCfo));
        cfoRescOvr  = struct('ncellID', bestNcellIDForCfo);
        if cfg.debug.verbose
            fprintf('  [Rescue-CFO] using NCellID=%d from step-9 sweep\n', bestNcellIDForCfo);
        end
    else
        cfoRescCand = baseCandidate;
        cfoRescOvr  = struct();
    end
    bestRescCorr = -inf;
    for cfo_try = cfoSweep
        [~, rc, rDbg] = searchMsg3DeltaByDmrs(rxWin, cfo_try, cfoRescCand, cfg);
        if rDbg.bestCorr <= bestRescCorr, continue; end
        bestRescCorr = rDbg.bestCorr;
        [rDeltas, rCorrs] = topKDeltas(rc, rDbg.deltaVec, 3);
        result = tryDecodeList(result, rxWin, cfo_try, rDeltas, rCorrs, ...
            cfg.rescue.minCorrForDecode, cfg, cfoRescOvr);
        if result.decode_ok
            result.cfo_final_hz = cfo_try;
            break;
        end
    end
end

% ---- Summary print -------------------------------------------------------
if cfg.debug.verbose
    if result.decode_ok
        fprintf('[decodeMsg3ManualConfig] SUCCESS  hex=%s  delta=%+d  TBS=%d  CFO=%.1fHz\n', ...
            result.decoded_hex, result.best_decode_delta, result.best_decode_tbs, result.cfo_final_hz);
    else
        fprintf('[decodeMsg3ManualConfig] FAILED  best_corr=%.4f  best_delta=%+d\n', ...
            result.best_corr, result.best_delta);
    end
end
end

% =========================================================================
%  Local helpers
% =========================================================================

function result = tryDecodeList(result, rxWin, cfoHz, deltas, corrAtDeltas, minCorr, cfg, extraOverrides)
% corrAtDeltas    DMRS correlations from the delta search (using shortened=0
%                 baseCandidate).  Used only as a loose pre-filter.
% minCorr         Real gate on r.dmrs_corr after each decode attempt.
% extraOverrides  Optional struct forwarded to makeMsg3Candidate on every
%                 iteration — used to pass ncellID (NCellID rescue) or cfoHz
%                 overrides without duplicating the inner loop.

if nargin < 8, extraOverrides = struct(); end
if nargin < 6, minCorr = 0; end
if nargin < 5 || isempty(corrAtDeltas), corrAtDeltas = inf(size(deltas)); end

% Loose pre-filter so shortened=1 deltas that score ~50-70% of minCorr
% under the shortened=0 search assumption are still attempted.
preFloor    = minCorr * 0.3;
nPreFiltered = 0;

for i = 1:numel(deltas)
    dt = deltas(i);
    if corrAtDeltas(i) < preFloor
        nPreFiltered = nPreFiltered + 1;
        continue;
    end
    for sh = [0 1]
        % Merge per-iteration shortened with caller-supplied overrides so that
        % rescue NCellID (or any other field) is preserved in every candidate.
        ovr          = extraOverrides;
        ovr.shortened = sh;
        cand = makeMsg3Candidate(cfg, ovr);
        r    = decodeMsg3AtCandidate(rxWin, cfoHz, dt, cand, cfg);
        if r.dmrs_corr > result.best_corr
            result.best_corr  = r.dmrs_corr;
            result.best_delta = dt;
        end
        % Real gate: uses the per-candidate correlation (correct for this
        % shortened config), not the pre-search shortened=0 score.
        if r.dmrs_corr < minCorr, continue; end
        if r.crc_ok
            result = acceptDecode(result, r, cfoHz);
            return;
        end
    end
end
if cfg.debug.verbose && nPreFiltered == numel(deltas) && numel(deltas) > 0
    fprintf('  [TryDecodeList] all %d delta(s) pre-filtered (preFloor=%.4f minCorr=%.4f)\n', ...
        numel(deltas), preFloor, minCorr);
end
end

function result = acceptDecode(result, r, cfoHz)
result.decode_ok            = true;
result.best_decode_delta    = r.delta;
result.best_decode_tbs      = r.tbs;
result.best_decode_rv       = r.rv;
result.best_decode_rb_start = r.meta.rbStart;
result.best_decode_rb_count = r.meta.rbCount;
result.decoded_hex          = r.decoded_hex;
result.decoded_bits         = r.bits;
result.best_corr            = r.dmrs_corr;
result.best_delta           = r.delta;
result.cfo_final_hz         = cfoHz;
result.debug.accepted       = r;
end

function [deltas, corrs] = topKDeltas(corrCurve, deltaVec, K)
[sortedCorr, idx] = sort(corrCurve, 'descend');
K      = min(K, numel(idx));
deltas = deltaVec(idx(1:K));
corrs  = sortedCorr(1:K);
end

function rxWin = readMsg3IqWindow(cfg, centreDetSample)
detFs  = cfg.detFs;
rawFs  = cfg.rawFs;
decim  = max(1, round(rawFs / detFs));
sf_det = round(detFs / 1000);
halfW  = cfg.search.halfWidthSamples;
guard  = cfg.search.resampleGuard;

startDetFull = centreDetSample - halfW - guard;
if startDetFull < 0
    guard = max(0, guard + startDetFull);
    startDetFull = centreDetSample - halfW - guard;
end
lenDetFull = sf_det + 2*(halfW + guard);

startRaw = max(0, startDetFull * decim);
rxRaw    = readIQBlock(cfg.binFile, startRaw, lenDetFull * decim);

if decim > 1
    rxFull = resample(rxRaw, 1, decim);
else
    rxFull = rxRaw;
end

wantLen = sf_det + 2*halfW;
sTrim   = guard + 1;
eTrim   = sTrim + wantLen - 1;
if eTrim <= numel(rxFull)
    rxWin = rxFull(sTrim:eTrim);
else
    rxWin = rxFull;   % near file start: use available samples
end
end

function checkRequired(cfg)
for f = {'binFile','rawFs','detFs','NULRB','NCellID','RNTI'}
    if ~isfield(cfg, f{1})
        error('decodeMsg3ManualConfig: missing cfg.%s', f{1});
    end
end
if ~isfield(cfg,'msg1') || ~isfield(cfg.msg1,'timeSec') || ~isfinite(cfg.msg1.timeSec)
    error('decodeMsg3ManualConfig: cfg.msg1.timeSec must be finite (seconds)');
end
if ~isfield(cfg,'rar') || ~isfield(cfg.rar,'taCmd')
    error('decodeMsg3ManualConfig: missing cfg.rar.taCmd');
end
if isempty(cfg.binFile)
    error('decodeMsg3ManualConfig: cfg.binFile is empty');
end
end

function r = emptyResult()
r.decode_ok            = false;
r.best_decode_delta    = 0;
r.best_decode_tbs      = 0;
r.best_decode_rv       = 0;
r.best_decode_rb_start = 0;
r.best_decode_rb_count = 0;
r.decoded_hex          = '';
r.decoded_bits         = [];
r.best_corr            = -1;
r.best_delta           = 0;
r.cfo_final_hz         = 0;
r.debug                = struct();
end
