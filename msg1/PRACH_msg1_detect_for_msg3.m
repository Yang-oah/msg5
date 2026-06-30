% PRACH_msg1_detect_for_msg3.m
% 基于 modified_highspeed 版本：保留 Format 0/1 完整 PRACH waveform 触发逻辑；
% 仅补充候选级 timing + CFO 联合精修与 CFO 补偿。
%
% 流水线注入：Run_Full_Auto_Msg1_Msg3.m 通过设置 MSG1_AUTO_CFG 并调用 run() 注入参数。
% 单独运行：直接编辑下方第1、2节中的参数。
if ~exist('MSG1_AUTO_CFG','var') || ~isstruct(MSG1_AUTO_CFG)
    clear; clc; close all;
    MSG1_AUTO_CFG = struct();
end
tAll = tic;

%% =========================
% 1) 用户参数
% =========================

% binFile = 'D:\9程序代码\0 采集数据\0326\3\3-0326-oai-uL-2565M-20db-1-1_20260326_151059_648459.bin';

% binFile = 'D:\9程序代码\0 采集数据\0414\1\1-0414-dianxin-uL-1755M-20db-1-1_20260414_144059_342494.bin';

binFile = 'D:\9程序代码\0 采集数据\0430\3\3-0430-UL-829.2M-20M-30.72-20db-1-1_20260430_152417_589098.bin';

chunkSec = 1.000;                  % 每个chunk时长(s)
maxChunksToProcess = inf;          % 调试时可改成整数
detectStartSec = 0;%0;                % 检测起始时间(s)，例如3表示从3s开始
detectEndSec = inf;%inf;                % 检测结束时间(s)，例如5表示检测到5s（不含5s）

% detectWinMs  = 2.0;                % 触发后送入ltePRACHDetect的窗口长度(ms)
% peakMinGapMs = 1.0;                % 相邻触发最小间隔(ms)
peakThresh   = 0.01;               % 固定触发阈值下限(归一化相关分数)
peakThreshMode = 'hybrid';         % 'fixed' 或 'hybrid'；hybrid=固定下限+噪声自适应
peakThreshSigma = 6.0;             % 自适应阈值强度(越大越保守)

timingKnownPreamble = [];          % []表示对0:63全部做模板匹配
fftMaxBatchMB = 512;              % FFT批处理内存上限
showTopNPeaks = 10;                % 每个chunk打印前N个触发峰

% ====== Msg3衔接输出配置 ======
% 说明：
%   本配置只用于从最终 results 表中选择一个 Msg1 结果并保存给 Msg3 译码程序；
%   不参与前面的 PRACH 触发、CFO联合精修和 ltePRACHDetect 判决，
%   因此不会改变原程序的检测准确性。
%
% 保存字段：
%   msg1.startDet0 : detFs 采样率下的 0-based Msg1起点样点
%   msg1.timeSec   : IQ 文件内相对时间，单位秒
%   msg1.cfoHz     : Msg1 CFO联合精修得到的 CFO，单位Hz
targetMsg1PreambleIdx = [];     % 若不按preamble过滤，设为 []
targetMsg1TimeSec = NaN;        % 若不按时间约束，设为 NaN
targetMsg1TimeTolSec = 0.50;
selectMsg1Mode = 'first_time';  % first_time | max_score | nearest_time

msg1ForMsg3Mat = 'msg1_for_msg3.mat';
msg1ForMsg3Csv = 'msg1_for_msg3_candidates.csv';

% 流水线输出路径（由 MSG1_AUTO_CFG.outputCsv 注入）；单独运行时留空。
outputCsv = '';
% is_reliable_for_msg3 判定门限（refined_score >= 该值时标记为可靠候选）。
minReliableHitScoreForMsg3 = 0.001;

%% =========================
% 2) 采样率与LTE配置
% % =========================
rawFs = 30.72e6;
% ======OAI数据========
% ue = struct();
% detFs = 15.36e6;
% ue.NULRB      = 50;
% ue.DuplexMode = 'FDD';
% ue.CyclicPrefixUL = 'Normal';
% ue.NFrame     = 0;
% ue.NSubframe  = 0;
% 
% chs = struct();
% chs.Format         = 0;
% chs.SeqIdx         = 0;
% chs.CyclicShiftIdx = 1;
% chs.HighSpeed      = 0;
% chs.FreqOffset     = 2;

%% ======电信数据========
ue = struct();
detFs = 15.36e6;
ue.NULRB      = 50;
ue.DuplexMode = 'FDD';
ue.CyclicPrefixUL = 'Normal';
ue.NFrame     = 0;
ue.NSubframe  = 0;

chs = struct();
chs.Format         = 0;
chs.SeqIdx         = 96;
chs.CyclicShiftIdx = 5;
chs.HighSpeed      = 1;
chs.FreqOffset     = 6;

%% =========================
% 注入覆盖（流水线模式，勿手动编辑）
% =========================
if ~isempty(fieldnames(MSG1_AUTO_CFG))
    if isfield(MSG1_AUTO_CFG,'binFile'),         binFile             = MSG1_AUTO_CFG.binFile;         end
    if isfield(MSG1_AUTO_CFG,'outputCsv'),       outputCsv           = MSG1_AUTO_CFG.outputCsv;       end
    if isfield(MSG1_AUTO_CFG,'rawFs'),           rawFs               = MSG1_AUTO_CFG.rawFs;           end
    if isfield(MSG1_AUTO_CFG,'detFs'),           detFs               = MSG1_AUTO_CFG.detFs;           end
    if isfield(MSG1_AUTO_CFG,'ue'),              ue                  = MSG1_AUTO_CFG.ue;              end
    if isfield(MSG1_AUTO_CFG,'chs'),             chs                 = MSG1_AUTO_CFG.chs;             end
    if isfield(MSG1_AUTO_CFG,'peakThresh'),      peakThresh          = MSG1_AUTO_CFG.peakThresh;      end
    if isfield(MSG1_AUTO_CFG,'peakThreshMode'),  peakThreshMode      = MSG1_AUTO_CFG.peakThreshMode;  end
    if isfield(MSG1_AUTO_CFG,'peakThreshSigma'), peakThreshSigma     = MSG1_AUTO_CFG.peakThreshSigma; end
    if isfield(MSG1_AUTO_CFG,'detectStartSec'),  detectStartSec      = MSG1_AUTO_CFG.detectStartSec;  end
    if isfield(MSG1_AUTO_CFG,'detectEndSec'),    detectEndSec        = MSG1_AUTO_CFG.detectEndSec;    end
    if isfield(MSG1_AUTO_CFG,'minReliableHitScoreForMsg3'), ...
            minReliableHitScoreForMsg3 = MSG1_AUTO_CFG.minReliableHitScoreForMsg3; end
end

decim = rawFs / detFs;

switch chs.Format
    case 0
        detectWinMs = 1.2;
        peakMinGapMs = 1.0;
        dupThreshMs  = 2.0;
    case 2
        detectWinMs = 2.2;
        peakMinGapMs = 2.0;
        dupThreshMs  = 2.0;
    case 3
        detectWinMs = 3.2;
        peakMinGapMs = 3.0;
        dupThreshMs  = 2.0;
    otherwise
        error('不支持的 PRACH format');
end

detectWinSamplesDet = round(detFs * detectWinMs * 1e-3);
peakMinGapDet       = round(detFs * peakMinGapMs * 1e-3);
dupThreshSamplesRaw = round(rawFs * dupThreshMs * 1e-3);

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


%% =========================
% 2.5) CFO + timing 联合精修配置
% =========================
% 说明：
%   前级 findTriggeredPrachWindowsFFT 只负责高召回地给出候选起点；
%   后级在候选起点附近联合搜索 timing offset 和 CFO，
%   得到 refined 起点后重新截窗，再做 CFO 补偿并调用 ltePRACHDetect。
refineCfg = struct();
refineCfg.enable = true;

% timing 搜索：围绕粗检起点 start_det_local0 左右搜索。
% 如果 timing_delta_det 经常顶到边界，可将 0.30 调到 0.50。
refineCfg.timingSearchRadiusMs = 0.30;
refineCfg.timingStepCoarse = 16;           % 粗 timing 搜索步进，单位 detFs 样点
refineCfg.timingFineRadiusSamples = 64;    % 细 timing 搜索半径，单位 detFs 样点
refineCfg.timingStepFine = 2;              % 细 timing 搜索步进，单位 detFs 样点

% CFO 搜索：地面 LTE 可先用 ±5 kHz；若存在卫星/大多普勒可扩大搜索范围。
refineCfg.cfoGridCoarseHz = -5000:500:5000;
refineCfg.cfoFineRadiusHz = 500;
refineCfg.cfoStepFineHz = 100;

% refine 阶段使用哪些 preamble 模板：
%   'trigger_only'：只用前级触发的 preamble，速度快；
%   'all'         ：对0:63全部搜索，更稳但更慢。
refineCfg.preambleMode = 'trigger_only';

% refineCfg 注入（在 2.5 节默认值之后覆盖，确保流水线覆盖生效）
if isfield(MSG1_AUTO_CFG,'refineCfg')
    refineCfg = MSG1_AUTO_CFG.refineCfg;
end

%% =========================
% 3) 文件信息与分段计划
% =========================
fileInfo = dir(binFile);
if isempty(fileInfo)
    error('找不到文件: %s', binFile);
end

bytesPerComplex = 8;
numRawSamples = floor(fileInfo.bytes / bytesPerComplex);
totalSeconds = numRawSamples / rawFs;

if detectStartSec < 0
    error('detectStartSec 不能为负值');
end
if detectEndSec <= detectStartSec
    error('detectEndSec 必须大于 detectStartSec');
end

detectStartRaw = max(0, floor(detectStartSec * rawFs));
if isfinite(detectEndSec)
    detectEndRaw = min(numRawSamples, ceil(detectEndSec * rawFs));
else
    detectEndRaw = numRawSamples;
end

if detectStartRaw >= numRawSamples
    error('detectStartSec 超出文件时长(%.3f s)', totalSeconds);
end
if detectEndRaw <= detectStartRaw
    error('指定检测区间无有效样点，请检查 detectStartSec/detectEndSec');
end

detectDurationSec = (detectEndRaw - detectStartRaw) / rawFs;

chunkRawSamples = max(1, round(chunkSec * rawFs));
numChunks = ceil((detectEndRaw - detectStartRaw) / chunkRawSamples);
if isfinite(maxChunksToProcess)
    numChunks = min(numChunks, maxChunksToProcess);
end

fprintf('文件: %s\n', binFile);
fprintf('总时长: %.3f s，检测区间: [%.3f, %.3f) s（%.3f s）\n', ...
    totalSeconds, detectStartRaw/rawFs, detectEndRaw/rawFs, detectDurationSec);
fprintf('分段时长: %.3f ms，分段数: %d\n', chunkRawSamples/rawFs*1e3, numChunks);

%% =========================
% 4) 结果表与计时
% =========================
results = table([], [], [], [], [], [], [], [], [], [], [], [], [], ...
    'VariableNames', {'chunk_idx','abs_sample_raw','time_sec','preamble_idx', ...
    'offset_in_window_det','trigger_score','trigger_preamble','trigger_start_raw', ...
    'refined_score','refined_preamble','refined_start_raw','timing_delta_det','cfo_hz'});

timeMatch = 0;
timeDetect = 0;

%% =========================
% 5) 主循环：每个chunk独立模板匹配，超阈值即触发检测
% =========================
for c = 1:numChunks
    chunkRawStart = detectStartRaw + (c-1) * chunkRawSamples;
    chunkRawEnd = min(detectEndRaw, chunkRawStart + chunkRawSamples);
    chunkRawLen = chunkRawEnd - chunkRawStart;
    if chunkRawLen <= 0
        break;
    end

    xRaw = readIQBlock(binFile, chunkRawStart, chunkRawLen);
    xDet = resample(xRaw, 1, decim);
    % xDet_before_freq_correct = resample(xRaw, 1, decim);
    %
    % % 频偏估计
    % cfgul.NULRB = ue.NULRB;
    % cfgul.CyclicPrefixUL = ue.CyclicPrefixUL;
    % cfgul.DuplexMode = ue.DuplexMode;
    % foffset = lteFrequencyOffset(cfgul, xDet_before_freq_correct);
    % % 频偏补偿
    % xDet = lteFrequencyCorrect(cfgul, xDet_before_freq_correct, foffset);

    t0 = tic;
    triggerTable = findTriggeredPrachWindowsFFT( ...
        xDet, ue, chs, timingPreambleSet, peakThresh, peakThreshMode, peakThreshSigma, peakMinGapDet, fftMaxBatchMB);
    timeMatch = timeMatch + toc(t0);

    if isempty(triggerTable)
        fprintf('\n[Chunk %d] 秒级结果数量: 0\n', c);
        continue;
    end

    tD = tic;
    currRes = detectTriggeredWindows_CFOJointRefine( ...
        xDet, c, chunkRawStart, rawFs, decim, detectWinSamplesDet, ...
        triggerTable, ue, chs, searchPreambles, refineCfg);
    timeDetect = timeDetect + toc(tD);

    if isempty(currRes)
        fprintf('\n[Chunk %d] 秒级结果数量: 0\n', c);
    else
        secRes = table(currRes.preamble_idx, currRes.trigger_score, currRes.refined_score, ...
            currRes.timing_delta_det, currRes.cfo_hz, currRes.time_sec, currRes.abs_sample_raw, ...
            'VariableNames', {'preamble_idx','trigger_score','refined_score', ...
            'timing_delta_det','cfo_hz','time_sec','abs_sample_raw'});
        secRes = sortrows(secRes, 'time_sec');

        fprintf('\n[Chunk %d] 秒级结果数量: %d\n', c, height(secRes));
        disp(secRes);

        results = [results; currRes]; %#ok<AGROW>
    end
end

%% =========================
% 6) 全局去重与输出
% =========================
tPost = tic;
if ~isempty(results)
    results = sortrows(results, 'abs_sample_raw');
    keep = true(height(results), 1);
    for i = 2:height(results)
        sameHit = abs(results.abs_sample_raw(i) - results.abs_sample_raw(i-1)) < dupThreshSamplesRaw;
        samePreamble = results.preamble_idx(i) == results.preamble_idx(i-1);
        if sameHit && samePreamble
            keep(i) = false;
        end
    end
    results = results(keep,:);
end
timePost = toc(tPost);

fprintf('\n================ MSG1结果 ================\n');
fprintf('总检出: %d\n', height(results));
disp(results);

%% =========================
% 7) 保存供Msg3译码使用的Msg1锚点与CFO
% =========================
% 不改变results，也不改变检测流程，只从最终去重后的results中提取一个候选。
%
% 换算公式：
%   msg1.startDet0 = round(abs_sample_raw / decim)
%                  = round(time_sec * detFs)
%   msg1.timeSec   = time_sec
%   msg1.cfoHz     = cfo_hz
[msg1, msg1Candidates] = buildMsg1ForMsg3WithCFO( ...
    results, rawFs, detFs, decim, targetMsg1PreambleIdx, ...
    targetMsg1TimeSec, targetMsg1TimeTolSec, selectMsg1Mode);

fprintf('\n================ Msg3衔接参数 msg1 ================\n');
if isfinite(msg1.startDet0)
    fprintf('msg1.preambleIdx     = %d\n', msg1.preambleIdx);
    fprintf('msg1.startDet0       = %d samples @ detFs\n', msg1.startDet0);
    fprintf('msg1.timeSec         = %.9f s\n', msg1.timeSec);
    fprintf('msg1.cfoHz           = %.3f Hz\n', msg1.cfoHz);
    fprintf('msg1.absSampleRaw    = %.0f samples @ rawFs\n', msg1.absSampleRaw);
    fprintf('msg1.refinedScore    = %.6f\n', msg1.refinedScore);
    fprintf('msg1.timingDeltaDet  = %+d samples @ detFs\n', msg1.timingDeltaDet);
else
    fprintf('未找到可用于Msg3的Msg1候选，msg1.startDet0/timeSec/cfoHz保持NaN。\n');
end

save(msg1ForMsg3Mat, 'msg1', 'msg1Candidates', 'results', ...
    'rawFs', 'detFs', 'decim', 'ue', 'chs', 'refineCfg', ...
    'targetMsg1PreambleIdx', 'targetMsg1TimeSec', 'targetMsg1TimeTolSec', 'selectMsg1Mode');

if ~isempty(msg1Candidates)
    writetable(msg1Candidates, msg1ForMsg3Csv);
end

fprintf('已保存: %s\n', msg1ForMsg3Mat);
if ~isempty(msg1Candidates)
    fprintf('已保存: %s\n', msg1ForMsg3Csv);
end

% save('msg1_results_triggered_detect.mat', 'results');
% writetable(results, 'msg1_results_triggered_detect.csv');

fprintf('\n================ 计时统计 ================\n');
fprintf('模板匹配阶段耗时:      %.3f s\n', timeMatch);
fprintf('触发检测阶段耗时:      %.3f s\n', timeDetect);
fprintf('结果汇总/去重耗时:      %.3f s\n', timePost);
fprintf('脚本总耗时:            %.3f s\n', toc(tAll));

%% =========================
% 8) 流水线 CSV 输出
% =========================
if strlength(string(outputCsv)) > 0
    if ~isempty(results) && height(results) > 0
        hitScore    = results.refined_score;
        timingScore = results.trigger_score;
        isReliable  = logical(hitScore >= minReliableHitScoreForMsg3);
        pipeOut = table( ...
            results.time_sec, results.preamble_idx, hitScore, timingScore, isReliable, ...
            results.cfo_hz, results.timing_delta_det, ...
            'VariableNames', {'time_sec','preamble_idx','hit_score','timing_score', ...
            'is_reliable_for_msg3','cfo_hz','timing_delta_det'});
    else
        pipeOut = table( ...
            zeros(0,1), zeros(0,1), zeros(0,1), zeros(0,1), false(0,1), zeros(0,1), zeros(0,1), ...
            'VariableNames', {'time_sec','preamble_idx','hit_score','timing_score', ...
            'is_reliable_for_msg3','cfo_hz','timing_delta_det'});
    end
    writetable(pipeOut, outputCsv);
    fprintf('已写出流水线 Msg1 CSV: %s (%d 条)\n', outputCsv, height(pipeOut));
end

%% =========================
% 局部函数
% =========================
function out = detectTriggeredWindows_CFOJointRefine(xDet, chunkIdx, chunkRawStart, rawFs, decim, ...
    detectWinSamplesDet, triggerTable, ue, chs, searchPreambles, refineCfg)
% detectTriggeredWindows_CFOJointRefine
%
% 功能：
%   对前级粗检得到的 PRACH 候选进行 timing + CFO 联合精修。
%   具体流程为：
%       coarseStartLocal0
%           ↓
%       在其附近搜索 timing offset 和 CFO
%           ↓
%       得到 refinedStartLocal0 / bestCfoHz
%           ↓
%       重新截窗并做 CFO 补偿
%           ↓
%       调用 ltePRACHDetect 做最终确认。
%
% 注意：
%   refine 阶段只在 detFs 采样率下工作；最终 abs_sample_raw 再换算回 rawFs。

    xDet = xDet(:);
    chunkDetLen = length(xDet);
    detFs = rawFs / decim;

    if nargin < 11 || isempty(refineCfg)
        refineCfg = struct();
    end
    refineCfg = fillDefaultRefineCfg(refineCfg, detFs);

    % 预先生成 useful PRACH 模板库，避免每个候选重复调用 ltePRACH。
    tplBank = buildPrachRefineTemplateBank(ue, chs, searchPreambles);

    recChunk = [];
    recAbsRaw = [];
    recTime = [];
    recPreamble = [];
    recOffset = [];

    recTrigScore = [];
    recTrigPreamble = [];
    recTrigStartRaw = [];

    recRefinedScore = [];
    recRefinedPreamble = [];
    recRefinedStartRaw = [];
    recTimingDeltaDet = [];
    recCfoHz = [];

    for k = 1:height(triggerTable)
        coarseStartLocal0 = double(triggerTable.start_det_local0(k));
        triggerPreamble   = double(triggerTable.preamble_idx(k));
        triggerScore      = double(triggerTable.peak_score(k));

        %% =========================================================
        % 1) timing + CFO 联合精修
        %% =========================================================
        if refineCfg.enable
            refineInfo = refinePrachCandidateTimingCFO( ...
                xDet, coarseStartLocal0, triggerPreamble, detFs, tplBank, refineCfg);
        else
            refineInfo = struct();
            refineInfo.success = true;
            refineInfo.refinedStartLocal0 = coarseStartLocal0;
            refineInfo.bestCfoHz = 0;
            refineInfo.bestScore = triggerScore;
            refineInfo.bestPreamble = triggerPreamble;
            refineInfo.timingDeltaDet = 0;
        end

        if ~refineInfo.success
            continue;
        end

        %% =========================================================
        % 2) 用 refinedStartLocal0 重新截取窗口
        %% =========================================================
        refinedStartLocal0 = double(refineInfo.refinedStartLocal0);
        stopLocal0 = refinedStartLocal0 + detectWinSamplesDet - 1;

        if refinedStartLocal0 < 0 || stopLocal0 >= chunkDetLen
            continue;
        end

        idx = (refinedStartLocal0 + 1):(stopLocal0 + 1);
        rxDet = xDet(idx);

        %% =========================================================
        % 3) 对重新截取的窗口做 CFO 补偿
        %% =========================================================
        rxDetCfo = applyCfoCorrectionLocal(rxDet, refineInfo.bestCfoHz, detFs);

        %% =========================================================
        % 4) 调用 ltePRACHDetect 做最终确认
        %% =========================================================
        try
            [indout, offset] = ltePRACHDetect(ue, chs, rxDetCfo, searchPreambles);
        catch
            continue;
        end

        if isempty(indout)
            continue;
        end

        %% =========================================================
        % 5) 结果坐标换算
        %% =========================================================
        offDet = double(offset(:));

        % refinedStartLocal0 是当前 chunk 内 detFs 采样点；
        % offset 是 ltePRACHDetect 在 rxDetCfo 窗口内估计的 detFs 偏移。
        absPosDet = floor(chunkRawStart / decim) + refinedStartLocal0 + offDet;
        absPosRaw = absPosDet * decim;

        refinedStartAbsRaw = (floor(chunkRawStart / decim) + refinedStartLocal0) * decim;
        triggerStartAbsRaw = (floor(chunkRawStart / decim) + coarseStartLocal0) * decim;

        nHit = numel(indout);

        recChunk = [recChunk; repmat(chunkIdx, nHit, 1)]; %#ok<AGROW>
        recAbsRaw = [recAbsRaw; absPosRaw]; %#ok<AGROW>
        recTime = [recTime; absPosRaw / rawFs]; %#ok<AGROW>
        recPreamble = [recPreamble; double(indout(:))]; %#ok<AGROW>
        recOffset = [recOffset; offDet]; %#ok<AGROW>

        recTrigScore = [recTrigScore; repmat(triggerScore, nHit, 1)]; %#ok<AGROW>
        recTrigPreamble = [recTrigPreamble; repmat(triggerPreamble, nHit, 1)]; %#ok<AGROW>
        recTrigStartRaw = [recTrigStartRaw; repmat(triggerStartAbsRaw, nHit, 1)]; %#ok<AGROW>

        recRefinedScore = [recRefinedScore; repmat(double(refineInfo.bestScore), nHit, 1)]; %#ok<AGROW>
        recRefinedPreamble = [recRefinedPreamble; repmat(double(refineInfo.bestPreamble), nHit, 1)]; %#ok<AGROW>
        recRefinedStartRaw = [recRefinedStartRaw; repmat(refinedStartAbsRaw, nHit, 1)]; %#ok<AGROW>
        recTimingDeltaDet = [recTimingDeltaDet; repmat(double(refineInfo.timingDeltaDet), nHit, 1)]; %#ok<AGROW>
        recCfoHz = [recCfoHz; repmat(double(refineInfo.bestCfoHz), nHit, 1)]; %#ok<AGROW>
    end

    out = table( ...
        recChunk, recAbsRaw, recTime, recPreamble, recOffset, ...
        recTrigScore, recTrigPreamble, recTrigStartRaw, ...
        recRefinedScore, recRefinedPreamble, recRefinedStartRaw, recTimingDeltaDet, recCfoHz, ...
        'VariableNames', { ...
        'chunk_idx','abs_sample_raw','time_sec','preamble_idx','offset_in_window_det', ...
        'trigger_score','trigger_preamble','trigger_start_raw', ...
        'refined_score','refined_preamble','refined_start_raw','timing_delta_det','cfo_hz'});
end

function refineCfg = fillDefaultRefineCfg(refineCfg, detFs)

    if ~isfield(refineCfg, 'enable')
        refineCfg.enable = true;
    end

    if ~isfield(refineCfg, 'timingSearchRadiusMs')
        refineCfg.timingSearchRadiusMs = 0.30;
    end

    if ~isfield(refineCfg, 'timingStepCoarse')
        refineCfg.timingStepCoarse = 16;
    end

    if ~isfield(refineCfg, 'timingFineRadiusSamples')
        refineCfg.timingFineRadiusSamples = 64;
    end

    if ~isfield(refineCfg, 'timingStepFine')
        refineCfg.timingStepFine = 2;
    end

    if ~isfield(refineCfg, 'cfoGridCoarseHz')
        refineCfg.cfoGridCoarseHz = -5000:500:5000;
    end

    if ~isfield(refineCfg, 'cfoFineRadiusHz')
        refineCfg.cfoFineRadiusHz = 500;
    end

    if ~isfield(refineCfg, 'cfoStepFineHz')
        refineCfg.cfoStepFineHz = 100;
    end

    if ~isfield(refineCfg, 'preambleMode')
        refineCfg.preambleMode = 'trigger_only';
    end

    refineCfg.timingSearchRadiusSamples = round(detFs * refineCfg.timingSearchRadiusMs * 1e-3);
end

function tplBank = buildPrachRefineTemplateBank(ue, chsBase, preambleSet)
% buildPrachRefineTemplateBank
%
% 为 CFO/timing refine 生成 useful PRACH 模板库。
%   Format 0/1：使用单段 useful PRACH；
%   Format 2/3：使用单个 useful repetition，打分时两段 repetition 能量合并。

    Fs0 = 30.72e6;
    nP = numel(preambleSet);
    useHighSpeed = isfield(chsBase, 'HighSpeed') && chsBase.HighSpeed;

    cyclicOffsetAll = zeros(64, 1);
    if useHighSpeed
        try
            chsInfo = chsBase;
            chsInfo.PreambleIdx = 0:63;
            infoAll = ltePRACHInfo(ue, chsInfo);
            if isfield(infoAll, 'CyclicOffset') && isfield(infoAll, 'NZC') && ...
                    isfield(infoAll, 'SamplingRate') && isfield(infoAll, 'SubcarrierSpacing')
                for pp = 0:63
                    if numel(infoAll.CyclicOffset) >= pp + 1
                        co = fix((infoAll.CyclicOffset(pp+1) / infoAll.NZC) * ...
                            infoAll.SamplingRate / infoAll.SubcarrierSpacing);
                        if isfinite(co) && co > 0
                            cyclicOffsetAll(pp+1) = co;
                        end
                    end
                end
            end
        catch
            cyclicOffsetAll(:) = 0;
        end
    end

    tplBank = struct( ...
        'preamble', {}, ...
        'refUse', {}, ...
        'L', {}, ...
        'preLen', {}, ...
        'activeLen', {}, ...
        'Eref', {}, ...
        'isTwoRep', {}, ...
        'cyclicOffset', {});

    for ii = 1:nP
        pIdx = double(preambleSet(ii));

        chs = chsBase;
        chs.PreambleIdx = pIdx;

        try
            [refFull, info] = ltePRACH(ue, chs);
        catch
            continue;
        end

        refFull = refFull(:);
        fields = double(info.Fields(:)).';

        if numel(fields) < 4
            continue;
        end

        % info.Fields 是 30.72 MHz 基准量纲，需要换算到 info.SamplingRate。
        preLen = round((fields(1) + fields(2)) / Fs0 * info.SamplingRate);
        usefulLen = round(fields(3) / Fs0 * info.SamplingRate);

        if usefulLen <= 0
            continue;
        end

        isTwoRep = any(chsBase.Format == [2, 3]);

        if isTwoRep
            if mod(usefulLen, 2) ~= 0
                continue;
            end
            L = usefulLen / 2;
            activeLen = preLen + 2 * L;
        else
            L = usefulLen;
            activeLen = preLen + L;
        end

        useStart = preLen + 1;
        useStop  = preLen + L;

        if useStart < 1 || useStop > length(refFull)
            continue;
        end

        refUse = refFull(useStart:useStop);
        Eref = sum(abs(refUse).^2);

        if Eref <= 0
            continue;
        end

        item.preamble = pIdx;
        item.refUse = refUse(:);
        item.L = L;
        item.preLen = preLen;
        item.activeLen = activeLen;
        item.Eref = Eref;
        item.isTwoRep = isTwoRep;
        if pIdx >= 0 && pIdx <= 63
            item.cyclicOffset = cyclicOffsetAll(pIdx + 1);
        else
            item.cyclicOffset = 0;
        end

        tplBank(end+1) = item; %#ok<AGROW>
    end
end

function refineInfo = refinePrachCandidateTimingCFO( ...
    xDet, coarseStartLocal0, triggerPreamble, detFs, tplBank, refineCfg)
% refinePrachCandidateTimingCFO
%
% 两级搜索：
%   1) 粗 timing + 粗 CFO；
%   2) 围绕粗搜索最优点做细 timing + 细 CFO。

    xDet = xDet(:);
    Nx = length(xDet);

    refineInfo = struct();
    refineInfo.success = false;
    refineInfo.refinedStartLocal0 = coarseStartLocal0;
    refineInfo.bestCfoHz = 0;
    refineInfo.bestScore = -inf;
    refineInfo.bestPreamble = triggerPreamble;
    refineInfo.timingDeltaDet = 0;

    if isempty(tplBank)
        return;
    end

    %% ============================================================
    % 1) 选择 refine 使用的 preamble 模板
    %% ============================================================
    switch lower(string(refineCfg.preambleMode))
        case "trigger_only"
            useMask = [tplBank.preamble].' == triggerPreamble;
            tplUse = tplBank(useMask);
            if isempty(tplUse)
                tplUse = tplBank;
            end

        case "all"
            tplUse = tplBank;

        otherwise
            error('refineCfg.preambleMode 仅支持 trigger_only 或 all');
    end

    if isempty(tplUse)
        return;
    end

    %% ============================================================
    % 2) 第一级：粗 timing + 粗 CFO 搜索
    %% ============================================================
    R = refineCfg.timingSearchRadiusSamples;
    stepCoarse = refineCfg.timingStepCoarse;

    timingDeltaCoarse = (-R:stepCoarse:R).';
    startCandCoarse = coarseStartLocal0 + timingDeltaCoarse;
    startCandCoarse = startCandCoarse(startCandCoarse >= 0 & startCandCoarse < Nx);

    if isempty(startCandCoarse)
        return;
    end

    coarseBest = evalTimingCfoGridLocal( ...
        xDet, startCandCoarse, refineCfg.cfoGridCoarseHz(:), tplUse, detFs);

    if ~coarseBest.success
        return;
    end

    %% ============================================================
    % 3) 第二级：围绕粗搜索最优点做细搜索
    %% ============================================================
    fineR = refineCfg.timingFineRadiusSamples;
    stepFine = refineCfg.timingStepFine;

    fineCenterStart = coarseBest.bestStartLocal0;
    timingDeltaFine = (-fineR:stepFine:fineR).';
    startCandFine = fineCenterStart + timingDeltaFine;
    startCandFine = startCandFine(startCandFine >= 0 & startCandFine < Nx);

    cfoFine = (coarseBest.bestCfoHz - refineCfg.cfoFineRadiusHz) : ...
               refineCfg.cfoStepFineHz : ...
              (coarseBest.bestCfoHz + refineCfg.cfoFineRadiusHz);
    cfoFine = cfoFine(:);

    if isempty(startCandFine) || isempty(cfoFine)
        return;
    end

    fineBest = evalTimingCfoGridLocal( ...
        xDet, startCandFine, cfoFine, tplUse, detFs);

    if ~fineBest.success
        return;
    end

    %% ============================================================
    % 4) 输出最终 refine 结果
    %% ============================================================
    refineInfo.success = true;
    refineInfo.refinedStartLocal0 = fineBest.bestStartLocal0;
    refineInfo.bestCfoHz = fineBest.bestCfoHz;
    refineInfo.bestScore = fineBest.bestScore;
    refineInfo.bestPreamble = fineBest.bestPreamble;
    refineInfo.timingDeltaDet = fineBest.bestStartLocal0 - coarseStartLocal0;
end

function best = evalTimingCfoGridLocal(xDet, startCandLocal0Vec, cfoGridHz, tplUse, detFs)
% evalTimingCfoGridLocal
%
% 对给定 timing 候选和 CFO 网格计算 PRACH useful 模板归一化相关分数。
% 这里使用局部 filter 匹配而不是全 chunk FFT，以降低候选级 refine 的实现复杂度。

    xDet = xDet(:);
    Nx = length(xDet);

    startCandLocal0Vec = double(startCandLocal0Vec(:));
    cfoGridHz = double(cfoGridHz(:));

    best = struct();
    best.success = false;
    best.bestStartLocal0 = NaN;
    best.bestCfoHz = NaN;
    best.bestScore = -inf;
    best.bestPreamble = NaN;

    if isempty(startCandLocal0Vec) || isempty(cfoGridHz) || isempty(tplUse)
        return;
    end

    maxActiveLen = max([tplUse.activeLen]);
    localStart0 = max(0, floor(min(startCandLocal0Vec)));
    localStop0  = min(Nx - 1, ceil(max(startCandLocal0Vec)) + maxActiveLen - 1);

    if localStop0 <= localStart0
        return;
    end

    xLocal = xDet((localStart0 + 1):(localStop0 + 1));
    xLocal = xLocal(:);
    Nloc = length(xLocal);

    startRel0Vec = startCandLocal0Vec - localStart0;
    absx2Local = abs(xLocal).^2;
    nLocal = (0:Nloc-1).';

    %% ============================================================
    % 对每个 CFO 假设，补偿局部数据后做匹配打分
    %% ============================================================
    for icfo = 1:numel(cfoGridHz)
        cfoHz = cfoGridHz(icfo);

        % 使用局部相位即可。常数相位不影响相关幅度；两段 repetition 的相对相位由 nLocal 连续保证。
        phase = exp(-1j * 2*pi * cfoHz * nLocal / detFs);
        xCfo = xLocal .* phase;

        for it = 1:numel(tplUse)
            tpl = tplUse(it);
            L = tpl.L;
            co = tpl.cyclicOffset;

            if L <= 0 || Nloc < L
                continue;
            end

            refUse = tpl.refUse(:);
            mf = conj(flipud(refUse));

            % 匹配滤波输出。yValid(row) 对应 useful segment 起点 start0 = row - 1。
            y = filter(mf, 1, xCfo);
            yValid = y(L:end);

            Ex = filter(ones(L,1), 1, absx2Local);
            ExValid = Ex(L:end);
            Ny = length(yValid);

            if tpl.isTwoRep
                %% Format 2/3：两段 useful repetition 能量合并
                [scoreVec, candStarts] = scoreTwoRepCandidates( ...
                    yValid, ExValid, startRel0Vec, startCandLocal0Vec, tpl, Nloc, Ny);

                % HighSpeed 侧峰合并：将当前 full start 与相隔 cyclicOffset 的 full start 进行能量合并。
                if co > 0 && ~isempty(scoreVec)
                    scoreVec = applyHighSpeedCombineTwoRep( ...
                        scoreVec, yValid, ExValid, startRel0Vec, candStarts, localStart0, tpl, Nloc, Ny, co);
                end

            else
                %% Format 0/1：单段 useful PRACH 相关
                [scoreVec, candStarts, row] = scoreSingleRepCandidates( ...
                    yValid, ExValid, startRel0Vec, startCandLocal0Vec, tpl, Nloc, Ny);

                % HighSpeed 侧峰合并：对相隔 cyclicOffset 的相关输出做能量合并。
                if co > 0 && ~isempty(scoreVec)
                    scoreVec = applyHighSpeedCombineSingleRep( ...
                        scoreVec, yValid, ExValid, row, tpl, Ny, co);
                end
            end

            if isempty(scoreVec)
                continue;
            end

            [scoreMax, idxMax] = max(scoreVec);

            if scoreMax > best.bestScore
                best.success = true;
                best.bestScore = double(scoreMax);
                best.bestStartLocal0 = double(candStarts(idxMax));
                best.bestCfoHz = double(cfoHz);
                best.bestPreamble = double(tpl.preamble);
            end
        end
    end
end

function [scoreVec, candStarts, row] = scoreSingleRepCandidates( ...
    yValid, ExValid, startRel0Vec, startCandLocal0Vec, tpl, Nloc, Ny)

    L = tpl.L;
    segStart0 = startRel0Vec + tpl.preLen;

    valid = segStart0 >= 0 & ...
            (segStart0 + L) <= Nloc;

    if ~any(valid)
        scoreVec = [];
        candStarts = [];
        row = [];
        return;
    end

    row = segStart0(valid) + 1;
    rowValid = row >= 1 & row <= Ny;
    row = row(rowValid);

    candStarts = startCandLocal0Vec(valid);
    candStarts = candStarts(rowValid);

    if isempty(row)
        scoreVec = [];
        candStarts = [];
        return;
    end

    Y = yValid(row);
    ExSeg = ExValid(row);

    numScore = abs(Y).^2;
    denScore = max(ExSeg * tpl.Eref, eps);
    scoreVec = numScore ./ denScore;
end

function scoreVec = applyHighSpeedCombineSingleRep(scoreVec, yValid, ExValid, row, tpl, Ny, co)

    row = row(:);

    % forward pair: row 与 row + co
    validF = (row + co) <= Ny;
    if any(validF)
        Y0 = yValid(row(validF));
        Y1 = yValid(row(validF) + co);
        E0 = ExValid(row(validF));
        E1 = ExValid(row(validF) + co);

        pairNum = abs(Y0).^2 + abs(Y1).^2;
        pairDen = max((E0 + E1) * tpl.Eref, eps);
        pairScore = pairNum ./ pairDen;
        scoreVec(validF) = max(scoreVec(validF), pairScore);
    end

    % backward pair: row - co 与 row
    validB = (row - co) >= 1;
    if any(validB)
        Y0 = yValid(row(validB) - co);
        Y1 = yValid(row(validB));
        E0 = ExValid(row(validB) - co);
        E1 = ExValid(row(validB));

        pairNum = abs(Y0).^2 + abs(Y1).^2;
        pairDen = max((E0 + E1) * tpl.Eref, eps);
        pairScore = pairNum ./ pairDen;
        scoreVec(validB) = max(scoreVec(validB), pairScore);
    end
end

function [scoreVec, candStarts] = scoreTwoRepCandidates( ...
    yValid, ExValid, startRel0Vec, startCandLocal0Vec, tpl, Nloc, Ny)

    L = tpl.L;
    seg1Start0 = startRel0Vec + tpl.preLen;
    seg2Start0 = startRel0Vec + tpl.preLen + L;

    valid = seg1Start0 >= 0 & ...
            seg2Start0 >= 0 & ...
            (seg2Start0 + L) <= Nloc;

    if ~any(valid)
        scoreVec = [];
        candStarts = [];
        return;
    end

    row1 = seg1Start0(valid) + 1;
    row2 = seg2Start0(valid) + 1;
    rowValid = row1 >= 1 & row1 <= Ny & row2 >= 1 & row2 <= Ny;

    row1 = row1(rowValid);
    row2 = row2(rowValid);

    candStarts = startCandLocal0Vec(valid);
    candStarts = candStarts(rowValid);

    if isempty(row1)
        scoreVec = [];
        candStarts = [];
        return;
    end

    Y1 = yValid(row1);
    Y2 = yValid(row2);
    Ex1 = ExValid(row1);
    Ex2 = ExValid(row2);

    numScore = abs(Y1).^2 + abs(Y2).^2;
    denScore = max((Ex1 + Ex2) * tpl.Eref, eps);
    scoreVec = numScore ./ denScore;
end

function scoreVec = applyHighSpeedCombineTwoRep( ...
    scoreVec, yValid, ExValid, startRel0VecAll, candStarts, localStart0, tpl, Nloc, Ny, co)
% 对 Format 2/3 的 full start 做 HighSpeed 侧峰能量合并。
% candStarts 是全 chunk 坐标；先转成 local full start，再构造 ±co 的 shifted full start。

    L = tpl.L;
    fullStartRel0 = candStarts(:) - localStart0;

    % forward shifted full start
    shiftedF = fullStartRel0 + co;
    validF = shiftedF >= 0 & (shiftedF + tpl.activeLen) <= Nloc;
    if any(validF)
        [numF, denF] = getTwoRepNumDenAtStarts(yValid, ExValid, shiftedF(validF), tpl, Ny);
        [num0, den0] = getTwoRepNumDenAtStarts(yValid, ExValid, fullStartRel0(validF), tpl, Ny);
        pairScore = (num0 + numF) ./ max(den0 + denF, eps);
        scoreVec(validF) = max(scoreVec(validF), pairScore);
    end

    % backward shifted full start
    shiftedB = fullStartRel0 - co;
    validB = shiftedB >= 0 & (shiftedB + tpl.activeLen) <= Nloc;
    if any(validB)
        [numB, denB] = getTwoRepNumDenAtStarts(yValid, ExValid, shiftedB(validB), tpl, Ny);
        [num0, den0] = getTwoRepNumDenAtStarts(yValid, ExValid, fullStartRel0(validB), tpl, Ny);
        pairScore = (numB + num0) ./ max(denB + den0, eps);
        scoreVec(validB) = max(scoreVec(validB), pairScore);
    end
end

function [numScore, denScore] = getTwoRepNumDenAtStarts(yValid, ExValid, fullStartRel0, tpl, Ny)

    L = tpl.L;
    row1 = fullStartRel0(:) + tpl.preLen + 1;
    row2 = fullStartRel0(:) + tpl.preLen + L + 1;

    valid = row1 >= 1 & row1 <= Ny & row2 >= 1 & row2 <= Ny;

    numScore = zeros(size(row1));
    denScore = zeros(size(row1));

    if any(valid)
        Y1 = yValid(row1(valid));
        Y2 = yValid(row2(valid));
        Ex1 = ExValid(row1(valid));
        Ex2 = ExValid(row2(valid));

        numScore(valid) = abs(Y1).^2 + abs(Y2).^2;
        denScore(valid) = (Ex1 + Ex2) * tpl.Eref;
    end
end

function y = applyCfoCorrectionLocal(x, cfoHz, fs)
% applyCfoCorrectionLocal
%
% 接收信号若含有 exp(+j*2*pi*f*n/fs) 形式 CFO，补偿时乘 exp(-j*2*pi*f*n/fs)。
% 对候选窗口而言，局部 n=0 起算即可；常数相位不会影响 ltePRACHDetect 的相关幅度。

    x = x(:);
    n = (0:length(x)-1).';
    y = x .* exp(-1j * 2*pi * cfoHz * n / fs);
end

function triggerTable = findTriggeredPrachWindowsFFT(xDet, ue, chsBase, preambleSet, peakThresh, peakThreshMode, peakThreshSigma, peakMinGapDet, maxBatchMB)
    switch chsBase.Format
        case {2, 3}
            triggerTable = findTriggeredPrachWindowsFFT_TwoRep( ...
                xDet, ue, chsBase, preambleSet, peakThresh, peakThreshMode, peakThreshSigma, peakMinGapDet, maxBatchMB);
        otherwise
            triggerTable = findTriggeredPrachWindowsFFT_SingleRep( ...
                xDet, ue, chsBase, preambleSet, peakThresh, peakThreshMode, peakThreshSigma, peakMinGapDet, maxBatchMB);
    end
end

function triggerTable = findTriggeredPrachWindowsFFT_SingleRep(xDet, ue, chsBase, preambleSet, peakThresh, peakThreshMode, peakThreshSigma, peakMinGapDet, maxBatchMB)
    xDet = xDet(:);
    Nx = length(xDet);
    nP = numel(preambleSet);
    absx2 = abs(xDet).^2;

    % 保留 modified 版本的关键逻辑：Format 0/1 使用完整 PRACH waveform 作为模板。
    % 只在此基础上增加 HighSpeed 侧峰合并，不改变 start_det_local0 的物理含义。
    useHighSpeed = isfield(chsBase, 'HighSpeed') && chsBase.HighSpeed;

    % HighSpeed 侧峰合并需要 CyclicOffset。一次性计算 0:63 的信息，
    % 后续按 preamble index 取对应的侧峰间隔。
    chsInfo = chsBase;
    chsInfo.PreambleIdx = 0:63;
    infoAll = ltePRACHInfo(ue, chsInfo);

    tpl = cell(nP,1);
    tplLen = zeros(nP,1);
    Eref = zeros(nP,1);
    cyclicOffset = zeros(nP,1);
    preamble_idx = zeros(nP,1);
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

        refEnergy = sum(abs(ref).^2);
        if refEnergy <= 0
            continue;
        end

        tpl{ii} = ref;
        tplLen(ii) = L;
        Eref(ii) = refEnergy;
        preamble_idx(ii) = pIdx;
        validTpl(ii) = true;

        % 对齐 ltePRACHDetect 的 HighSpeed 侧峰间隔：
        % cyclicOffset = fix((info.CyclicOffset/NZC)*SamplingRate/SubcarrierSpacing)
        if useHighSpeed && isfield(infoAll, 'CyclicOffset') && numel(infoAll.CyclicOffset) >= pIdx+1 && ...
                isfield(infoAll, 'NZC') && isfield(infoAll, 'SamplingRate') && isfield(infoAll, 'SubcarrierSpacing')
            co = fix((infoAll.CyclicOffset(pIdx+1) / infoAll.NZC) * ...
                infoAll.SamplingRate / infoAll.SubcarrierSpacing);
            if isfinite(co) && co > 0
                cyclicOffset(ii) = co;
            end
        end
    end

    if ~any(validTpl)
        triggerTable = emptyTriggerTable();
        return;
    end

    maxScore = -inf(Nx, 1);
    bestPreamble = -ones(Nx, 1);
    validStart = false(Nx, 1);

    validLens = unique(tplLen(validTpl)).';
    maxWorkBytes = max(16 * 1024 * 1024, maxBatchMB * 1024 * 1024);
    bytesPerComplex = 16;
    bytesPerReal = 8;

    for L = validLens
        idxGroup = find(validTpl & tplLen == L);
        validIdx = L:Nx;
        start0 = (0:(Nx - L)).';

        Ex = filter(ones(L,1), 1, absx2);
        ExValid = Ex(validIdx);

        Nconv = Nx + L - 1;
        Nfft = 2^nextpow2(Nconv);
        X = fft(xDet, Nfft);

        validStart(start0 + 1) = true;

        G = numel(idxGroup);
        workBytesPerTpl = 2 * Nfft * bytesPerComplex + 2 * numel(validIdx) * bytesPerReal;
        batchSize = max(1, floor(maxWorkBytes / max(workBytesPerTpl, 1)));

        bestScoreL = -inf(numel(validIdx), 1);
        bestPreambleL = -ones(numel(validIdx), 1);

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
            num = abs(Yvalid).^2;
            den = max(ExValid * ErefBatch, eps);
            score = num ./ den;

            % HighSpeed side-peak combining：
            % 对相隔 cyclicOffset 的相关峰做能量合并，并将合并后的分数回填到两个位置。
            % 这样不会改变完整 waveform 起点定义，只增强 HighSpeed 限制集下的触发召回。
            if useHighSpeed
                for kk = 1:B
                    ii = idxBatch(kk);
                    co = cyclicOffset(ii);
                    if co > 0 && co < size(score,1)
                        pairNum = num(1:end-co, kk) + num(1+co:end, kk);
                        pairDen = den(1:end-co, kk) + den(1+co:end, kk);
                        pairScore = pairNum ./ max(pairDen, eps);

                        score(1:end-co, kk) = max(score(1:end-co, kk), pairScore);
                        score(1+co:end, kk) = max(score(1+co:end, kk), pairScore);
                    end
                end
            end

            [scoreBatch, idxBestBatch] = max(score, [], 2);
            replace = scoreBatch > bestScoreL;
            if any(replace)
                bestScoreL(replace) = scoreBatch(replace);
                bestPreambleL(replace) = preamble_idx(idxBatch(idxBestBatch(replace)));
            end
        end

        replaceGlobal = bestScoreL > maxScore(start0 + 1);
        if any(replaceGlobal)
            idxGlobal = start0(replaceGlobal) + 1;
            maxScore(idxGlobal) = bestScoreL(replaceGlobal);
            bestPreamble(idxGlobal) = bestPreambleL(replaceGlobal);
        end
    end

    detectThresh = resolveTriggerThreshold(maxScore, validStart, peakThresh, peakThreshMode, peakThreshSigma);
    candidateIdx = find(validStart & maxScore >= detectThresh);
    if isempty(candidateIdx)
        triggerTable = emptyTriggerTable();
        return;
    end

    peakIdx = pickLocalMaxima(maxScore, candidateIdx, peakMinGapDet);
    if isempty(peakIdx)
        triggerTable = emptyTriggerTable();
        return;
    end

    triggerTable = table( ...
        bestPreamble(peakIdx), maxScore(peakIdx), peakIdx - 1, ...
        'VariableNames', {'preamble_idx','peak_score','start_det_local0'});
    triggerTable = sortrows(triggerTable, 'peak_score', 'descend');
end

function triggerTable = findTriggeredPrachWindowsFFT_TwoRep(xDet, ue, chsBase, preambleSet, peakThresh, peakThreshMode, peakThreshSigma, peakMinGapDet, maxBatchMB)
    xDet = xDet(:);
    Nx = length(xDet);
    nP = numel(preambleSet);
    absx2 = abs(xDet).^2;

    % ltePRACHDetect 内部使用的 LTE 基准采样率。
    % info.Fields 的长度量纲按 30.72 MHz 基准表示，使用前必须换算到 info.SamplingRate。
    Fs0 = 30.72e6;
    useHighSpeed = isfield(chsBase, 'HighSpeed') && chsBase.HighSpeed;

    % HighSpeed 侧峰合并需要 CyclicOffset。这里一次性计算 0:63 的信息。
    chsInfo = chsBase;
    chsInfo.PreambleIdx = 0:63;
    infoAll = ltePRACHInfo(ue, chsInfo);

    tpl = cell(nP,1);              % 单个 useful repetition 模板
    tplLen = zeros(nP,1);          % 单个 repetition 长度，即 Format 2/3 下的 duration
    activeLen = zeros(nP,1);       % 从完整 PRACH 起点到第二段 useful 结束的长度，不含 guard
    preUsefulLen = zeros(nP,1);    % waveform 起点到第 1 段 useful 起点的长度，即 OFFSET + CP
    Eref = zeros(nP,1);            % 单段 repetition 模板能量
    cyclicOffset = zeros(nP,1);    % HighSpeed 侧峰间隔
    preamble_idx = zeros(nP,1);
    validTpl = false(nP,1);

    %% ============================================================
    % 1) 生成每个 preamble 的单段 useful repetition 模板
    %    对齐 ltePRACHDetect 中 Format 2/3 的处理方式：
    %       start    = (Fields(1)+Fields(2))/30.72e6*SamplingRate
    %       duration = Fields(3)/30.72e6*SamplingRate
    %       Format 2/3: duration = duration/2, ncorrs = 2
    %% ============================================================
    for ii = 1:nP
        pIdx = double(preambleSet(ii));
        chs = chsBase;
        chs.PreambleIdx = pIdx;

        [refFull, info] = ltePRACH(ue, chs);
        refFull = refFull(:);
        fields = double(info.Fields(:)).';

        if numel(fields) < 4
            continue;
        end

        % 将 info.Fields 从 30.72 MHz 基准单位转换到当前 waveform 采样点。
        preLenD    = (fields(1) + fields(2)) / Fs0 * info.SamplingRate;
        usefulLenD = fields(3) / Fs0 * info.SamplingRate;

        preLen    = round(preLenD);
        usefulLen = round(usefulLenD);

        if usefulLen <= 0
            continue;
        end

        % Format 2/3 的 useful PRACH symbol 拆为两段 useful repetition。
        if mod(usefulLen, 2) ~= 0
            continue;
        end

        repLen = usefulLen / 2;
        fullWaveLen = length(refFull);

        useStart = preLen + 1;
        useStop  = preLen + repLen;

        % 模板截取的必要保护。若触发，优先检查 ue.NULRB/detFs 与 info.SamplingRate 是否一致。
        if useStart < 1 || useStop > fullWaveLen
            continue;
        end

        % 本触发器只匹配两段 useful，不要求 guard 完整参与匹配。
        thisActiveLen = preLen + 2 * repLen;
        if Nx < thisActiveLen
            continue;
        end

        refUse = refFull(useStart:useStop);
        refEnergy = sum(abs(refUse).^2);
        if refEnergy <= 0
            continue;
        end

        tpl{ii} = refUse;
        tplLen(ii) = repLen;
        activeLen(ii) = thisActiveLen;
        preUsefulLen(ii) = preLen;
        Eref(ii) = refEnergy;
        preamble_idx(ii) = pIdx;
        validTpl(ii) = true;

        % 对齐 ltePRACHDetect 的 HighSpeed 侧峰间隔：
        % cyclicOffset = fix((info.CyclicOffset/NZC)*SamplingRate/SubcarrierSpacing)
        if useHighSpeed && isfield(infoAll, 'CyclicOffset') && numel(infoAll.CyclicOffset) >= pIdx+1 && ...
                isfield(infoAll, 'NZC') && isfield(infoAll, 'SamplingRate') && isfield(infoAll, 'SubcarrierSpacing')
            co = fix((infoAll.CyclicOffset(pIdx+1) / infoAll.NZC) * ...
                infoAll.SamplingRate / infoAll.SubcarrierSpacing);
            if isfinite(co) && co > 0
                cyclicOffset(ii) = co;
            end
        end
    end

    if ~any(validTpl)
        triggerTable = emptyTriggerTable();
        return;
    end

    %% ============================================================
    % 2) 初始化全局完整 PRACH 起点得分
    %% ============================================================
    maxScore = -inf(Nx, 1);
    bestPreamble = -ones(Nx, 1);
    validStart = false(Nx, 1);

    % 按单段长度、useful 前长度、active 长度分组。
    % 不再按 fullLen 分组，因为这里不使用 guard 做相关。
    groupKey = [tplLen(validTpl), preUsefulLen(validTpl), activeLen(validTpl)];
    uniqueKey = unique(groupKey, 'rows');

    maxWorkBytes = max(16 * 1024 * 1024, maxBatchMB * 1024 * 1024);
    bytesPerComplex = 16;
    bytesPerReal = 8;

    validTplIdx = find(validTpl);

    %% ============================================================
    % 3) 按长度组进行 FFT 匹配
    %% ============================================================
    for g = 1:size(uniqueKey, 1)
        Lseg    = uniqueKey(g, 1);
        preLen  = uniqueKey(g, 2);
        Lactive = uniqueKey(g, 3);

        idxGroup = validTplIdx(tplLen(validTplIdx) == Lseg & ...
                               preUsefulLen(validTplIdx) == preLen & ...
                               activeLen(validTplIdx) == Lactive);

        if isempty(idxGroup)
            continue;
        end

        % 单段 repetition 匹配滤波的有效输出行。
        % Yvalid(row,:) 对应单段起点 start0 = row - 1。
        validIdxSeg = Lseg:Nx;

        % 完整 PRACH 起点假设。由于 Lactive = preLen + 2*Lseg，
        % 这里已经保证 idx1 和 idx2 都不会越界。
        start0Full = (0:(Nx - Lactive)).';
        if isempty(start0Full)
            continue;
        end

        Ex = filter(ones(Lseg,1), 1, absx2);
        ExValid = Ex(validIdxSeg);

        Nconv = Nx + Lseg - 1;
        Nfft = 2^nextpow2(Nconv);
        X = fft(xDet, Nfft);

        % 两段 useful repetition 在 Yvalid/ExValid 中的行索引。
        idx1 = start0Full + preLen + 1;
        idx2 = start0Full + preLen + Lseg + 1;

        validStart(start0Full + 1) = true;

        G = numel(idxGroup);
        workBytesPerTpl = 2 * Nfft * bytesPerComplex + 2 * numel(validIdxSeg) * bytesPerReal;
        batchSize = max(1, floor(maxWorkBytes / max(workBytesPerTpl, 1)));

        bestScoreGroup = -inf(numel(start0Full), 1);
        bestPreambleGroup = -ones(numel(start0Full), 1);

        %% ========================================================
        % 4) 批量计算模板相关，并做双段能量合并与 HighSpeed 侧峰合并
        %% ========================================================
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
            Yvalid = Yfull(validIdxSeg, :);

            ErefBatch = Eref(idxBatch).';

            % 两段 useful repetition 的匹配滤波输出。
            Y1 = Yvalid(idx1, :);
            Y2 = Yvalid(idx2, :);

            % 两段接收窗口能量。
            Ex1 = ExValid(idx1);
            Ex2 = ExValid(idx2);

            % 双段融合：先合并两段相关能量 abs(Y1).^2 + abs(Y2).^2，
            % 再使用两段接收能量之和统一归一化。
            numFull = abs(Y1).^2 + abs(Y2).^2;
            denFull = max((Ex1 + Ex2) * ErefBatch, eps);
            scoreFull = numFull ./ denFull;

            % HighSpeed side-peak combining：
            % 在两段 useful repetition 合并后，再对相隔 cyclicOffset 的完整起点分数做合并。
            % 回填到两个位置，避免因限制集侧峰导致触发漏检。
            if useHighSpeed
                for kk = 1:B
                    ii = idxBatch(kk);
                    co = cyclicOffset(ii);
                    if co > 0 && co < size(scoreFull,1)
                        pairNum = numFull(1:end-co, kk) + numFull(1+co:end, kk);
                        pairDen = denFull(1:end-co, kk) + denFull(1+co:end, kk);
                        pairScore = pairNum ./ max(pairDen, eps);

                        scoreFull(1:end-co, kk) = max(scoreFull(1:end-co, kk), pairScore);
                        scoreFull(1+co:end, kk) = max(scoreFull(1+co:end, kk), pairScore);
                    end
                end
            end

            [scoreBatch, idxBestBatch] = max(scoreFull, [], 2);
            replace = scoreBatch > bestScoreGroup;
            if any(replace)
                bestScoreGroup(replace) = scoreBatch(replace);
                bestPreambleGroup(replace) = preamble_idx(idxBatch(idxBestBatch(replace)));
            end
        end

        %% ========================================================
        % 5) 更新全局完整 PRACH 起点得分
        %% ========================================================
        replaceGlobal = bestScoreGroup > maxScore(start0Full + 1);
        if any(replaceGlobal)
            idxGlobal = start0Full(replaceGlobal) + 1;
            maxScore(idxGlobal) = bestScoreGroup(replaceGlobal);
            bestPreamble(idxGlobal) = bestPreambleGroup(replaceGlobal);
        end
    end

    %% ============================================================
    % 6) 阈值检测与局部峰筛选
    %% ============================================================
    detectThresh = resolveTriggerThreshold(maxScore, validStart, peakThresh, peakThreshMode, peakThreshSigma);
    candidateIdx = find(validStart & maxScore >= detectThresh);
    if isempty(candidateIdx)
        triggerTable = emptyTriggerTable();
        return;
    end

    peakIdx = pickLocalMaxima(maxScore, candidateIdx, peakMinGapDet);
    if isempty(peakIdx)
        triggerTable = emptyTriggerTable();
        return;
    end

    triggerTable = table( ...
        bestPreamble(peakIdx), maxScore(peakIdx), peakIdx - 1, ...
        'VariableNames', {'preamble_idx','peak_score','start_det_local0'});
    triggerTable = sortrows(triggerTable, 'peak_score', 'descend');
end

function keepIdx = pickLocalMaxima(scoreVec, candidateIdx, minGap)
    candidateIdx = candidateIdx(:);
    [~, order] = sort(scoreVec(candidateIdx), 'descend');
    candidateIdx = candidateIdx(order);

    keep = false(size(scoreVec));
    chosen = [];
    for i = 1:numel(candidateIdx)
        idx = candidateIdx(i);
        if isempty(chosen) || all(abs(idx - chosen) > minGap)
            keep(idx) = true;
            chosen = [chosen; idx]; %#ok<AGROW>
        end
    end

    keepIdx = find(keep);
    keepIdx = sort(keepIdx, 'ascend');
end

function detectThresh = resolveTriggerThreshold(maxScore, validStart, peakThresh, peakThreshMode, peakThreshSigma)
    validScores = maxScore(validStart & isfinite(maxScore));
    if isempty(validScores)
        detectThresh = peakThresh;
        return;
    end

    switch lower(string(peakThreshMode))
        case "fixed"
            detectThresh = peakThresh;
        case "hybrid"
            % 用 robust 统计量估计噪声底，吸收 ltePRACHDetect 的自适应门限思想。
            medScore = median(validScores);
            robustSigma = 1.4826 * median(abs(validScores - medScore));
            adaptThresh = medScore + peakThreshSigma * robustSigma;
            detectThresh = max(peakThresh, adaptThresh);
        otherwise
            error('peakThreshMode 仅支持 fixed 或 hybrid');
    end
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

function [msg1, cand] = buildMsg1ForMsg3WithCFO(results, rawFs, detFs, decim, targetPreambleIdx, targetTimeSec, targetTimeTolSec, selectMode)
% buildMsg1ForMsg3WithCFO
%
% 从最终去重后的results表中选取一个Msg1候选，并转换为Msg3译码脚本需要的msg1结构体。
% 该函数只做结果后处理，不改变原检测流程。
%
% 输出关键字段：
%   msg1.startDet0 : detFs采样率下的0-based Msg1起点样点
%   msg1.timeSec   : IQ文件内相对时间，单位秒
%   msg1.cfoHz     : Msg1 CFO估计值，单位Hz

    msg1 = struct();
    msg1.preambleIdx = NaN;
    msg1.startDet0 = NaN;
    msg1.timeSec = NaN;
    msg1.cfoHz = NaN;
    msg1.absSampleRaw = NaN;
    msg1.triggerScore = NaN;
    msg1.refinedScore = NaN;
    msg1.offsetInWindowDet = NaN;
    msg1.triggerPreamble = NaN;
    msg1.triggerStartRaw = NaN;
    msg1.refinedPreamble = NaN;
    msg1.refinedStartRaw = NaN;
    msg1.timingDeltaDet = NaN;
    msg1.startDet0FromTime = NaN;
    msg1.startDet0Diff = NaN;
    msg1.rawFs = rawFs;
    msg1.detFs = detFs;
    msg1.decim = decim;
    msg1.source = "PRACH_msg1_triggered_detect_fmt23_hybrid_modified_highspeed_cfo";

    cand = table();

    if isempty(results) || height(results) == 0
        return;
    end

    cand = results;

    if ~isempty(targetPreambleIdx) && isfinite(targetPreambleIdx)
        cand = cand(cand.preamble_idx == targetPreambleIdx, :);
    end

    if isempty(cand) || height(cand) == 0
        return;
    end

    if isfinite(targetTimeSec)
        dt = abs(cand.time_sec - targetTimeSec);
        cand = cand(dt <= targetTimeTolSec, :);
        if isempty(cand) || height(cand) == 0
            return;
        end
    end

    switch lower(string(selectMode))
        case "first_time"
            cand = sortrows(cand, 'time_sec', 'ascend');
            pick = cand(1, :);

        case "max_score"
            if any(strcmp(cand.Properties.VariableNames, 'refined_score'))
                cand = sortrows(cand, 'refined_score', 'descend');
            else
                cand = sortrows(cand, 'trigger_score', 'descend');
            end
            pick = cand(1, :);

        case "nearest_time"
            if ~isfinite(targetTimeSec)
                error('selectMsg1Mode=nearest_time 时必须设置 targetMsg1TimeSec。');
            end
            [~, ii] = min(abs(cand.time_sec - targetTimeSec));
            pick = cand(ii, :);

        otherwise
            error('未知 selectMsg1Mode=%s，可选 first_time|max_score|nearest_time。', string(selectMode));
    end

    msg1.preambleIdx = double(pick.preamble_idx(1));
    msg1.absSampleRaw = double(pick.abs_sample_raw(1));
    msg1.timeSec = double(pick.time_sec(1));

    % 关键换算：
    %   results.abs_sample_raw 是 rawFs 下的0-based样点；
    %   Msg3译码需要 detFs 下的0-based样点。
    msg1.startDet0 = round(msg1.absSampleRaw / decim);

    % 等价校验：由timeSec计算detFs起点。
    msg1.startDet0FromTime = round(msg1.timeSec * detFs);
    msg1.startDet0Diff = msg1.startDet0 - msg1.startDet0FromTime;

    % CFO联合精修输出。
    msg1.cfoHz = getTableScalarOrNaN(pick, 'cfo_hz');

    msg1.triggerScore = getTableScalarOrNaN(pick, 'trigger_score');
    msg1.refinedScore = getTableScalarOrNaN(pick, 'refined_score');
    msg1.offsetInWindowDet = getTableScalarOrNaN(pick, 'offset_in_window_det');
    msg1.triggerPreamble = getTableScalarOrNaN(pick, 'trigger_preamble');
    msg1.triggerStartRaw = getTableScalarOrNaN(pick, 'trigger_start_raw');
    msg1.refinedPreamble = getTableScalarOrNaN(pick, 'refined_preamble');
    msg1.refinedStartRaw = getTableScalarOrNaN(pick, 'refined_start_raw');
    msg1.timingDeltaDet = getTableScalarOrNaN(pick, 'timing_delta_det');
end

function v = getTableScalarOrNaN(T, varName)
    if any(strcmp(T.Properties.VariableNames, varName))
        v = double(T.(varName)(1));
    else
        v = NaN;
    end
end

function T = emptyTriggerTable()
    T = table([], [], [], 'VariableNames', {'preamble_idx','peak_score','start_det_local0'});
end
