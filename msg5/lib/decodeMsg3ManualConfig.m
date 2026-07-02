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

% ---- 2b. Greedy/adaptive timing window ----------------------------------
% Wide delta windows are sometimes required (the old decoder used ±24000),
% but paying that cost for every candidate is wasteful.  Staged search is
% safe because CRC is the only stop condition: try small windows first, stop
% immediately on CRC pass, otherwise expand and continue.
stageHalfWidths = getGreedyHalfWidthStages(cfg);
if ~isempty(stageHalfWidths)
    result = decodeMsg3GreedyStages(cfg, stageHalfWidths);
    return;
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

% ---- 6b. NSubframe sweep -------------------------------------------------
% PUSCH DMRS cyclic shift carries a slot-dependent PRS term n_PN(n_s); the
% capture's frame boundary is not aligned to the eNB SFN, so the true
% over-the-air NSubframe cannot come from the MAC CSV. Sweep it, pick the
% corr-max subframe, then re-estimate CFO with the winner. The chosen
% NSubframe also feeds PUSCH descrambling c_init via cfg.msg3.subframe.
% Hopping modes to sweep: 'Group' is the standard LTE default (cell-specific
% group-hopping PRS f_gh(n_s)); 'Off' covers eNBs with hopping disabled.
% Both NSubframe sweep (6b) and delta search (7) iterate over both modes so
% that the correct delta is found regardless of eNB configuration.
hopModes = {'Group', 'Off'};

if isfield(cfg.search,'nsubframeSweepEnable') && cfg.search.nsubframeSweepEnable
    csvNsf      = cfg.msg3.subframe;
    nsfRange    = cfg.search.nsubframeRange(:).';
    bestNsf      = cfg.msg3.subframe;
    bestNsfCorr  = -inf;
    bestHop      = 'Group';
    for hopCell = hopModes
        hop = hopCell{1};
        for nsf = nsfRange
            candNsf = makeMsg3Candidate(cfg, struct( ...
                'nsubframe', nsf, 'hopping', hop));
            [~, ~, dbgNsf] = searchMsg3DeltaByDmrs(rxWin, cfoHz, candNsf, cfg);
            if dbgNsf.bestCorr > bestNsfCorr
                bestNsfCorr = dbgNsf.bestCorr;
                bestNsf     = nsf;
                bestHop     = hop;
            end
        end
    end
    if cfg.debug.verbose
        fprintf('  [NSubframeSweep] best NSubframe=%d hopping=%s seqGroup=%d corr=%.4f (swept %d..%d)\n', ...
            bestNsf, bestHop, cfg.dmrs.seqGroup, bestNsfCorr, min(nsfRange), max(nsfRange));
    end
    cfg.msg3.subframe   = bestNsf;
    baseCandidate       = makeMsg3Candidate(cfg, struct('hopping', bestHop));
    result.debug.nsubframe = bestNsf;
    result.debug.seqGroup  = cfg.dmrs.seqGroup;
    cfg.decode.nsubframeList = unique([bestNsf, csvNsf], 'stable');
    if cfg.debug.verbose && numel(cfg.decode.nsubframeList) > 1
        fprintf('  [NSubframeSweep] decode-time NSubframe candidates: %s\n', ...
            mat2str(cfg.decode.nsubframeList));
    end
    [cfoHz, cfoDbg]     = estimateMsg3Cfo(rxWin, baseCandidate.ue, baseCandidate.chs, cfg);
    result.cfo_final_hz = cfoHz;
    result.debug.cfo    = cfoDbg;
    if cfg.debug.verbose
        fprintf('  [CFO] %.1f Hz  source=%s  (after NSubframe=%d hopping=%s)\n', ...
            cfoHz, cfoDbg.cfo_source, bestNsf, bestHop);
    end
end

% ---- 7. Delta search — run for each hopping mode, merge top-K results ----
% The delta search must cover both hopping modes independently: the correct
% delta has high corr only under the matching hopping mode, so searching with
% only one mode leaves the other mode's correct delta out of topDeltas.
topDeltas = [];  topCorrs = [];
corrCurve = [];   % pre-initialise; overwritten by the primary-mode iteration below
mainTopK = getSearchTopK(cfg, 'topKDeltas', 24);
rescueTopK = getSearchTopK(cfg, 'rescueTopKDeltas', 3);
for hopCell = hopModes
    hop = hopCell{1};
    hopCand = makeMsg3Candidate(cfg, struct( ...
        'nsubframe', baseCandidate.ue.NSubframe, 'hopping', hop));
    [~, hCurve, hDbg] = searchMsg3DeltaByDmrs(rxWin, cfoHz, hopCand, cfg);
    [hDeltas, hCorrs] = topKDeltas(hCurve, hDbg.deltaVec, mainTopK);
    topDeltas = [topDeltas, hDeltas]; %#ok<AGROW>
    topCorrs  = [topCorrs,  hCorrs];  %#ok<AGROW>
    if strcmp(hop, char(baseCandidate.ue.Hopping))
        % Keep corrCurve as a named variable: the NCellID rescue (step 9)
        % references it directly for its verbose delta print.
        corrCurve                = hCurve;
        result.best_corr         = hDbg.bestCorr;
        result.debug.corrCurve   = hCurve;
        result.debug.deltaSearch = hDbg;
    end
end
% De-duplicate deltas, keeping the highest corr for each unique delta
[topDeltas, topCorrs] = dedupeDeltas(topDeltas, topCorrs);
% Update best_corr/best_delta from the merged list
[maxCorr, maxIdx] = max(topCorrs);
if maxCorr > result.best_corr
    result.best_corr  = maxCorr;
    result.best_delta = topDeltas(maxIdx);
end

% ---- 8. Main decode pass -------------------------------------------------
% cfg.decode.minCorrForDecode (default 0.10) gates CRC acceptance on the
% actual per-candidate r.dmrs_corr.  Lower than the rescue threshold so
% weak but genuine signals are not discarded, while random CRC collisions
% on near-zero-correlation candidates are rejected.
result = tryDecodeList(result, rxWin, cfoHz, topDeltas, topCorrs, ...
    cfg.decode.minCorrForDecode, cfg);

% ---- 8b. NSubframe descrambling sweep ------------------------------------
% When DMRS correlation is high (signal is present, equalization is good)
% but CRC fails for every RNTI/RV, the PUSCH scrambling NSubframe is wrong.
% The DMRS sweep (step 6b) finds the NSubframe that maximises DMRS
% correlation, but the scrambling c_init = RNTI*2^14 + floor(n_s/2)*2^9 +
% NCellID may use a *different* NSubframe — e.g. when OAI's logged
% msg3_target_subframe is off by one from the actual Msg3 slot.
% If the primary decode failed despite best_corr > 0.7, sweep all 10
% NSubframes (0..9) for descrambling while keeping the DMRS-optimal
% NSubframe fixed for equalization.
if ~result.decode_ok && result.best_corr > 0.7
    nsfTriedAlready = cfg.decode.nsubframeList;
    for nsfRescue = 0:9
        if any(nsfTriedAlready == nsfRescue), continue; end
        cfgNsf = cfg;
        cfgNsf.decode.nsubframeList = nsfRescue;
        result = tryDecodeList(result, rxWin, cfoHz, topDeltas, topCorrs, ...
            cfg.decode.minCorrForDecode, cfgNsf);
        if result.decode_ok
            result.debug.rescueNsubframe = nsfRescue;
            if cfg.debug.verbose
                fprintf('  [Rescue-NSubframe] success with descrambling NSubframe=%d\n', nsfRescue);
            end
            break;
        end
    end
end

% ---- 9. NCellID rescue ---------------------------------------------------
% bestNcellIDForCfo tracks the NCellID with the highest observed best_corr
% during this sweep so step 10 (CFO rescue) can use the correct DMRS
% sequence even when no CRC pass was achieved here.
bestNcellIDForCfo   = NaN;
bestNcellIDCorrSeen = result.best_corr;

% Preserve the hopping mode found by the NSubframe sweep so all rescue
% paths use the same DMRS reference rather than defaulting back to 'Group'.
dmrsHopping = char(baseCandidate.ue.Hopping);

if ~result.decode_ok && cfg.rescue.ncellIDEnable
    ncRange = cfg.rescue.ncellIDRange;
    ncRange = ncRange(ncRange ~= cfg.NCellID);   % skip already-tried value
    if cfg.debug.verbose && ~isempty(ncRange)
        fprintf('  [Rescue-NCellID] trying %d NCellIDs\n', numel(ncRange));
    end
    for ncid = ncRange(:).'
        ncidOvr.ncellID = ncid;
        ncidOvr.hopping = dmrsHopping;
        cand  = makeMsg3Candidate(cfg, ncidOvr);
        [~, rc, rDbg] = searchMsg3DeltaByDmrs(rxWin, cfoHz, cand, cfg);
        [rDeltas, rCorrs] = topKDeltas(rc, rDbg.deltaVec, rescueTopK);
        % Pass ncidOvr as extraOverrides so the ncellID reaches every
        % makeMsg3Candidate call inside tryDecodeList.
        result = tryDecodeList(result, rxWin, cfoHz, rDeltas, rCorrs, ...
            cfg.rescue.minCorrForDecode, cfg, ncidOvr);
        % Track highest-correlation NCellID regardless of CRC outcome so
        % step 10 can reuse it with the correct DMRS sequence.
        if rDbg.bestCorr > bestNcellIDCorrSeen
            bestNcellIDCorrSeen = rDbg.bestCorr;
            bestNcellIDForCfo   = ncid;
            if cfg.debug.verbose
                [~, pi] = max(rc);
                fprintf('  [Rescue-NCellID] best ncellid=%d  corr=%.4f  delta=%+d\n', ...
                    ncid, rDbg.bestCorr, rDbg.deltaVec(pi));
            end
        end
        if result.decode_ok
            result.debug.rescueNcellID = ncid;
            break;
        end
    end
end

% ---- 9b. RNTI rescue -------------------------------------------------------
% High DMRS correlation with persistent CRC failure = wrong RNTI.
% Common cause: OAI logs RA-RNTI (1 + t_id + 10*f_id) in rar_rnti_hex
% instead of the TC-RNTI used for Msg3 PUSCH scrambling.
if ~result.decode_ok && isfield(cfg.rescue,'rntiEnable') && cfg.rescue.rntiEnable
    rntiList = cfg.rescue.rntiCandidates(:).';
    rntiList = rntiList(rntiList ~= cfg.RNTI);
    if cfg.debug.verbose && ~isempty(rntiList)
        fprintf('  [Rescue-RNTI] trying %d RNTI candidates\n', numel(rntiList));
    end
    for rnti_try = rntiList
        cfgR = cfg;
        cfgR.RNTI = rnti_try;
        candR = makeMsg3Candidate(cfgR, struct('hopping', dmrsHopping));
        [~, rc, rDbg] = searchMsg3DeltaByDmrs(rxWin, cfoHz, candR, cfgR);
        [rDeltas, rCorrs] = topKDeltas(rc, rDbg.deltaVec, rescueTopK);
        result = tryDecodeList(result, rxWin, cfoHz, rDeltas, rCorrs, ...
            cfg.rescue.minCorrForDecode, cfgR);
        if result.decode_ok
            result.debug.rescueRnti = rnti_try;
            if cfg.debug.verbose
                fprintf('  [Rescue-RNTI] success with RNTI=%d (0x%X)\n', rnti_try, rnti_try);
            end
            break;
        end
    end
end

% ---- 10. CFO rescue -------------------------------------------------------
if ~result.decode_ok && cfg.rescue.cfoEnable
    spanHz = cfg.rescue.cfoSpanHz;
    stepHz = cfg.rescue.cfoStepHz;
    cfoSweep = -spanHz : stepHz : spanHz;
    % No exclusion: cfoHz was estimated with wrong NCellID=153 so it was never
    % tried with the correct NCellID. Keeping all values avoids missing the true
    % CFO when the main-pass estimate happens to be near the real value.
    if cfg.debug.verbose && ~isempty(cfoSweep)
        fprintf('  [Rescue-CFO] trying %d CFO candidates\n', numel(cfoSweep));
    end
    % Use the best NCellID found during step 9 (highest correlation, with or
    % without CRC pass) so that CFO rescue searches with the correct DMRS
    % sequence.  baseCandidate uses cfg.NCellID which may be wrong, making
    % CFO rescue useless when both NCellID and CFO deviate.
    if isfinite(bestNcellIDForCfo)
        cfoRescCand = makeMsg3Candidate(cfg, struct('ncellID', bestNcellIDForCfo, 'hopping', dmrsHopping));
        cfoRescOvr  = struct('ncellID', bestNcellIDForCfo, 'hopping', dmrsHopping);
        if cfg.debug.verbose
            fprintf('  [Rescue-CFO] using NCellID=%d from step-9 sweep\n', bestNcellIDForCfo);
        end
    else
        cfoRescCand = baseCandidate;
        cfoRescOvr  = struct();
    end
    % The noncoherent DMRS metric is CFO-invariant (constant per-symbol phase
    % cancels in |·|), so rDbg.bestCorr is the same for every CFO value tried.
    % Do NOT gate on bestRescCorr here — that would let the first CFO value set
    % bestRescCorr and silently skip all 100 subsequent values.
    % Instead, gate only on the minCorr threshold: try every CFO for which there
    % is at least one delta candidate above the floor.
    for cfo_try = cfoSweep
        [~, rc, rDbg] = searchMsg3DeltaByDmrs(rxWin, cfo_try, cfoRescCand, cfg);
        if rDbg.bestCorr < cfg.rescue.minCorrForDecode, continue; end
        [rDeltas, rCorrs] = topKDeltas(rc, rDbg.deltaVec, rescueTopK);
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

function stages = getGreedyHalfWidthStages(cfg)
stages = [];
if isfield(cfg, 'search') && isfield(cfg.search, 'greedyHalfWidthSamples')
    v = double(cfg.search.greedyHalfWidthSamples(:).');
    v = v(isfinite(v) & v > 0);
    if ~isempty(v)
        stages = unique(round(v), 'stable');
        return;
    end
end
if isfield(cfg, 'search') && isfield(cfg.search, 'greedyTaMultipliers')
    mult = double(cfg.search.greedyTaMultipliers(:).');
    mult = mult(isfinite(mult) & mult > 0);
    if isempty(mult), return; end

    taAdvanceDet = double(calcTimingOffsetFromTA(cfg.rar.taCmd, cfg.detFs));
    if ~isfinite(taAdvanceDet) || taAdvanceDet <= 0, return; end

    minHalf = getSearchScalar(cfg, 'greedyMinHalfWidthSamples', cfg.search.halfWidthSamples);
    maxHalf = getSearchScalar(cfg, 'greedyMaxHalfWidthSamples', inf);
    stages = round(max(minHalf, mult .* taAdvanceDet));
    if isfinite(maxHalf)
        stages = min(stages, round(maxHalf));
    end
    stages = unique(stages(stages > 0), 'stable');
end
end

function v = getSearchScalar(cfg, fieldName, defaultValue)
v = defaultValue;
if isfield(cfg, 'search') && isfield(cfg.search, fieldName)
    x = double(cfg.search.(fieldName));
    if isfinite(x)
        v = x;
    end
end
end

function result = decodeMsg3GreedyStages(cfg, stageHalfWidths)
bestResult = emptyResult();
tried = [];
for k = 1:numel(stageHalfWidths)
    stageCfg = cfg;
    stageCfg.search.halfWidthSamples = stageHalfWidths(k);
    stageCfg.search.greedyHalfWidthSamples = [];  % prevent recursion
    stageCfg.search.greedyTaMultipliers = [];     % prevent recursion
    tried(end+1) = stageHalfWidths(k); %#ok<AGROW>
    if cfg.debug.verbose
        fprintf('  [GreedySearch] stage %d/%d: delta window ±%d samples\n', ...
            k, numel(stageHalfWidths), stageHalfWidths(k));
    end
    stageResult = decodeMsg3ManualConfig(stageCfg);
    stageResult.debug.greedyStageHalfWidth = stageHalfWidths(k);
    stageResult.debug.greedyStagesTried = tried;
    if stageResult.best_corr > bestResult.best_corr
        bestResult = stageResult;
    end
    if stageResult.decode_ok
        result = stageResult;
        if cfg.debug.verbose
            fprintf('  [GreedySearch] CRC pass at stage %d (±%d samples); stop expanding.\n', ...
                k, stageHalfWidths(k));
        end
        return;
    end
end
result = bestResult;
result.debug.greedyStagesTried = tried;
end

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
    for hop = {'Group', 'Off'}
    for sh = [0 1]
        % Merge per-iteration shortened/hopping with caller-supplied overrides
        % so that rescue NCellID (or any other field) is preserved.
        % 'Group' hopping is the standard LTE default (cell-specific DMRS
        % group-hopping PRS f_gh(n_s) via NCellID); 'Off' is tried as a
        % fallback for non-standard eNB configurations.
        ovr           = extraOverrides;
        ovr.shortened = sh;
        ovr.hopping   = hop{1};
        cand = makeMsg3Candidate(cfg, ovr);
        r    = decodeMsg3AtCandidate(rxWin, cfoHz, dt, cand, cfg);
        if r.dmrs_corr > result.best_corr
            result.best_corr  = r.dmrs_corr;
            result.best_delta = dt;
        end
        % Real gate: uses the per-candidate correlation (correct for this
        % shortened/hopping config), not the pre-search shortened=0 score.
        if r.dmrs_corr < minCorr, continue; end
        if r.crc_ok
            result = acceptDecode(result, r, cfoHz);
            return;
        end
    end  % for sh
    end  % for hop
end  % for i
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

function K = getSearchTopK(cfg, fieldName, defaultK)
K = defaultK;
if isfield(cfg, 'search') && isfield(cfg.search, fieldName)
    v = double(cfg.search.(fieldName));
    if isfinite(v) && v >= 1
        K = round(v);
    end
end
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

function [uDeltas, uCorrs] = dedupeDeltas(deltas, corrs)
% Keep one entry per unique delta value, choosing the highest corr for each.
if isempty(deltas)
    uDeltas = [];  uCorrs = [];  return;
end
[uDeltas, ~, ic] = unique(deltas);
uCorrs = zeros(size(uDeltas));
for k = 1:numel(uDeltas)
    uCorrs(k) = max(corrs(ic == k));
end
[uCorrs, ord] = sort(uCorrs, 'descend');
uDeltas = uDeltas(ord);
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
