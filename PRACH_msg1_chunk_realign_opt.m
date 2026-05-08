% 完整优化版 PRACH_msg1_chunk_realign
% 优化清单:
%  [O1] matchedFilterPrachTimingAllPreamblesFFT 复用 prachRefCache，消除重复 ltePRACH 调用
%  [O2] estimatePrachHitScoresCached neighborhood 循环向量化（矩阵运算替代逐点 for）
%  [O3] 分块结果用 cell 收集，最后一次性 vertcat（避免 table 逐块拼接 O(n²) 开销）
%  [O4] dedupResultsKeepBest 锚点修复，避免链式误合并
%  [O5] timing FFT 批处理支持 GPU（自动检测 gpuDeviceCount，有 GPU 才启用）
%  [O6] lockOriginSpanRaw 默认值放宽到 50（原 20 raw样点过严，易导致永不锁定）

if exist('MSG1_AUTO_CFG', 'var') && isstruct(MSG1_AUTO_CFG)
    clearvars -except MSG1_AUTO_CFG;
    close all;
else
    clear; clc; close all;
end
tAll = tic;

%% =========================
% [O5] GPU 自动检测
% =========================
useGpu = false;
try
    if gpuDeviceCount('available') > 0
        g = gpuDevice(1);
        useGpu = true;
        fprintf('[GPU] 检测到: %s (%.1f GB)，timing FFT 将使用 GPU 加速。\n', ...
            g.Name, g.TotalMemory/1e9);
    else
        fprintf('[GPU] 未检测到可用 GPU，使用 CPU。\n');
    end
catch
    fprintf('[GPU] GPU 检测失败，使用 CPU。\n');
end

%% =========================
% 1) 用户参数
% =========================
% binFile = 'e:\0326\2\2-0326-oai-uL-2565M-10db-1-1_20260326_150800_032960.bin';

binFile = 'e:\0326\5\5-0326-oai-uL-2565M-30db-1-1_20260326_151621_058299.bin';
% binFile = 'e:\0326\4\4-0326-oai-uL-2565M-20db-1-1_20260326_151304_029050.bin';


outputCsv = 'msg1_chunk_realign_results.csv';

targetPreambleIdx = [];
targetSeq = [];
macLogCsv = '';
targetTimeTolSec = 0.30;
hostToIqTimeBiasSec = 0;
targetPreambleOnlyDetect = false;
targetPickCsv = 'msg1_target_pick.csv';
strictTargetSeqTimeGate = true;
failWhenTargetGateEmpty = true;
failWhenTargetSeqMissingInMac = true;

if ~isempty(targetPreambleIdx)
    targetPreambleIdx = round(double(targetPreambleIdx(1)));
end
if ~isempty(targetSeq)
    targetSeq = round(double(targetSeq(1)));
end

chunkSec = 1.000;
maxChunksToProcess = inf;

% PRACH检测参数
localWinMs  = 2.0;
stepMs      = 1.0;
dupThreshMs = 0.5;
hitScoreMin = 0.005;          % [ACCURACY] 接近零 = 不过滤弱检出，行为同原版
keepOnlyBestPerWindow = false; % [ACCURACY] 保留窗口内所有检出，去重由后续 dedup 负责
hitScoreNeighborhood = -2:2;

% timing参数
timingKnownPreamble = [];
timingTopNToShow = 5;
timingEveryNChunksBeforeLock = 1;

% 日志参数
verboseTimingTopTable = false;
verbosePeakPoolSnapshot = false;
verbosePeakPoolEveryNChunks = 5;

% 速度档位
speedPreset = 'balanced';  % [ACCURACY] fast→balanced: stepMs=1.0, neighborhood=-2:2, timingEveryN=1

% 盲扫保护级别
blindSearchProtection = 'light';

% Msg3前置可靠性门限
minReliableHitScoreForMsg3 = 0.18;

msg1_auto_mode_enabled = false;
msg1_auto_cfg = struct();
if exist('MSG1_AUTO_CFG', 'var') && isstruct(MSG1_AUTO_CFG)
    msg1_auto_mode_enabled = true;
    msg1_auto_cfg = MSG1_AUTO_CFG;

    if isfield(msg1_auto_cfg, 'binFile')
        v = string(msg1_auto_cfg.binFile);
        if strlength(v) > 0
            binFile = char(v);
        end
    end
    if isfield(msg1_auto_cfg, 'outputCsv')
        v = string(msg1_auto_cfg.outputCsv);
        if strlength(v) > 0
            outputCsv = char(v);
        end
    end
    if isfield(msg1_auto_cfg, 'targetPreambleIdx')
        v = double(msg1_auto_cfg.targetPreambleIdx);
        if ~isempty(v)
            targetPreambleIdx = v(:).';
        end
    end
    if isfield(msg1_auto_cfg, 'targetSeq')
        v = double(msg1_auto_cfg.targetSeq);
        if ~isempty(v)
            targetSeq = round(v(1));
        end
    end
    if isfield(msg1_auto_cfg, 'macLogCsv')
        v = string(msg1_auto_cfg.macLogCsv);
        if strlength(v) > 0
            macLogCsv = char(v);
        end
    end
    if isfield(msg1_auto_cfg, 'targetTimeTolSec')
        v = double(msg1_auto_cfg.targetTimeTolSec);
        if isfinite(v) && v > 0
            targetTimeTolSec = v;
        end
    end
    if isfield(msg1_auto_cfg, 'hostToIqTimeBiasSec')
        v = double(msg1_auto_cfg.hostToIqTimeBiasSec);
        if isfinite(v)
            hostToIqTimeBiasSec = v;
        end
    end
    if isfield(msg1_auto_cfg, 'targetPreambleOnlyDetect')
        targetPreambleOnlyDetect = logical(msg1_auto_cfg.targetPreambleOnlyDetect);
    end
    if isfield(msg1_auto_cfg, 'targetPickCsv')
        v = string(msg1_auto_cfg.targetPickCsv);
        if strlength(v) > 0
            targetPickCsv = char(v);
        end
    end
    if isfield(msg1_auto_cfg, 'strictTargetSeqTimeGate')
        strictTargetSeqTimeGate = logical(msg1_auto_cfg.strictTargetSeqTimeGate);
    end
    if isfield(msg1_auto_cfg, 'failWhenTargetGateEmpty')
        failWhenTargetGateEmpty = logical(msg1_auto_cfg.failWhenTargetGateEmpty);
    end
    if isfield(msg1_auto_cfg, 'failWhenTargetSeqMissingInMac')
        failWhenTargetSeqMissingInMac = logical(msg1_auto_cfg.failWhenTargetSeqMissingInMac);
    end
    if isfield(msg1_auto_cfg, 'chunkSec')
        v = double(msg1_auto_cfg.chunkSec);
        if isfinite(v) && v > 0
            chunkSec = v;
        end
    end
    if isfield(msg1_auto_cfg, 'maxChunksToProcess')
        v = double(msg1_auto_cfg.maxChunksToProcess);
        if isfinite(v) && v > 0
            maxChunksToProcess = v;
        end
    end
    if isfield(msg1_auto_cfg, 'localWinMs')
        v = double(msg1_auto_cfg.localWinMs);
        if isfinite(v) && v > 0
            localWinMs = v;
        end
    end
    if isfield(msg1_auto_cfg, 'stepMs')
        v = double(msg1_auto_cfg.stepMs);
        if isfinite(v) && v > 0
            stepMs = v;
        end
    end
    if isfield(msg1_auto_cfg, 'dupThreshMs')
        v = double(msg1_auto_cfg.dupThreshMs);
        if isfinite(v) && v > 0
            dupThreshMs = v;
        end
    end
    if isfield(msg1_auto_cfg, 'hitScoreMin')
        v = double(msg1_auto_cfg.hitScoreMin);
        if isfinite(v) && v >= 0
            hitScoreMin = v;
        end
    end
    if isfield(msg1_auto_cfg, 'keepOnlyBestPerWindow')
        keepOnlyBestPerWindow = logical(msg1_auto_cfg.keepOnlyBestPerWindow);
    end
    if isfield(msg1_auto_cfg, 'hitScoreNeighborhood')
        v = double(msg1_auto_cfg.hitScoreNeighborhood);
        if ~isempty(v)
            hitScoreNeighborhood = v(:).';
        end
    end
    if isfield(msg1_auto_cfg, 'timingKnownPreamble')
        v = double(msg1_auto_cfg.timingKnownPreamble);
        if ~isempty(v)
            timingKnownPreamble = round(v(:).');
        end
    end
    if isfield(msg1_auto_cfg, 'timingTopNToShow')
        v = double(msg1_auto_cfg.timingTopNToShow);
        if isfinite(v) && v >= 1
            timingTopNToShow = round(v);
        end
    end
    if isfield(msg1_auto_cfg, 'timingEveryNChunksBeforeLock')
        v = double(msg1_auto_cfg.timingEveryNChunksBeforeLock);
        if isfinite(v) && v >= 1
            timingEveryNChunksBeforeLock = round(v);
        end
    end
    if isfield(msg1_auto_cfg, 'verboseTimingTopTable')
        verboseTimingTopTable = logical(msg1_auto_cfg.verboseTimingTopTable);
    end
    if isfield(msg1_auto_cfg, 'verbosePeakPoolSnapshot')
        verbosePeakPoolSnapshot = logical(msg1_auto_cfg.verbosePeakPoolSnapshot);
    end
    if isfield(msg1_auto_cfg, 'verbosePeakPoolEveryNChunks')
        v = double(msg1_auto_cfg.verbosePeakPoolEveryNChunks);
        if isfinite(v) && v >= 1
            verbosePeakPoolEveryNChunks = round(v);
        end
    end
    if isfield(msg1_auto_cfg, 'speedPreset')
        v = string(msg1_auto_cfg.speedPreset);
        if strlength(v) > 0
            speedPreset = char(v);
        end
    end
    if isfield(msg1_auto_cfg, 'blindSearchProtection')
        v = string(msg1_auto_cfg.blindSearchProtection);
        if strlength(v) > 0
            blindSearchProtection = char(v);
        end
    end
    if isfield(msg1_auto_cfg, 'minReliableHitScoreForMsg3')
        v = double(msg1_auto_cfg.minReliableHitScoreForMsg3);
        if isfinite(v) && v >= 0
            minReliableHitScoreForMsg3 = v;
        end
    end
    if isfield(msg1_auto_cfg, 'useGpu')
        useGpu = logical(msg1_auto_cfg.useGpu);
    end

    fprintf('[AUTO][Msg1] 已注入自动参数: bin=%s, output=%s, targetPreamble=%s, macLog=%s\n', ...
        binFile, outputCsv, mat2str(targetPreambleIdx), macLogCsv);
end

if ~isempty(targetPreambleIdx)
    targetPreambleIdx = round(double(targetPreambleIdx(1)));
end
if ~isempty(targetSeq)
    targetSeq = round(double(targetSeq(1)));
end

switch lower(string(speedPreset))
    case "balanced"
    case "fast"
        stepMs = max(stepMs, 2.0);
        hitScoreNeighborhood = 0;
        timingEveryNChunksBeforeLock = 2;
        verboseTimingTopTable = false;
        verbosePeakPoolSnapshot = false;
        if ~isempty(targetPreambleIdx)
            targetPreambleOnlyDetect = true;
        end
    case "ultra"
        chunkSec = max(chunkSec, 2.0);
        stepMs = max(stepMs, 4.0);
        hitScoreNeighborhood = 0;
        timingEveryNChunksBeforeLock = 4;
        keepOnlyBestPerWindow = true;
        verboseTimingTopTable = false;
        verbosePeakPoolSnapshot = false;
        if ~isempty(targetPreambleIdx)
            targetPreambleOnlyDetect = true;
        end
    otherwise
        error('未知speedPreset=%s，允许: balanced|fast|ultra', string(speedPreset));
end

isBlindSearch = isempty(targetPreambleIdx);
if isBlindSearch
    mode = lower(string(blindSearchProtection));
    switch mode
        case "off"
        case "light"
            keepOnlyBestPerWindow = false;
            hitScoreMin = min(hitScoreMin, 0.07);
            stepMs = min(stepMs, 1.0);
            timingEveryNChunksBeforeLock = 1;
            if isnumeric(hitScoreNeighborhood) && isscalar(hitScoreNeighborhood) && hitScoreNeighborhood == 0
                hitScoreNeighborhood = -2:2;
            end
        case "strong"
            keepOnlyBestPerWindow = false;
            hitScoreMin = min(hitScoreMin, 0.06);
            timingEveryNChunksBeforeLock = 1;
            stepMs = min(stepMs, 1.0);
            if isnumeric(hitScoreNeighborhood) && isscalar(hitScoreNeighborhood) && hitScoreNeighborhood == 0
                hitScoreNeighborhood = -1:1;
            end
        otherwise
            error('未知blindSearchProtection=%s，允许: off|light|strong', string(blindSearchProtection));
    end
    fprintf('[盲扫保护] mode=%s: stepMs=%.1f, timingEveryN=%d, hitScoreMin=%.3f, keepOnlyBestPerWindow=%d, neighborhood=%s\n', ...
        mode, stepMs, timingEveryNChunksBeforeLock, hitScoreMin, keepOnlyBestPerWindow, mat2str(hitScoreNeighborhood));
end

% [O6] lockOriginSpanRaw 放宽到 50（原 20 过严，连续不锁拖慢全流程）
lockScoreThresh = 0.01;
lockOriginSpanRaw = 50;            % [O6FIX] 原值 20 过严，放宽至 50
lockPeakMergeRaw = [];
% [FIX1] 原值 0.12/0.14 过高，导致低SNR场景 timing 永远不可信、锚点无法建立
% 若确认信号存在但 score 偏低，可将二者降至 0.005/0.01 甚至 0
timingMinAdoptScore = 0.005;
timingMinLockScore  = 0.01;

timingMaxBatchMB = 2048;

if msg1_auto_mode_enabled
    if isfield(msg1_auto_cfg, 'lockScoreThresh')
        v = double(msg1_auto_cfg.lockScoreThresh);
        if isfinite(v) && v >= 0
            lockScoreThresh = v;
        end
    end
    if isfield(msg1_auto_cfg, 'lockOriginSpanRaw')
        v = double(msg1_auto_cfg.lockOriginSpanRaw);
        if isfinite(v) && v >= 0
            lockOriginSpanRaw = round(v);
        end
    end
    if isfield(msg1_auto_cfg, 'lockPeakMergeRaw')
        v = double(msg1_auto_cfg.lockPeakMergeRaw);
        if isfinite(v) && v > 0
            lockPeakMergeRaw = round(v);
        end
    end
    if isfield(msg1_auto_cfg, 'timingMinAdoptScore')
        v = double(msg1_auto_cfg.timingMinAdoptScore);
        if isfinite(v) && v >= 0
            timingMinAdoptScore = v;
        end
    end
    if isfield(msg1_auto_cfg, 'timingMinLockScore')
        v = double(msg1_auto_cfg.timingMinLockScore);
        if isfinite(v) && v >= 0
            timingMinLockScore = v;
        end
    end
    if isfield(msg1_auto_cfg, 'timingMaxBatchMB')
        v = double(msg1_auto_cfg.timingMaxBatchMB);
        if isfinite(v) && v > 0
            timingMaxBatchMB = v;
        end
    end
end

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

if msg1_auto_mode_enabled
    if isfield(msg1_auto_cfg, 'rawFs')
        v = double(msg1_auto_cfg.rawFs);
        if isfinite(v) && v > 0
            rawFs = v;
        end
    end
    if isfield(msg1_auto_cfg, 'detFs')
        v = double(msg1_auto_cfg.detFs);
        if isfinite(v) && v > 0
            detFs = v;
        end
    end
    if isfield(msg1_auto_cfg, 'decim')
        v = double(msg1_auto_cfg.decim);
        if isfinite(v) && v >= 1
            decim = round(v);
        end
    end
    if isfield(msg1_auto_cfg, 'ue') && isstruct(msg1_auto_cfg.ue)
        ue = mergeStructFields(ue, msg1_auto_cfg.ue);
    end
    if isfield(msg1_auto_cfg, 'chs') && isstruct(msg1_auto_cfg.chs)
        chs = mergeStructFields(chs, msg1_auto_cfg.chs);
    end
end

infoPRACH = ltePRACHInfo(ue, chs);
if abs(infoPRACH.SamplingRate - detFs) > 1
    error('当前配置期望采样率为 %.3f MHz，而脚本设定detFs为 %.3f MHz。', ...
        infoPRACH.SamplingRate/1e6, detFs/1e6);
end

allPreambles = (0:63).';
if targetPreambleOnlyDetect && ~isempty(targetPreambleIdx)
    searchPreambles = unique(round(double(targetPreambleIdx(:))));
else
    searchPreambles = allPreambles;
end

% [FIX2] timing 始终用全部 preamble（或 timingKnownPreamble）做匹配滤波，
%        不受 targetPreambleOnlyDetect 限制，避免 timing score 偏低导致锚点无法建立
if isempty(timingKnownPreamble)
    timingPreambleSet = allPreambles;   % 原版行为：timing 总是搜全部 64 个
else
    timingPreambleSet = timingKnownPreamble(:);
end

% 预生成PRACH参考序列缓存（主检测 + timing均复用）
prachRefCache = buildPrachRefCache(ue, chs, searchPreambles);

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
totalSeconds = numRawSamples / rawFs;

chunkRawSamples = max(1, round(chunkSec * rawFs));
numChunks = ceil(numRawSamples / chunkRawSamples);
if isfinite(maxChunksToProcess)
    numChunks = min(numChunks, maxChunksToProcess);
end

fprintf('文件: %s\n', binFile);
fprintf('总时长: %.3f s，分段时长: %.3f ms，分段数: %d\n', ...
    totalSeconds, chunkRawSamples/rawFs*1e3, numChunks);
fprintf('速度档位: %s, stepMs=%.1f, timingEveryN=%d, hitScoreNeighborhood=%s\n', ...
    string(speedPreset), stepMs, timingEveryNChunksBeforeLock, mat2str(hitScoreNeighborhood));
fprintf('检测策略: targetPreamble=%s, keepOnlyBestPerWindow=%d, hitScoreMin=%.6g\n', ...
    mat2str(targetPreambleIdx), keepOnlyBestPerWindow, hitScoreMin);
fprintf('Msg3前置可靠性门限: hit_score >= %.6g\n', minReliableHitScoreForMsg3);
fprintf('Timing可信门限: adopt>=%.6g, timingLock>=%.6g, lockScoreThresh>=%.6g, effectiveLock>=%.6g\n', ...
    timingMinAdoptScore, timingMinLockScore, lockScoreThresh, max(lockScoreThresh, timingMinLockScore));
fprintf('[O6] lockOriginSpanRaw = %d (放宽后)\n', lockOriginSpanRaw);

targetExpectedSec = NaN;
targetPickedSeq = NaN;
if ~isempty(targetPreambleIdx)
    if ~isempty(macLogCsv) && isfile(macLogCsv)
        [targetExpectedSec, targetPickedSeq] = inferExpectedMsg1SecFromMacCsv(macLogCsv, targetPreambleIdx, targetSeq);
        if isfinite(targetExpectedSec)
            targetExpectedSec = targetExpectedSec + hostToIqTimeBiasSec;
            fprintf('[TargetRef] preamble=%d, seq=%g, expected_msg1_time=%.6fs (bias=%+.6fs)\n', ...
                targetPreambleIdx, targetPickedSeq, targetExpectedSec, hostToIqTimeBiasSec);
        elseif ~isempty(targetSeq) && failWhenTargetSeqMissingInMac
            error('[TargetRef] targetSeq=%d 在 MAC CSV 中未找到，请检查targetSeq/macLogCsv。', targetSeq);
        end
    elseif ~isempty(targetSeq)
        warning('已设置targetSeq=%d，但macLogCsv为空/不存在，无法按seq做时间对齐。', targetSeq);
    end
end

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
state.topScores = -inf(5,1);
state.topOriginsRaw = nan(5,1);
state.topPreambles = nan(5,1);
state.poolScores = zeros(0,1);
state.poolOriginsRaw = zeros(0,1);
state.poolPeakAbsRaw = zeros(0,1);
state.poolPreambles = zeros(0,1);
state.poolChunks = zeros(0,1);
state.chunkStartsRaw = zeros(numChunks,1);
state.chunkLensRaw = zeros(numChunks,1);
state.chunkDone = 0;

% [O3] 用 cell 收集分块结果，最后一次性合并
chunkResultsCell = cell(numChunks, 1);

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
        runTimingNow = isempty(state.bestOriginDet0) || ...
            (timingEveryNChunksBeforeLock <= 1) || ...
            (mod(c-1, timingEveryNChunksBeforeLock) == 0);

        if runTimingNow
            t0 = tic;
            % [O1] 传入 prachRefCache + useGpu，避免 timing 内部重复调用 ltePRACH
            timingCandidates = matchedFilterPrachTimingAllPreamblesFFT( ...
                xDet, ue, chs, timingPreambleSet, timingMaxBatchMB, prachRefCache, useGpu);
            timeTiming = timeTiming + toc(t0);

            if isempty(timingCandidates)
                fprintf('\n[Chunk %d] timing无候选。', c);
                if isempty(state.bestOriginDet0)
                    fprintf(' 尚未建立起点，跳过该段检测。\n');
                    if verbosePeakPoolSnapshot && (verbosePeakPoolEveryNChunks <= 1 || mod(c, verbosePeakPoolEveryNChunks) == 0)
                        printRegionalPeakPoolSnapshot(c, state.poolScores, state.poolOriginsRaw, state.poolPeakAbsRaw, state.poolPreambles);
                    end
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
                isTimingTrusted = (newScore >= timingMinAdoptScore);
                effectiveLockScoreThresh = max(lockScoreThresh, timingMinLockScore);

                fprintf('\n[Chunk %d] timing best: preamble=%d, score=%.6f, originRaw0=%d\n', ...
                    c, best.preamble_idx, newScore, newOriginRaw0);
                if ~isTimingTrusted
                    fprintf('  [Timing低置信] score=%.6f < adopt阈值%.3f，本段不更新锚点。\n', ...
                        newScore, timingMinAdoptScore);
                end
                if verboseTimingTopTable
                    disp(timingCandidates(1:min(timingTopNToShow, height(timingCandidates)), :));
                end

                if isTimingTrusted
                    [state.poolScores, state.poolOriginsRaw, state.poolPeakAbsRaw, state.poolPreambles, state.poolChunks] = ...
                        updateRegionalPeakPool( ...
                            state.poolScores, state.poolOriginsRaw, state.poolPeakAbsRaw, state.poolPreambles, state.poolChunks, ...
                            timingCandidates, chunkStartDet, subframeLenDet, decim, c, ...
                            effectiveLockScoreThresh, lockPeakMergeRaw);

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
                else
                    if isempty(state.bestOriginDet0)
                        fprintf('  [Timing低置信] 且尚无历史锚点，跳过本段检测。\n');
                        continue;
                    end
                    timingScoreTag = state.bestTimingScore;
                end

                [canLock, lockInfo] = checkOriginLock( ...
                    state.topScores, state.topOriginsRaw, ...
                    effectiveLockScoreThresh, lockOriginSpanRaw);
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
        else
            fprintf('\n[Chunk %d] 跳过timing(每%d段一次)，沿用originRaw0=%d\n', ...
                c, timingEveryNChunksBeforeLock, state.bestOriginRaw0);
        end
    end

    if verbosePeakPoolSnapshot && (verbosePeakPoolEveryNChunks <= 1 || mod(c, verbosePeakPoolEveryNChunks) == 0)
        printRegionalPeakPoolSnapshot(c, state.poolScores, state.poolOriginsRaw, state.poolPeakAbsRaw, state.poolPreambles);
    end

    if isempty(state.bestOriginDet0)
        continue;
    end

    tD = tic;
    currRes = detectOneChunkWithOrigin( ...
        xDet, c, chunkRawStart, rawFs, decim, ...
        localWinSamplesDet, stepSamplesDet, ...
        state.bestOriginDet0, ue, chs, searchPreambles, timingScoreTag, ...
        hitScoreMin, keepOnlyBestPerWindow, prachRefCache, hitScoreNeighborhood);
    timeDetect = timeDetect + toc(tD);

    % [O3] 存入 cell，不做 table 拼接
    if ~isempty(currRes)
        chunkResultsCell{c} = currRes;
    end
end

%% =========================
% [O3] 一次性合并所有分块结果
% =========================
nonEmpty = chunkResultsCell(~cellfun('isempty', chunkResultsCell));
emptyTable = table([], [], [], [], [], [], [], ...
    'VariableNames', {'chunk_idx','abs_sample_raw','time_sec','preamble_idx','offset_in_window_det','timing_score','hit_score'});
if isempty(nonEmpty)
    state.results = emptyTable;
else
    state.results = vertcat(nonEmpty{:});
end

%% =========================
% 6) 全局去重与输出MSG1结果
% =========================
tPost = tic;
results = state.results;
if ~isempty(results)
    results = dedupResultsKeepBest(results, dupThreshSamplesRaw);
    results.is_reliable_for_msg3 = (results.hit_score >= minReliableHitScoreForMsg3);
    if isfinite(targetExpectedSec)
        results.time_err_to_target_sec = abs(results.time_sec - targetExpectedSec);
        results.in_target_time_window = (results.time_err_to_target_sec <= targetTimeTolSec);
    end

    if strictTargetSeqTimeGate && ~isempty(targetSeq) && isfinite(targetExpectedSec)
        gate = (results.preamble_idx == targetPreambleIdx) & results.in_target_time_window;
        nGate = nnz(gate);
        if nGate > 0
            results = results(gate,:);
            fprintf('[TargetGate] 已按 seq=%d 时间窗过滤，保留 %d 条候选。\n', targetSeq, nGate);
        else
            idxPre = (results.preamble_idx == targetPreambleIdx);
            if any(idxPre)
                minErrPre = min(abs(results.time_sec(idxPre) - targetExpectedSec));
            else
                minErrPre = inf;
            end
            minErrAll = min(abs(results.time_sec - targetExpectedSec));
            if failWhenTargetGateEmpty
                error(['[TargetGate] seq=%d 时间窗内无候选(|dt|<=%.3fs)。' ...
                    ' targetPreamble最小|dt|=%.6fs, 全体最小|dt|=%.6fs。请先修正hostToIqTimeBiasSec。'], ...
                    targetSeq, targetTimeTolSec, minErrPre, minErrAll);
            else
                warning('[TargetGate] seq=%d 时间窗内无候选(|dt|<=%.3fs)。保留原结果供排查。', targetSeq, targetTimeTolSec);
            end
        end
    end
end

if strictTargetSeqTimeGate && ~isempty(targetSeq) && isfinite(targetExpectedSec) && isempty(results) && failWhenTargetGateEmpty
    error('[TargetGate] PRACH检出为空，无法对齐seq=%d。请先检查Msg1检测参数或放宽hitScoreMin。', targetSeq);
end
timePost = toc(tPost);

fprintf('\n================ MSG1结果 ================\n');
fprintf('总检出: %d\n', height(results));
showN = min(30, height(results));
if showN > 0
    fprintf('控制台仅显示前%d条(完整结果见CSV):\n', showN);
    disp(results(1:showN,:));
end
if ~isempty(results)
    nReliable = sum(results.is_reliable_for_msg3);
    fprintf('可用于Msg3的可靠候选: %d / %d (阈值=%.3f)\n', nReliable, height(results), minReliableHitScoreForMsg3);
    if nReliable == 0
        warning('当前检出均为弱候选(hit_score过低)，不建议直接送Msg3解码。');
    end
end
fprintf('注: timing_score是chunk级标签；hit_score才是每条检测的独立匹配分数。\n');

% 面向目标事件的可信度挑选（可选）
if ~isempty(targetPreambleIdx)
    expectedSec = targetExpectedSec;
    pickedSeq = targetPickedSeq;
    if ~isfinite(expectedSec) && ~isempty(macLogCsv) && isfile(macLogCsv)
        [expectedSec, pickedSeq] = inferExpectedMsg1SecFromMacCsv(macLogCsv, targetPreambleIdx, targetSeq);
    end

    tgt = results(results.preamble_idx == targetPreambleIdx, :);
    if isempty(tgt)
        fprintf('[TargetPick] preamble=%d 未在结果中出现。\n', targetPreambleIdx);
    else
        if isfinite(expectedSec)
            tgt.time_err_sec = abs(tgt.time_sec - expectedSec);
            tgt = sortrows(tgt, 'time_err_sec', 'ascend');
            pick = tgt(1,:);
            conf = exp(-(pick.time_err_sec / max(targetTimeTolSec, 1e-6))^2);
            fprintf(['[TargetPick] preamble=%d, MAC期望时间=%.6fs (seq=%g), 选中time=%.6fs, ' ...
                '|dt|=%.6fs, confidence=%.3f\n'], ...
                targetPreambleIdx, expectedSec, pickedSeq, pick.time_sec, pick.time_err_sec, conf);
            if pick.time_err_sec > targetTimeTolSec
                warning('[TargetPick] 时间偏差超阈值(%.3fs > %.3fs)，该候选可信度偏低。', pick.time_err_sec, targetTimeTolSec);
            end
        else
            tgt = sortrows(tgt, {'hit_score','timing_score','time_sec'}, {'descend','descend','ascend'});
            pick = tgt(1,:);
            conf = NaN;
            fprintf('[TargetPick] preamble=%d, 无MAC时间参照，按timing标签选择time=%.6fs。\n', ...
                targetPreambleIdx, pick.time_sec);
        end

        outPick = pick;
        outPick.target_seq = targetPickedSeq;
        outPick.expected_sec = expectedSec;
        outPick.time_tol_sec = targetTimeTolSec;
        outPick.pick_confidence = conf;
        writetable(outPick, targetPickCsv);
        fprintf('[TargetPick] 已写出: %s\n', resolveDisplayPath(targetPickCsv));
    end
end

fprintf('\n================ 计时统计 ================\n');
fprintf('timing阶段耗时:        %.3f s\n', timeTiming);
fprintf('当前段直接检测耗时:     %.3f s\n', timeDetect);
fprintf('结果汇总/去重耗时:      %.3f s\n', timePost);
fprintf('脚本总耗时:            %.3f s\n', toc(tAll));
fprintf('最终采用的best timing score: %.6f (来自Chunk %d)\n', ...
    state.bestTimingScore, state.bestFromChunk);
if ~(isfinite(state.bestTimingScore) && state.bestTimingScore >= timingMinAdoptScore)
    warning('best timing score较低(%.6f)，当前Msg1锚点可信度不足，建议不要直接送Msg3。', state.bestTimingScore);
end
fprintf('最终采用的originRaw0: %d\n', state.bestOriginRaw0);
fprintf('起点是否锁定: %d', state.originLocked);
if state.originLocked
    fprintf(' (锁定于Chunk %d)\n', state.lockedAtChunk);
else
    fprintf(' (未锁定)\n');
end

writetable(results, outputCsv);
fprintf('MSG1检测结果已写出: %s\n', resolveDisplayPath(outputCsv));

MSG1_AUTO_RESULT = struct();
MSG1_AUTO_RESULT.outputCsv = outputCsv;
MSG1_AUTO_RESULT.targetPickCsv = targetPickCsv;
MSG1_AUTO_RESULT.results = results;
MSG1_AUTO_RESULT.bestTimingScore = state.bestTimingScore;
MSG1_AUTO_RESULT.bestOriginRaw0 = state.bestOriginRaw0;
MSG1_AUTO_RESULT.originLocked = state.originLocked;
MSG1_AUTO_RESULT.targetExpectedSec = targetExpectedSec;
MSG1_AUTO_RESULT.targetPickedSeq = targetPickedSeq;
if exist('outPick', 'var')
    MSG1_AUTO_RESULT.targetPick = outPick;
else
    MSG1_AUTO_RESULT.targetPick = table();
end

%% =========================
% 局部函数
% =========================

function out = mergeStructFields(out, in)
    f = fieldnames(in);
    for ii = 1:numel(f)
        out.(f{ii}) = in.(f{ii});
    end
end

function p = resolveDisplayPath(pIn)
    p = char(string(pIn));
    if isempty(p)
        return;
    end
    if ~isempty(regexp(p, '^[A-Za-z]:[\\/]', 'once')) || startsWith(p, '\\')
        return;
    end
    p = fullfile(pwd, p);
end

function out = detectOneChunkWithOrigin(xDet, chunkIdx, chunkRawStart, rawFs, decim, ...
    localWinSamplesDet, stepSamplesDet, originDet0, ue, chs, searchPreambles, timingScoreTag, ...
    hitScoreMin, keepOnlyBestPerWindow, prachRefCache, hitScoreNeighborhood)

    xDet = xDet(:);
    chunkDetStart = floor(chunkRawStart / decim);
    chunkDetLen = length(xDet);
    chunkDetEnd = chunkDetStart + chunkDetLen;

    lastStart = chunkDetEnd - localWinSamplesDet;
    emptyOut = table([], [], [], [], [], [], [], ...
        'VariableNames', {'chunk_idx','abs_sample_raw','time_sec','preamble_idx','offset_in_window_det','timing_score','hit_score'});
    if lastStart < chunkDetStart
        out = emptyOut; return;
    end

    n0 = ceil((double(chunkDetStart) - double(originDet0)) / double(stepSamplesDet));
    firstStart = double(originDet0) + double(n0) * double(stepSamplesDet);
    if firstStart > lastStart
        out = emptyOut; return;
    end

    windowStartsDet = firstStart : stepSamplesDet : lastStart;
    nWin = numel(windowStartsDet);
    recChunkC    = cell(nWin,1);
    recAbsRawC   = cell(nWin,1);
    recTimeC     = cell(nWin,1);
    recPreambleC = cell(nWin,1);
    recOffsetC   = cell(nWin,1);
    recScoreTagC = cell(nWin,1);
    recHitScoreC = cell(nWin,1);

    for k = 1:nWin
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

        ind    = double(indout(:));
        offDet = double(offset(:));
        hitScore = estimatePrachHitScoresCached(rxDet, ind, offDet, prachRefCache, hitScoreNeighborhood);

        keepHit = isfinite(hitScore) & (hitScore >= hitScoreMin);
        if ~any(keepHit)
            continue;
        end
        if keepOnlyBestPerWindow && nnz(keepHit) > 1
            tmp = hitScore;
            tmp(~keepHit) = -inf;
            [~, iBest] = max(tmp);
            keepHit = false(size(keepHit));
            keepHit(iBest) = true;
        end

        ind      = ind(keepHit);
        offDet   = offDet(keepHit);
        hitScore = hitScore(keepHit);
        absPosDet = double(gStartDet) + offDet;
        absPosRaw = absPosDet * decim;

        nHit = numel(ind);
        recChunkC{k}    = repmat(chunkIdx, nHit, 1);
        recAbsRawC{k}   = absPosRaw;
        recTimeC{k}     = absPosRaw / rawFs;
        recPreambleC{k} = ind;
        recOffsetC{k}   = offDet;
        recScoreTagC{k} = repmat(double(timingScoreTag), nHit, 1);
        recHitScoreC{k} = hitScore;
    end

    used = ~cellfun('isempty', recChunkC);
    if ~any(used)
        out = emptyOut; return;
    end

    out = table( ...
        vertcat(recChunkC{used}), vertcat(recAbsRawC{used}), vertcat(recTimeC{used}), ...
        vertcat(recPreambleC{used}), vertcat(recOffsetC{used}), ...
        vertcat(recScoreTagC{used}), vertcat(recHitScoreC{used}), ...
        'VariableNames', {'chunk_idx','abs_sample_raw','time_sec','preamble_idx','offset_in_window_det','timing_score','hit_score'});
end

% -------------------------------------------------------------------------
% [O2] 向量化版本：neighborhood 用矩阵切片替代 for 循环
% -------------------------------------------------------------------------
function hitScore = estimatePrachHitScoresCached(rxDet, preambleIdxVec, offsetDetVec, cache, neighborhood)
    n = numel(preambleIdxVec);
    hitScore = zeros(n,1);
    if n == 0; return; end

    x = rxDet(:);
    Nx = numel(x);
    xPow = abs(x).^2;
    xPowCsum = [0; cumsum(xPow)];
    nbhd = neighborhood(:).';  % 行向量

    for ii = 1:n
        p = round(double(preambleIdxVec(ii)));
        if p < 0 || p > 63; continue; end

        idx  = p + 1;
        refConj = cache.refConj{idx};
        L    = cache.len(idx);
        Eref = cache.Eref(idx);
        if isempty(refConj) || L <= 0 || Eref <= 0; continue; end
        if ~isfinite(offsetDetVec(ii)); continue; end

        center = round(offsetDetVec(ii)) + 1;
        cands  = center + nbhd;              % 1×K 候选起点（1-based）
        valid  = (cands >= 1) & (cands + L - 1 <= Nx);
        cands  = cands(valid);
        if isempty(cands); continue; end
        cands  = cands(:).';            % 强制行向量，防止列向量导致 ./ 隐式扩展成矩阵

        % [O2] 矩阵切片：idxMat = L×K，每列为一个候选窗口
        idxMat  = bsxfun(@plus, cands, (0:L-1).');  % L×K
        segs    = x(idxMat);                          % L×K (complex)
        corrVals = abs(refConj.' * segs).^2;           % 1×K

        % 各候选的信号能量（用累积和快速计算）
        Exvec  = xPowCsum(cands + L) - xPowCsum(cands);  % 1×K（与cands同shape）
        denvec = max(Exvec .* Eref, eps);   % 用 .* 替代 *，避免矩阵乘法歧义
        scvec  = corrVals ./ denvec;
        hitScore(ii) = max(scvec(:));       % (:) 强制列向量，max 必返回标量
    end
end

function cache = buildPrachRefCache(ue, chsBase, preambleSet)
    cache.ref     = cell(64,1);
    cache.refConj = cell(64,1);
    cache.len     = zeros(64,1);
    cache.Eref    = zeros(64,1);

    if isempty(preambleSet); preambleSet = (0:63).'; end
    pset = unique(round(double(preambleSet(:))));
    pset = pset(pset >= 0 & pset <= 63);

    for i = 1:numel(pset)
        p = pset(i);
        chs = chsBase;
        chs.PreambleIdx = double(p);
        ref = ltePRACH(ue, chs);
        ref = ref(:);
        cache.ref{p+1}     = ref;
        cache.refConj{p+1} = conj(ref);
        cache.len(p+1)     = numel(ref);
        cache.Eref(p+1)    = sum(abs(ref).^2);
    end
end

% -------------------------------------------------------------------------
% [O4] 锚点修复版 dedupResultsKeepBest
%      原版用相邻对比（链式），会把 A-B-C 三点误合并（即使 A-C 超距）
%      修复：使用组首元素作为固定锚点
% -------------------------------------------------------------------------
function out = dedupResultsKeepBest(in, mergeDistRaw)
    if isempty(in); out = in; return; end

    in = sortrows(in, 'abs_sample_raw');
    n = height(in);
    keep = false(n,1);
    hasScore = any(strcmp('hit_score', in.Properties.VariableNames));

    i = 1;
    while i <= n
        anchor = in.abs_sample_raw(i);   % [O4] 固定锚点（非滑动）
        j = i;
        while j < n && (in.abs_sample_raw(j+1) - anchor) < mergeDistRaw
            j = j + 1;
        end
        if hasScore
            [~, rel] = max(in.hit_score(i:j));
        else
            rel = 1;
        end
        keep(i + rel - 1) = true;
        i = j + 1;
    end

    out = in(keep,:);
end

function [poolScores, poolOriginsRaw, poolPeakAbsRaw, poolPreambles, poolChunks] = ...
    updateRegionalPeakPool(poolScores, poolOriginsRaw, poolPeakAbsRaw, poolPreambles, poolChunks, ...
    timingCandidates, chunkStartDet, subframeLenDet, decim, chunkIdx, ...
    minScoreToRecord, mergeDistRaw)

    if isempty(timingCandidates); return; end

    for i = 1:height(timingCandidates)
        p = double(timingCandidates.preamble_idx(i));
        if p < 0 || p > 63 || floor(p) ~= p; continue; end
        s = double(timingCandidates.peak_score(i));
        if ~(s > minScoreToRecord); continue; end

        gStartDet = double(chunkStartDet) + double(timingCandidates.start_det_local0(i));
        oDet = mod(gStartDet, subframeLenDet);
        oRaw = oDet * decim;
        if ~isfinite(oRaw) || isnan(oRaw); continue; end
        peakDet0 = double(chunkStartDet) + double(timingCandidates.peak_sample_det(i));
        peakRaw0 = peakDet0 * decim;

        if isempty(poolScores)
            poolScores = s; poolOriginsRaw = oRaw;
            poolPeakAbsRaw = peakRaw0; poolPreambles = p; poolChunks = chunkIdx;
            continue;
        end

        dAbs = abs(poolPeakAbsRaw - peakRaw0);
        sameRegion = (dAbs <= mergeDistRaw);
        idxSame = find(sameRegion);
        if ~isempty(idxSame)
            [~, relBest] = max(poolScores(idxSame));
            iMin = idxSame(relBest);
            if s > poolScores(iMin)
                poolScores(iMin) = s; poolOriginsRaw(iMin) = oRaw;
                poolPeakAbsRaw(iMin) = peakRaw0; poolPreambles(iMin) = p; poolChunks(iMin) = chunkIdx;
            end
        else
            poolScores(end+1,1)     = s;       %#ok<AGROW>
            poolOriginsRaw(end+1,1) = oRaw;    %#ok<AGROW>
            poolPeakAbsRaw(end+1,1) = peakRaw0; %#ok<AGROW>
            poolPreambles(end+1,1)  = p;       %#ok<AGROW>
            poolChunks(end+1,1)     = chunkIdx; %#ok<AGROW>
        end
    end

    [poolScores, ord] = sort(poolScores, 'descend');
    poolOriginsRaw = poolOriginsRaw(ord);
    poolPeakAbsRaw = poolPeakAbsRaw(ord);
    poolPreambles  = poolPreambles(ord);
    poolChunks     = poolChunks(ord);
end

function [topScores, topOriginsRaw, topPreambles] = getTopKFromPeakPool(poolScores, poolOriginsRaw, poolPreambles, K)
    topScores    = -inf(K,1);
    topOriginsRaw = nan(K,1);
    topPreambles  = nan(K,1);
    if isempty(poolScores); return; end
    nTake = min(K, numel(poolScores));
    topScores(1:nTake)     = poolScores(1:nTake);
    topOriginsRaw(1:nTake) = poolOriginsRaw(1:nTake);
    topPreambles(1:nTake)  = poolPreambles(1:nTake);
end

function [locked, info] = checkOriginLock(topScores, topOriginsRaw, scoreThresh, originSpanThresh)
    info = struct('numRecorded', 0, 'top3Scores', [-inf -inf -inf], ...
        'top3Origins', [nan nan nan], 'originSpan', inf, ...
        'top3MinPairDiff', inf, 'lockOriginRaw0', nan);
    locked = false;

    validRec = isfinite(topScores) & ~isnan(topOriginsRaw) & (topScores > -inf);
    info.numRecorded = sum(validRec);

    if numel(topScores) < 3 || numel(topOriginsRaw) < 3 || info.numRecorded < 3; return; end
    top3Scores  = topScores(1:3);
    top3Origins = topOriginsRaw(1:3);
    info.top3Scores  = top3Scores(:).';
    info.top3Origins = top3Origins(:).';

    d12 = abs(top3Origins(1)-top3Origins(2));
    d13 = abs(top3Origins(1)-top3Origins(3));
    d23 = abs(top3Origins(2)-top3Origins(3));
    info.top3MinPairDiff = min([d12,d13,d23]);

    if any(~isfinite(top3Scores)) || any(isnan(top3Origins)); return; end
    if any(top3Scores < scoreThresh); return; end

    originSpan = max(top3Origins) - min(top3Origins);
    info.originSpan = originSpan;
    if originSpan > originSpanThresh; return; end

    locked = true;
    info.top3MinPairDiff = min([d12,d13,d23]);
    info.lockOriginRaw0  = round(mean(top3Origins));
end

function printRegionalPeakPoolSnapshot(chunkIdx, poolScores, poolOriginsRaw, poolPeakAbsRaw, poolPreambles)
    fprintf('[Chunk %d] 区域峰值池快照:\n', chunkIdx);
    if isempty(poolScores); fprintf('  (空)\n'); return; end
    n = numel(poolScores);
    rank = (1:n).';
    T = table(rank, poolOriginsRaw(:), poolPeakAbsRaw(:), poolScores(:), poolPreambles(:), ...
        'VariableNames', {'rank','origin_raw0','peak_abs_raw0','peak_score','preamble_idx'});
    disp(T);
end

% -------------------------------------------------------------------------
% [O1][O5] 优化版 matchedFilterPrachTimingAllPreamblesFFT
%   新增参数: refCache（复用预生成序列）, useGpu（启用 GPU FFT）
% -------------------------------------------------------------------------
function candTable = matchedFilterPrachTimingAllPreamblesFFT(xDet, ue, chsBase, preambleSet, maxBatchMB, refCache, useGpu)
    xDet = xDet(:);
    Nx   = length(xDet);
    nP   = numel(preambleSet);
    absx2 = abs(xDet).^2;

    preamble_idx    = zeros(nP,1);
    peak_score      = zeros(nP,1);
    peak_sample_det = zeros(nP,1);
    start_det_local0 = zeros(nP,1);
    tplLen  = zeros(nP,1);
    Eref    = zeros(nP,1);
    tpl     = cell(nP,1);
    validTpl = false(nP,1);

    for ii = 1:nP
        pIdx = double(preambleSet(ii));
        cidx = pIdx + 1;

        % [O1] 复用 refCache，不再调用 ltePRACH
        if ~isempty(refCache) && ~isempty(refCache.ref{cidx})
            ref = refCache.ref{cidx};
            L   = refCache.len(cidx);
            Er  = refCache.Eref(cidx);
        else
            chs = chsBase; chs.PreambleIdx = pIdx;
            ref = ltePRACH(ue, chs); ref = ref(:);
            L   = length(ref);
            Er  = sum(abs(ref).^2);
        end

        if Nx < L; continue; end
        preamble_idx(ii) = pIdx;
        tpl{ii}   = ref;
        tplLen(ii) = L;
        Eref(ii)   = Er;
        validTpl(ii) = true;
    end

    if ~any(validTpl)
        candTable = table([], [], [], [], ...
            'VariableNames', {'preamble_idx','peak_score','peak_sample_det','start_det_local0'});
        return;
    end

    validLens    = unique(tplLen(validTpl)).';
    maxWorkBytes = max(16*1024*1024, maxBatchMB*1024*1024);
    bytesPerComplex = 16;
    bytesPerReal    = 8;

    for L = validLens
        idxGroup = find(validTpl & tplLen == L);
        validIdx = L:Nx;

        Ex = filter(ones(L,1), 1, absx2);
        ExValid = Ex(validIdx);

        Nconv = Nx + L - 1;
        Nfft  = 2^nextpow2(Nconv);

        % [O5] GPU 路径
        if useGpu
            try
                xDet_g  = gpuArray(xDet);
                X_g     = fft(xDet_g, Nfft);
                ExValid_g = gpuArray(ExValid);
                gpuOk   = true;
            catch
                useGpu = false;
                gpuOk  = false;
                warning('[GPU] GPU FFT 失败，回退 CPU。');
            end
        else
            gpuOk = false;
        end

        if ~gpuOk
            X = fft(xDet, Nfft);
        end

        G = numel(idxGroup);
        workBytesPerTpl = 2*Nfft*bytesPerComplex + 2*numel(validIdx)*bytesPerReal;
        batchSize = max(1, floor(maxWorkBytes / max(workBytesPerTpl, 1)));

        for bStart = 1:batchSize:G
            bEnd     = min(G, bStart + batchSize - 1);
            idxBatch = idxGroup(bStart:bEnd);
            B        = numel(idxBatch);

            % [SPEEDUP] 先在 CPU 上批量构建 Hmat（zero-pad + 一次性 fft），
            %           再整块传入 GPU，避免逐列 gpuArray 的传输开销
            HmatCpu = zeros(Nfft, B);
            for kk = 1:B
                ii = idxBatch(kk);
                mf = conj(flipud(tpl{ii}));
                HmatCpu(1:L, kk) = mf;   % 其余行已是 0
            end
            if gpuOk
                Hmat    = fft(gpuArray(HmatCpu), Nfft, 1);
                Yfull   = ifft(X_g .* Hmat, Nfft, 1);
                Yvalid  = gather(Yfull(validIdx, :));
                ErefBatch = Eref(idxBatch).';
                denom   = max(gather(ExValid_g) * ErefBatch, eps);
            else
                Hmat   = fft(HmatCpu, Nfft, 1);
                Yfull  = ifft(X .* Hmat, Nfft, 1);
                Yvalid = Yfull(validIdx, :);
                ErefBatch = Eref(idxBatch).';
                denom  = max(ExValid * ErefBatch, eps);
            end

            score = abs(Yvalid).^2 ./ denom;
            [scoreMaxBatch, idxLocalBatch] = max(score, [], 1);
            kPeakBatch  = validIdx(idxLocalBatch);
            start0Batch = kPeakBatch - L;

            peak_score(idxBatch)       = scoreMaxBatch(:);
            peak_sample_det(idxBatch)  = kPeakBatch(:) - 1;
            start_det_local0(idxBatch) = start0Batch(:);
        end
    end

    candTable = table( ...
        preamble_idx(validTpl), peak_score(validTpl), ...
        peak_sample_det(validTpl), start_det_local0(validTpl), ...
        'VariableNames', {'preamble_idx','peak_score','peak_sample_det','start_det_local0'});
end

function x = readIQBlock(filename, startComplexSample, numComplexSamplesToRead)
    fid = fopen(filename, 'rb');
    if fid < 0; error('无法打开文件: %s', filename); end
    cleaner = onCleanup(@() fclose(fid));
    fseek(fid, startComplexSample * 8, 'bof');
    raw = fread(fid, [2, numComplexSamplesToRead], 'float32=>double');
    if size(raw,2) ~= numComplexSamplesToRead
        error('读取样点数不足。');
    end
    x = complex(raw(1,:), raw(2,:)).';
end

function [expectedSec, pickedSeq] = inferExpectedMsg1SecFromMacCsv(macLogCsv, targetPreambleIdx, targetSeq)
    expectedSec = NaN; pickedSeq = NaN;
    try
        T = readLooseCsvTable(macLogCsv);
    catch
        try
            T = readtable(macLogCsv, 'VariableNamingRule', 'preserve');
        catch
            T = readtable(macLogCsv);
        end
    end

    vnames  = T.Properties.VariableNames;
    colPre  = findCol(vnames, {'preamble_index','preamble_idx'});
    colSeq  = findCol(vnames, {'seq'});
    colTs   = findCol(vnames, {'msg1_timestamp'});
    colConn = findCol(vnames, {'rrc_connected'});
    colSetup = findCol(vnames, {'rrc_setup_complete'});
    colSucc = findCol(vnames, {'success_level'});

    if isempty(colPre) || isempty(colSeq) || isempty(colTs); return; end

    pre  = toDoubleVec(T.(colPre));
    seq  = toDoubleVec(T.(colSeq));
    rows = find(isfinite(pre) & (round(pre) == round(double(targetPreambleIdx))));
    if isempty(rows); return; end

    if ~isempty(targetSeq)
        m = rows(round(seq(rows)) == round(double(targetSeq)));
        if ~isempty(m); row = m(1); else; return; end
    else
        score = zeros(height(T),1);
        if ~isempty(colConn),  score = score + 100 * fillMissingNum(toDoubleVec(T.(colConn))); end
        if ~isempty(colSetup), score = score + 10  * fillMissingNum(toDoubleVec(T.(colSetup))); end
        if ~isempty(colSucc)
            sTxt = lower(string(T.(colSucc)));
            for i = 1:numel(sTxt)
                if contains(sTxt(i),'strong'); score(i)=score(i)+3;
                elseif contains(sTxt(i),'weak'); score(i)=score(i)+1; end
            end
        end
        [~, iBest] = max(score(rows));
        row = rows(iBest);
    end

    pickedSeq = seq(row);
    startSec  = parseStartSecFromCsvFilename(macLogCsv);
    if ~isfinite(startSec); return; end
    msgSec = parseClockSec(T{row, colTs});
    if ~isfinite(msgSec); return; end

    expectedSec = msgSec - startSec;
    if expectedSec < -43200; expectedSec = expectedSec + 86400;
    elseif expectedSec > 43200; expectedSec = expectedSec - 86400; end
end

function col = findCol(vnames, candidates)
    col = ''; low = lower(string(vnames));
    for i = 1:numel(candidates)
        idx = find(low == lower(string(candidates{i})), 1, 'first');
        if ~isempty(idx); col = vnames{idx}; return; end
    end
end

function v = toDoubleVec(x)
    if isnumeric(x); v = double(x); return; end
    s = strtrim(strrep(string(x), '''', ''));
    v = str2double(s);
end

function y = fillMissingNum(x)
    y = x; y(~isfinite(y)) = 0;
end

function sec = parseStartSecFromCsvFilename(p)
    sec = NaN;
    [~, name, ~] = fileparts(p);
    tok = regexp(name, '_(\d{8})_(\d{6})_(\d{6})$', 'tokens', 'once');
    if isempty(tok); return; end
    hhmmss = tok{2}; uu = str2double(tok{3});
    hh = str2double(hhmmss(1:2)); mm = str2double(hhmmss(3:4)); ss = str2double(hhmmss(5:6));
    if any(~isfinite([hh mm ss uu])); return; end
    sec = hh*3600 + mm*60 + ss + uu*1e-6;
end

function sec = parseClockSec(x)
    sec = NaN;
    s = strtrim(strrep(char(string(x)), '''', ''));
    tok = regexp(s, '^(\d{2}):(\d{2}):(\d{2})', 'tokens', 'once');
    if isempty(tok); return; end
    hh = str2double(tok{1}); mm = str2double(tok{2}); ss = str2double(tok{3});
    frac = 0;
    dotPos = strfind(s, '.');
    if ~isempty(dotPos)
        fracTxt = extractAfter(string(s), dotPos(1));
        fracTxt = regexprep(fracTxt, '[^0-9].*$', '');
        if strlength(fracTxt) > 0
            frac = str2double("0." + fracTxt);
        end
    end
    if any(~isfinite([hh mm ss frac])); return; end
    sec = hh*3600 + mm*60 + ss + frac;
end
