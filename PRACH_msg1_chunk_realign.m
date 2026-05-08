% 基于原脚本的新实现（不修改原脚本）：
% 1) 固定时长分段输入，逐段检测MSG1(PRACH)
% 2) 前期每段重新做timing，记录全时段top3 score
% 3) 若top3满足“高分且起点一致”，则锁定起点，后续不再做timing
%
% 主要优化点：
% - 每段数据只读一次IQ、只resample一次（避免原脚本每窗口重复读盘+重采样）
% - timing阶段采用FFT匹配滤波（内存安全分批）
% - 检测结果收集使用预分配+向量化写入

clear; clc; close all;
tAll = tic;

%% =========================
% 1) 用户参数
% =========================
binFile = 'e:\0326\5\5-0326-oai-uL-2565M-30db-1-1_20260326_151621_058299.bin';

% 固定输入时长（每次输入一段）
chunkSec = 1.000;                  % 1s/段，可按需改
maxChunksToProcess = inf;          % 可设置整数做调试

% PRACH检测参数
localWinMs  = 2.0;
stepMs      = 1.0;
dupThreshMs = 0.5;

% timing参数（锁定前每段都做）
timingKnownPreamble = [];          % []表示0:63全搜索
timingTopNToShow = 5;

% 起点锁定条件（基于全时段top3 score）
% 注意：lockScoreThresh既用于“是否记录到top池”，也用于“锁定判决”
lockScoreThresh = 0.01;            % 仅记录peak_score > 该阈值的候选
lockOriginSpanRaw = 20;            % top3起点最大跨度（raw样点）
lockPeakMergeRaw = [];             % []表示自动使用“1个preamble长度(raw样点)”做去重半径

% 内存控制（timing批处理）
timingMaxBatchMB = 2048;            % 越小越稳，越大通常越快

%% =========================
% 2) 采样率与LTE配置
% =========================
rawFs = 30.72e6;
detFs = 15.36e6;
decim = 2;

ue = struct();
ue.NULRB      = 50;
ue.DuplexMode = 'FDD';
ue.NFrame     = 0;
ue.NSubframe  = 0;

chs = struct();
chs.Format         = 0;
chs.SeqIdx         = 0;
chs.CyclicShiftIdx = 1;
chs.HighSpeed      = 0;
chs.FreqOffset     = 2;

infoPRACH = ltePRACHInfo(ue, chs);
if abs(infoPRACH.SamplingRate - detFs) > 1
    error('当前配置期望采样率为 %.3f MHz，而脚本设定detFs为 %.3f MHz。', ...
        infoPRACH.SamplingRate/1e6, detFs/1e6);
end

searchPreambles = (0:63).';
if isempty(timingKnownPreamble)
    timingPreambleSet = searchPreambles;
else
    timingPreambleSet = timingKnownPreamble(:);
end

% 峰值去重半径：默认按“1个preamble模板长度(raw样点)”
chsLen = chs;
chsLen.PreambleIdx = double(timingPreambleSet(1));
refLen = ltePRACH(ue, chsLen);
prachTplLenDet = length(refLen);
prachTplLenRaw = prachTplLenDet * decim;
if isempty(lockPeakMergeRaw) || ~(lockPeakMergeRaw > 0)
    lockPeakMergeRaw = prachTplLenRaw;
end
fprintf('峰值去重半径: %d raw样点 (1个preamble长度)\n', round(lockPeakMergeRaw));

localWinSamplesDet  = round(detFs * localWinMs  * 1e-3);
stepSamplesDet      = round(detFs * stepMs      * 1e-3);
dupThreshSamplesRaw = round(rawFs * dupThreshMs * 1e-3);
subframeLenDet      = round(detFs * 1e-3);

%% =========================
% 3) 文件信息/分段计划
% =========================
fileInfo = dir(binFile);
if isempty(fileInfo)
    error('找不到文件: %s', binFile);
end

bytesPerComplex = 8;
numRawSamples = floor(fileInfo.bytes / bytesPerComplex);
numDetSamples = floor(numRawSamples / decim);
totalSeconds = numRawSamples / rawFs;

chunkRawSamples = max(1, round(chunkSec * rawFs));
numChunks = ceil(numRawSamples / chunkRawSamples);
if isfinite(maxChunksToProcess)
    numChunks = min(numChunks, maxChunksToProcess);
end

fprintf('文件: %s\n', binFile);
fprintf('总时长: %.3f s，分段时长: %.3f ms，分段数: %d\n', ...
    totalSeconds, chunkRawSamples/rawFs*1e3, numChunks);

%% =========================
% 4) 运行状态
% =========================
state = struct();
state.bestTimingScore = -inf;
state.bestOriginRaw0 = [];
state.bestOriginDet0 = [];
state.bestFromChunk = [];
state.originLocked = false;
state.lockedAtChunk = [];
state.topScores = -inf(5,1);           % 按区域去重后的top5
state.topOriginsRaw = nan(5,1);
state.topPreambles = nan(5,1);
state.poolScores = zeros(0,1);         % 区域峰值池（不按preamble去重）
state.poolOriginsRaw = zeros(0,1);
state.poolPeakAbsRaw = zeros(0,1);     % 峰值绝对位置(raw样点，0-based)
state.poolPreambles = zeros(0,1);
state.poolChunks = zeros(0,1);
state.chunkStartsRaw = zeros(numChunks,1);
state.chunkLensRaw = zeros(numChunks,1);
state.chunkDone = 0;
state.results = table([], [], [], [], [], [], ...
    'VariableNames', {'chunk_idx','abs_sample_raw','time_sec','preamble_idx','offset_in_window_det','timing_score'});

% 计时
timeTiming = 0;
timeDetect = 0;

%% =========================
% 5) 主循环：按固定时长输入
% =========================
for c = 1:numChunks
    chunkRawStart = (c-1) * chunkRawSamples;
    chunkRawEnd = min(numRawSamples, chunkRawStart + chunkRawSamples);
    chunkRawLen = chunkRawEnd - chunkRawStart;
    if chunkRawLen <= 0
        break;
    end

    state.chunkStartsRaw(c) = chunkRawStart;
    state.chunkLensRaw(c) = chunkRawLen;
    state.chunkDone = c;

    xRaw = readIQBlock(binFile, chunkRawStart, chunkRawLen);
    xDet = resample(xRaw, 1, decim);

    timingScoreTag = state.bestTimingScore;
    if ~state.originLocked
        t0 = tic;
        timingCandidates = matchedFilterPrachTimingAllPreamblesFFT( ...
            xDet, ue, chs, timingPreambleSet, timingMaxBatchMB);
        timeTiming = timeTiming + toc(t0);

        if isempty(timingCandidates)
            fprintf('\n[Chunk %d] timing无候选。', c);
            if isempty(state.bestOriginDet0)
                fprintf(' 尚未建立起点，跳过该段检测。\n');
                printRegionalPeakPoolSnapshot(c, state.poolScores, state.poolOriginsRaw, state.poolPeakAbsRaw, state.poolPreambles);
                continue;
            else
                fprintf(' 使用当前best起点继续检测。\n');
            end
        else
            timingCandidates = sortrows(timingCandidates, 'peak_score', 'descend');
            best = timingCandidates(1,:);
            chunkStartDet = floor(chunkRawStart / decim);
            bestSubframeStartGlobalDet0 = chunkStartDet + best.start_det_local0;
            newOriginDet0 = mod(bestSubframeStartGlobalDet0, subframeLenDet);
            newOriginRaw0 = newOriginDet0 * decim;
            newScore = best.peak_score;

            fprintf('\n[Chunk %d] timing best: preamble=%d, score=%.6f, originRaw0=%d\n', ...
                c, best.preamble_idx, newScore, newOriginRaw0);
            disp(timingCandidates(1:min(timingTopNToShow, height(timingCandidates)), :));

            [state.poolScores, state.poolOriginsRaw, state.poolPeakAbsRaw, state.poolPreambles, state.poolChunks] = ...
                updateRegionalPeakPool( ...
                    state.poolScores, state.poolOriginsRaw, state.poolPeakAbsRaw, state.poolPreambles, state.poolChunks, ...
                    timingCandidates, chunkStartDet, subframeLenDet, decim, c, ...
                    lockScoreThresh, lockPeakMergeRaw);

            [state.topScores, state.topOriginsRaw, state.topPreambles] = ...
                getTopKFromPeakPool( ...
                    state.poolScores, state.poolOriginsRaw, state.poolPreambles, 5);

            if isinf(state.bestTimingScore) || newScore > state.bestTimingScore
                state.bestTimingScore = newScore;
                state.bestOriginRaw0 = newOriginRaw0;
                state.bestOriginDet0 = newOriginDet0;
                state.bestFromChunk = c;
            end

            timingScoreTag = newScore;

            [canLock, lockInfo] = checkOriginLock( ...
                state.topScores, state.topOriginsRaw, ...
                lockScoreThresh, lockOriginSpanRaw);
            if canLock
                state.originLocked = true;
                state.lockedAtChunk = c;
                state.bestOriginRaw0 = round(lockInfo.lockOriginRaw0);
                state.bestOriginDet0 = round(state.bestOriginRaw0 / decim);
                fprintf(['[Chunk %d] 起点已锁定：originRaw0=%d (top3 span=%d, ' ...
                    'top3最小差=%.3f, top3 preambles=[%d,%d,%d])\n'], ...
                    c, state.bestOriginRaw0, lockInfo.originSpan, lockInfo.top3MinPairDiff, ...
                    state.topPreambles(1), state.topPreambles(2), state.topPreambles(3));
            else
                fprintf(['[Chunk %d] 未锁定：记录数=%d, top3Score=[%.6f %.6f %.6f], ' ...
                    'top3Origin=[%.3f %.3f %.3f], top3Span=%.3f, top3最小差=%.3f\n'], ...
                    c, lockInfo.numRecorded, lockInfo.top3Scores(1), lockInfo.top3Scores(2), lockInfo.top3Scores(3), ...
                    lockInfo.top3Origins(1), lockInfo.top3Origins(2), lockInfo.top3Origins(3), ...
                    lockInfo.originSpan, lockInfo.top3MinPairDiff);
            end
        end
    end

    printRegionalPeakPoolSnapshot(c, state.poolScores, state.poolOriginsRaw, state.poolPeakAbsRaw, state.poolPreambles);

    if isempty(state.bestOriginDet0)
        continue;
    end

    tD = tic;
    currRes = detectOneChunkWithOrigin( ...
        xDet, c, chunkRawStart, rawFs, decim, ...
        localWinSamplesDet, stepSamplesDet, ...
        state.bestOriginDet0, ue, chs, searchPreambles, timingScoreTag);
    timeDetect = timeDetect + toc(tD);

    if ~isempty(currRes)
        state.results = [state.results; currRes]; %#ok<AGROW>
    end
end

%% =========================
% 6) 全局去重与输出MSG1结果
% =========================
tPost = tic;
results = state.results;
if ~isempty(results)
    results = sortrows(results, 'abs_sample_raw');
    keep = true(height(results),1);
    for i = 2:height(results)
        closeEnough = abs(results.abs_sample_raw(i) - results.abs_sample_raw(i-1)) < dupThreshSamplesRaw;
        if closeEnough
            keep(i) = false;
        end
    end
    results = results(keep,:);
end
timePost = toc(tPost);

fprintf('\n================ MSG1结果 ================\n');
fprintf('总检出: %d\n', height(results));
disp(results);
save('msg1_results.mat', 'results');
writetable(results, 'msg1_results.csv');
fprintf('\n================ 计时统计 ================\n');
fprintf('timing阶段耗时:        %.3f s\n', timeTiming);
fprintf('当前段直接检测耗时:     %.3f s\n', timeDetect);
fprintf('结果汇总/去重耗时:      %.3f s\n', timePost);
fprintf('脚本总耗时:            %.3f s\n', toc(tAll));
fprintf('最终采用的best timing score: %.6f (来自Chunk %d)\n', ...
    state.bestTimingScore, state.bestFromChunk);
fprintf('最终采用的originRaw0: %d\n', state.bestOriginRaw0);
fprintf('起点是否锁定: %d', state.originLocked);
if state.originLocked
    fprintf(' (锁定于Chunk %d)\n', state.lockedAtChunk);
else
    fprintf(' (未锁定)\n');
end

% writetable(results, 'msg1_chunk_realign_results.csv');

%% =========================
% 局部函数
% =========================
function out = detectOneChunkWithOrigin(xDet, chunkIdx, chunkRawStart, rawFs, decim, ...
    localWinSamplesDet, stepSamplesDet, originDet0, ue, chs, searchPreambles, timingScoreTag)

    xDet = xDet(:);
    chunkDetStart = floor(chunkRawStart / decim);
    chunkDetLen = length(xDet);
    chunkDetEnd = chunkDetStart + chunkDetLen;  % 右开区间

    lastStart = chunkDetEnd - localWinSamplesDet;
    if lastStart < chunkDetStart
        out = table([], [], [], [], [], [], ...
            'VariableNames', {'chunk_idx','abs_sample_raw','time_sec','preamble_idx','offset_in_window_det','timing_score'});
        return;
    end

    n0 = ceil((double(chunkDetStart) - double(originDet0)) / double(stepSamplesDet));
    firstStart = double(originDet0) + double(n0) * double(stepSamplesDet);
    if firstStart > lastStart
        out = table([], [], [], [], [], [], ...
            'VariableNames', {'chunk_idx','abs_sample_raw','time_sec','preamble_idx','offset_in_window_det','timing_score'});
        return;
    end

    windowStartsDet = firstStart : stepSamplesDet : lastStart;

    recChunk = [];
    recAbsRaw = [];
    recTime = [];
    recPreamble = [];
    recOffset = [];
    recScoreTag = [];

    for k = 1:numel(windowStartsDet)
        gStartDet = windowStartsDet(k);
        localStart1 = gStartDet - chunkDetStart + 1;
        idx = localStart1 : (localStart1 + localWinSamplesDet - 1);
        rxDet = xDet(idx);

        try
            [indout, offset] = ltePRACHDetect(ue, chs, rxDet, searchPreambles);
        catch
            continue;
        end

        if isempty(indout)
            continue;
        end

        offDet = double(offset(:));
        absPosDet = double(gStartDet) + offDet;
        absPosRaw = absPosDet * decim;

        nHit = numel(indout);
        recChunk = [recChunk; repmat(chunkIdx, nHit, 1)]; %#ok<AGROW>
        recAbsRaw = [recAbsRaw; absPosRaw]; %#ok<AGROW>
        recTime = [recTime; absPosRaw / rawFs]; %#ok<AGROW>
        recPreamble = [recPreamble; double(indout(:))]; %#ok<AGROW>
        recOffset = [recOffset; offDet]; %#ok<AGROW>
        recScoreTag = [recScoreTag; repmat(double(timingScoreTag), nHit, 1)]; %#ok<AGROW>
    end

    out = table(recChunk, recAbsRaw, recTime, recPreamble, recOffset, recScoreTag, ...
        'VariableNames', {'chunk_idx','abs_sample_raw','time_sec','preamble_idx','offset_in_window_det','timing_score'});
end

function [poolScores, poolOriginsRaw, poolPeakAbsRaw, poolPreambles, poolChunks] = ...
    updateRegionalPeakPool(poolScores, poolOriginsRaw, poolPeakAbsRaw, poolPreambles, poolChunks, ...
    timingCandidates, chunkStartDet, subframeLenDet, decim, chunkIdx, ...
    minScoreToRecord, mergeDistRaw)

    if isempty(timingCandidates)
        return;
    end

    for i = 1:height(timingCandidates)
        p = double(timingCandidates.preamble_idx(i));
        if p < 0 || p > 63 || floor(p) ~= p
            continue;
        end
        s = double(timingCandidates.peak_score(i));
        if ~(s > minScoreToRecord)
            continue;
        end

        gStartDet = double(chunkStartDet) + double(timingCandidates.start_det_local0(i));
        oDet = mod(gStartDet, subframeLenDet);
        oRaw = oDet * decim;
        if ~isfinite(oRaw) || isnan(oRaw)
            continue;
        end
        peakDet0 = double(chunkStartDet) + double(timingCandidates.peak_sample_det(i));
        peakRaw0 = peakDet0 * decim;

        if isempty(poolScores)
            poolScores = s;
            poolOriginsRaw = oRaw;
            poolPeakAbsRaw = peakRaw0;
            poolPreambles = p;
            poolChunks = chunkIdx;
            continue;
        end

        % 用“峰值绝对采样点距离”做去重：<=1个preamble长度视为同一重复
        dAbs = abs(poolPeakAbsRaw - peakRaw0);
        sameRegion = (dAbs <= mergeDistRaw);
        idxSame = find(sameRegion);
        if ~isempty(idxSame)
            [~, relBest] = max(poolScores(idxSame));
            iMin = idxSame(relBest);
            if s > poolScores(iMin)
                poolScores(iMin) = s;
                poolOriginsRaw(iMin) = oRaw;
                poolPeakAbsRaw(iMin) = peakRaw0;
                poolPreambles(iMin) = p;
                poolChunks(iMin) = chunkIdx;
            end
        else
            poolScores(end+1,1) = s; %#ok<AGROW>
            poolOriginsRaw(end+1,1) = oRaw; %#ok<AGROW>
            poolPeakAbsRaw(end+1,1) = peakRaw0; %#ok<AGROW>
            poolPreambles(end+1,1) = p; %#ok<AGROW>
            poolChunks(end+1,1) = chunkIdx; %#ok<AGROW>
        end
    end

    [poolScores, ord] = sort(poolScores, 'descend');
    poolOriginsRaw = poolOriginsRaw(ord);
    poolPeakAbsRaw = poolPeakAbsRaw(ord);
    poolPreambles = poolPreambles(ord);
    poolChunks = poolChunks(ord);
end

function [topScores, topOriginsRaw, topPreambles] = getTopKFromPeakPool(poolScores, poolOriginsRaw, poolPreambles, K)
    topScores = -inf(K,1);
    topOriginsRaw = nan(K,1);
    topPreambles = nan(K,1);

    if isempty(poolScores)
        return;
    end

    nTake = min(K, numel(poolScores));
    topScores(1:nTake) = poolScores(1:nTake);
    topOriginsRaw(1:nTake) = poolOriginsRaw(1:nTake);
    topPreambles(1:nTake) = poolPreambles(1:nTake);
end

function [locked, info] = checkOriginLock(topScores, topOriginsRaw, scoreThresh, originSpanThresh)
    info = struct( ...
        'numRecorded', 0, ...
        'top3Scores', [-inf -inf -inf], ...
        'top3Origins', [nan nan nan], ...
        'originSpan', inf, ...
        'top3MinPairDiff', inf, ...
        'lockOriginRaw0', nan);
    locked = false;

    validRec = isfinite(topScores) & ~isnan(topOriginsRaw) & (topScores > -inf);
    info.numRecorded = sum(validRec);

    if numel(topScores) < 3 || numel(topOriginsRaw) < 3 || info.numRecorded < 3
        return;
    end
    top3Scores = topScores(1:3);
    top3Origins = topOriginsRaw(1:3);
    info.top3Scores = top3Scores(:).';
    info.top3Origins = top3Origins(:).';
    
    % 先把诊断量都算出来，避免提前return时显示Inf
    d12 = abs(top3Origins(1) - top3Origins(2));
    d13 = abs(top3Origins(1) - top3Origins(3));
    d23 = abs(top3Origins(2) - top3Origins(3));
    top3MinPairDiff = min([d12, d13, d23]);
    info.top3MinPairDiff = top3MinPairDiff;

    if any(~isfinite(top3Scores)) || any(isnan(top3Origins))
        return;
    end
    if any(top3Scores < scoreThresh)
        return;
    end

    originSpan = max(top3Origins) - min(top3Origins);
    info.originSpan = originSpan;
    if originSpan > originSpanThresh
        return;
    end

    locked = true;
    info.originSpan = originSpan;
    info.top3MinPairDiff = top3MinPairDiff;
    info.lockOriginRaw0 = round(mean(top3Origins));
end

function printRegionalPeakPoolSnapshot(chunkIdx, poolScores, poolOriginsRaw, poolPeakAbsRaw, poolPreambles)
    fprintf('[Chunk %d] 区域峰值池快照:\n', chunkIdx);
    if isempty(poolScores)
        fprintf('  (空)\n');
        return;
    end

    n = numel(poolScores);
    rank = (1:n).';
    T = table(rank, poolOriginsRaw(:), poolPeakAbsRaw(:), poolScores(:), poolPreambles(:), ...
        'VariableNames', {'rank','origin_raw0','peak_abs_raw0','peak_score','preamble_idx'});
    disp(T);
end

function candTable = matchedFilterPrachTimingAllPreamblesFFT(xDet, ue, chsBase, preambleSet, maxBatchMB)
    xDet = xDet(:);
    Nx = length(xDet);
    nP = numel(preambleSet);
    absx2 = abs(xDet).^2;

    preamble_idx = zeros(nP,1);
    peak_score = zeros(nP,1);
    peak_sample_det = zeros(nP,1);
    start_det_local0 = zeros(nP,1);
    tplLen = zeros(nP,1);
    Eref = zeros(nP,1);
    tpl = cell(nP,1);
    validTpl = false(nP,1);

    for ii = 1:nP
        pIdx = double(preambleSet(ii));
        chs = chsBase;
        chs.PreambleIdx = pIdx;

        ref = ltePRACH(ue, chs);
        ref = ref(:);
        L = length(ref);
        if Nx < L
            continue;
        end
        preamble_idx(ii) = pIdx;
        tpl{ii} = ref;
        tplLen(ii) = L;
        Eref(ii) = sum(abs(ref).^2);
        validTpl(ii) = true;
    end

    if ~any(validTpl)
        candTable = table([], [], [], [], ...
            'VariableNames', {'preamble_idx','peak_score','peak_sample_det','start_det_local0'});
        return;
    end

    validLens = unique(tplLen(validTpl)).';
    maxWorkBytes = max(16 * 1024 * 1024, maxBatchMB * 1024 * 1024);
    bytesPerComplex = 16;  % complex double
    bytesPerReal = 8;      % double

    for L = validLens
        idxGroup = find(validTpl & tplLen == L);
        validIdx = L:Nx;

        Ex = filter(ones(L,1), 1, absx2);
        ExValid = Ex(validIdx);

        Nconv = Nx + L - 1;
        Nfft = 2^nextpow2(Nconv);
        X = fft(xDet, Nfft);

        G = numel(idxGroup);
        workBytesPerTpl = ...
            2 * Nfft * bytesPerComplex + ...
            2 * numel(validIdx) * bytesPerReal;
        batchSize = max(1, floor(maxWorkBytes / max(workBytesPerTpl, 1)));

        for bStart = 1:batchSize:G
            bEnd = min(G, bStart + batchSize - 1);
            idxBatch = idxGroup(bStart:bEnd);
            B = numel(idxBatch);

            Hmat = zeros(Nfft, B);
            for kk = 1:B
                ii = idxBatch(kk);
                mf = conj(flipud(tpl{ii}));
                Hmat(:,kk) = fft(mf, Nfft);
            end

            Yfull = ifft(bsxfun(@times, X, Hmat), Nfft, 1);
            Yvalid = Yfull(validIdx, :);

            ErefBatch = Eref(idxBatch).';
            denom = max(ExValid * ErefBatch, eps);
            score = abs(Yvalid).^2 ./ denom;

            [scoreMaxBatch, idxLocalBatch] = max(score, [], 1);
            kPeakBatch = validIdx(idxLocalBatch);  % 1-based
            start0Batch = kPeakBatch - L;          % 0-based

            peak_score(idxBatch) = scoreMaxBatch(:);
            peak_sample_det(idxBatch) = kPeakBatch(:) - 1;
            start_det_local0(idxBatch) = start0Batch(:);
        end
    end

    candTable = table( ...
        preamble_idx(validTpl), ...
        peak_score(validTpl), ...
        peak_sample_det(validTpl), ...
        start_det_local0(validTpl), ...
        'VariableNames', {'preamble_idx','peak_score','peak_sample_det','start_det_local0'});
end

function x = readIQBlock(filename, startComplexSample, numComplexSamplesToRead)
    fid = fopen(filename, 'rb');
    if fid < 0
        error('无法打开文件: %s', filename);
    end
    cleaner = onCleanup(@() fclose(fid));

    fseek(fid, startComplexSample * 8, 'bof');
    raw = fread(fid, [2, numComplexSamplesToRead], 'float32=>double');
    if size(raw,2) ~= numComplexSamplesToRead
        error('读取样点数不足。');
    end
    x = complex(raw(1,:), raw(2,:)).';
end

