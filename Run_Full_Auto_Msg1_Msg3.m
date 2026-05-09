% Run_Full_Auto_Msg1_Msg3.m
% 唯一推荐入口：
%   直接运行本脚本
% 执行链：
%   Run_Full_Auto_Msg1_Msg3.m
%     -> PRACH_msg1_chunk_realign_opt.m
%     -> Auto_Decode_Msg3.m
% 一键流水线：
%   1) 先跑 PRACH_msg1_chunk_realign_opt.m 生成 Msg1 检测结果
%   2) 用 MAC CSV 先验(seq / preamble / msg3资源 / timing_offset) 与 Msg1 结果做匹配
%   3) 逐条调用 Auto_Decode_Msg3.m 批量解码 Msg3
%
% 折中原则：
% - 对外只暴露“文件路径 + 少量必要LTE参数 + 少量门限”。
% - Msg1 / Msg3 大量超参仍保留在原脚本里，必要时再手动深调。
% - 优先用 MAC CSV 驱动要解的事件，避免把 PRACH 误检出的假 preamble 送去 Msg3 解码。

clear;clc;

this_script = mfilename('fullpath');
scriptDir = fileparts(this_script);
if ~isempty(scriptDir)
    addpath(scriptDir);
end

%% =========================
% 1) 用户输入区
% =========================
binFile = '';
macLogCsv = '';
outputDir = '';

% 可选：只跑指定 preamble / seq。留空([])表示按照 MAC CSV 里的所有事件自动跑。
targetPreambleIdx = [1];
targetSeq = [];

% 可选：若已有人跑过 Msg1 检测，可直接复用现成 CSV，跳过第一阶段。
reuseExistingMsg1Csv = false;
existingMsg1Csv = '';

% 自动模式：若目标 Msg1 CSV 已存在，则直接跳过 Msg1 检测
autoSkipMsg1WhenCsvExists = true;

% 控制台降噪：详细日志写文件，屏幕只留摘要
quietMsg1Console = true;
quietMsg3Console = true;

% Host日志时间 -> IQ时间的固定偏差(秒)。
hostToIqTimeBiasSec = 0;

% Msg1脚本内部仍有此参数，这里仅透传给检测阶段
maxPrachTimeErrSec = 0.35;

% 若同一 preamble 在时间窗内没有“可靠Msg1候选”，是否允许退化使用弱候选继续跑 Msg3
allowWeakMsg1Fallback = true;

% 同一 preamble 重复出现时，最多为每个 seq 保留多少个 Msg1 候选，并轮流试探
maxMsg1CandidatesPerSeq = 3;

% 兼容旧手工成功路径(调试开关): 如需强制完全按手工默认方式喂Msg3，可手动改为true。
% 默认关闭，因为在当前样本集上它会压坏一部分原本可解样本。
manualLikeMsg3Mode = false;

% Msg3 默认不强锁 TBS=hint，避免自动批跑时过度保守
forceAcceptOnlyHintTbs = false;

% Msg3 基站/测发先验参数：这里应优先由用户显式填写。
% 若设为 [] / NaN，则 buildDecodeJobs 会尝试从 MAC CSV 兜底提取；否则以这里为准。
msg3UserHints = struct( ...
    'tbs_bits', 56, ...
    'cs', 0, ...
    'ncellid', 153, ...
    'cshift_base', 0, ...
    'seq_group', 0);   % confirmed: SG=0 → corr=0.99; SG=3 was wrong

% 只解前 N 条匹配任务。inf=全部。
maxJobsToDecode = 1;

% 输出文件名
msg1OutputCsvName = '';
jobsCsvName = 'auto_msg3_jobs.csv';
summaryCsvName = 'auto_msg3_summary.csv';
pipelineLogName = 'pipeline.log';
msg3ResultDirName = 'msg3_results';

% 输出裁剪：关掉不需要的文件，减少文件夹杂物
saveJobsCsv      = false;  % jobs中间表，汇总里已有等效信息，通常不需要
saveMsg3ResultMat = false;  % 每候选的.mat调试包，仅深度调试时有用

% === Msg1阶段只暴露这些“必要基础参数” ===
rawFs = 30.72e6;

detFs = 15.36e6;
decim = 2;

ue = struct();

ue.NULRB      = 50;   % 50=10MHz, 100=20MHz — see CLAUDE.md

ue.DuplexMode = 'FDD';
ue.NFrame     = 0;
ue.NSubframe  = 0;

chs = struct();
chs.Format         = 0;
chs.SeqIdx         = 96;
chs.CyclicShiftIdx = 5;
chs.HighSpeed      = 1;
chs.FreqOffset     = 6;

% 这几个是比较高层、稳定的Msg1控制旋钮
msg1SpeedPreset = 'balanced';          % balanced | fast | ultra
msg1BlindSearchProtection = 'light';   % off | light | strong
msg1MinReliableHitScoreForMsg3 = 0.0002;
msg1SensitivityPreset = 'normal';      % normal | weak | ultra_weak

% Msg1 深层超参覆盖：auto 模式下会完整注入 PRACH_msg1_chunk_realign_opt.m
% 留空=沿用 opt 内默认值；填值=覆盖 opt 默认值。
% 常用示例：
%   msg1OptOverrides.localWinMs = 4.0;
%   msg1OptOverrides.stepMs = 1.0;
%   msg1OptOverrides.dupThreshMs = 1.5;
%   msg1OptOverrides.hitScoreMin = 5e-4;
%   msg1OptOverrides.timingMinAdoptScore = 5e-4;
%   msg1OptOverrides.timingMinLockScore = 1e-3;
%   msg1OptOverrides.lockScoreThresh = 1e-3;
msg1OptOverrides = struct();

%% =========================
% 2) 路径解析
% =========================
binFile = resolveBinFile(binFile);
macLogCsv = resolveMacCsv(macLogCsv, binFile);
outputDir = resolveOutputDir(outputDir, scriptDir, binFile);
runPrefix = makeRunPrefix(binFile);
if strlength(string(msg1OutputCsvName)) == 0
    msg1OutputCsvName = sprintf('%s-msg1.csv', runPrefix);
end
jobsCsvName = applyRunPrefixIfNeeded(jobsCsvName, runPrefix);
summaryCsvName = applyRunPrefixIfNeeded(summaryCsvName, runPrefix);
pipelineLogName = applyRunPrefixIfNeeded(pipelineLogName, runPrefix);
msg3ResultDirName = applyRunPrefixIfNeeded(msg3ResultDirName, runPrefix);

if ~exist(outputDir, 'dir')
    mkdir(outputDir);
end

msg1OutputCsv = resolveMsg1CsvPath(reuseExistingMsg1Csv, existingMsg1Csv, outputDir, msg1OutputCsvName);
jobsCsv = fullfile(outputDir, jobsCsvName);
summaryCsv = fullfile(outputDir, summaryCsvName);
pipelineLogPath = fullfile(outputDir, pipelineLogName);
msg3ResultDir = fullfile(outputDir, msg3ResultDirName);

if saveMsg3ResultMat && ~exist(msg3ResultDir, 'dir')
    mkdir(msg3ResultDir);
end

msg1Script = fullfile(scriptDir, 'PRACH_msg1_chunk_realign_opt.m');
msg3Script = fullfile(scriptDir, 'Auto_Decode_Msg3.m');

writeTextFile(pipelineLogPath, sprintf('[pipeline start] %s\n', datestr(now, 'yyyy-mm-dd HH:MM:SS')));
printStatus('================ 全自动 Msg1->Msg3 流水线 ================');
printStatus('entry     : Run_Full_Auto_Msg1_Msg3.m');
printStatus('pipeline  : Msg1(PRACH_msg1_chunk_realign_opt.m) -> Msg3(Auto_Decode_Msg3.m)');
printStatus(sprintf('binFile   : %s', binFile));
printStatus(sprintf('macLogCsv : %s', macLogCsv));
printStatus(sprintf('outputDir : %s', outputDir));
printStatus(sprintf('bias      : %+0.6f s', hostToIqTimeBiasSec));
printStatus(sprintf('log       : %s', pipelineLogPath));
printStatus(sprintf('results   : %s', msg3ResultDir));
printStatus(sprintf('[CFG] Shared radio: rawFs=%.3fMHz detFs=%.3fMHz decim=%d NULRB=%d Duplex=%s', ...
    rawFs/1e6, detFs/1e6, decim, ue.NULRB, string(ue.DuplexMode)));
printStatus(sprintf('[CFG] Msg3 user hints: tbs=%s cs=%s ncellid=%s cshift=%s seq_group=%s', ...
    fmtMaybeNumber(msg3UserHints, 'tbs_bits'), fmtMaybeNumber(msg3UserHints, 'cs'), ...
    fmtMaybeNumber(msg3UserHints, 'ncellid'), fmtMaybeNumber(msg3UserHints, 'cshift_base'), ...
    fmtMaybeNumber(msg3UserHints, 'seq_group')));

%% =========================
% 3) Stage-A: Msg1检测
% =========================
reuseMsg1CsvNow = false;
if reuseExistingMsg1Csv && isfile(msg1OutputCsv)
    reuseMsg1CsvNow = true;
elseif autoSkipMsg1WhenCsvExists && isfile(msg1OutputCsv)
    if isMsg1CsvSafeToReuse(msg1OutputCsv, binFile)
        reuseMsg1CsvNow = true;
    else
        printStatus(sprintf('[AUTO] 发现旧 Msg1 CSV 但不属于当前 bin，拒绝复用: %s', msg1OutputCsv));
        printStatus(sprintf('[AUTO] 当前 bin: %s', binFile));
    end
end

if reuseMsg1CsvNow
    printStatus(' ');
    printStatus('[STEP1/3] 寻找 Msg1');
    fInfo = dir(msg1OutputCsv);
    if isempty(fInfo)
        printStatus(sprintf('[AUTO] 复用现有 Msg1 CSV: %s', msg1OutputCsv));
    else
        printStatus(sprintf('[AUTO] 已存在 Msg1 CSV，跳过检测: %s', msg1OutputCsv));
        printStatus(sprintf('[AUTO] 现有 CSV 创建/修改时间: %s', char(datetime(fInfo.datenum, 'ConvertFrom', 'datenum', 'Format', 'yyyy-MM-dd HH:mm:ss'))));
    end
else
    printStatus(' ');
    printStatus('[STEP1/3] 寻找 Msg1');
    printStatus(sprintf('[AUTO] 因不存在文件 %s，开始 Msg1 检测。', msg1OutputCsv));
    printStatus(sprintf('[AUTO] 初始参数: rawFs=%.3fMHz, detFs=%.3fMHz, decim=%d, speed=%s, blind=%s, reliable_th=%.3f', ...
        rawFs/1e6, detFs/1e6, decim, string(msg1SpeedPreset), string(msg1BlindSearchProtection), msg1MinReliableHitScoreForMsg3));
    msg1Cfg = struct();
    msg1Cfg.binFile = binFile;
    msg1Cfg.outputCsv = msg1OutputCsv;
    msg1Cfg.macLogCsv = macLogCsv;
    msg1Cfg.targetPreambleIdx = [];
    msg1Cfg.targetSeq = [];
    msg1Cfg.targetTimeTolSec = maxPrachTimeErrSec;
    msg1Cfg.hostToIqTimeBiasSec = hostToIqTimeBiasSec;
    msg1Cfg.targetPreambleOnlyDetect = false;
    msg1Cfg.speedPreset = msg1SpeedPreset;
    msg1Cfg.blindSearchProtection = msg1BlindSearchProtection;
    msg1Cfg.minReliableHitScoreForMsg3 = msg1MinReliableHitScoreForMsg3;
    msg1Cfg.rawFs = rawFs;
    msg1Cfg.detFs = detFs;
    msg1Cfg.decim = decim;
    msg1Cfg.ue = ue;
    msg1Cfg.chs = chs;
    switch lower(string(msg1SensitivityPreset))
        case "normal"
        case "weak"
            msg1Cfg = setMsg1CfgDefault(msg1Cfg, 'hitScoreMin', 2e-4);
            msg1Cfg = setMsg1CfgDefault(msg1Cfg, 'timingMinAdoptScore', 3e-4);
            msg1Cfg = setMsg1CfgDefault(msg1Cfg, 'timingMinLockScore', 5e-4);
            msg1Cfg = setMsg1CfgDefault(msg1Cfg, 'lockScoreThresh', 5e-4);
            msg1Cfg.minReliableHitScoreForMsg3 = min(msg1Cfg.minReliableHitScoreForMsg3, 5e-4);
        case {"ultra_weak", "ultraweak"}
            msg1Cfg = setMsg1CfgDefault(msg1Cfg, 'hitScoreMin', 1e-4);
            msg1Cfg = setMsg1CfgDefault(msg1Cfg, 'timingMinAdoptScore', 1e-4);
            msg1Cfg = setMsg1CfgDefault(msg1Cfg, 'timingMinLockScore', 2e-4);
            msg1Cfg = setMsg1CfgDefault(msg1Cfg, 'lockScoreThresh', 2e-4);
            msg1Cfg.minReliableHitScoreForMsg3 = min(msg1Cfg.minReliableHitScoreForMsg3, 2e-4);
        otherwise
            error('未知 msg1SensitivityPreset=%s，允许: normal|weak|ultra_weak', string(msg1SensitivityPreset));
    end
    if ~isempty(fieldnames(msg1OptOverrides))
        extraFields = fieldnames(msg1OptOverrides);
        for ii = 1:numel(extraFields)
            msg1Cfg.(extraFields{ii}) = msg1OptOverrides.(extraFields{ii});
        end
        printStatus(sprintf('[AUTO] 额外注入 Msg1 超参: %s', strjoin(extraFields, ', ')));
    end
    printStatus(sprintf('[AUTO] Msg1 sensitivity=%s, hitScoreMin=%s, reliableHit=%s, timingAdopt=%s, timingLock=%s, lockScore=%s', ...
        string(msg1SensitivityPreset), ...
        fmtOptScalar(msg1Cfg, 'hitScoreMin'), ...
        fmtOptScalar(msg1Cfg, 'minReliableHitScoreForMsg3'), ...
        fmtOptScalar(msg1Cfg, 'timingMinAdoptScore'), ...
        fmtOptScalar(msg1Cfg, 'timingMinLockScore'), ...
        fmtOptScalar(msg1Cfg, 'lockScoreThresh')));

    runMsg1Detector(msg1Cfg, msg1Script, pipelineLogPath, quietMsg1Console);
    if ~isfile(msg1OutputCsv)
        error('Msg1检测完成后未发现输出CSV: %s', msg1OutputCsv);
    end
end

%% =========================
% 4) Stage-B: 用 MAC CSV 合并/筛选 Msg1 候选
% =========================
printStatus(' ');
printStatus('[STEP2/3] 合并 Msg1 检测结果 与 MAC 先验');
[jobs, cfgCell] = buildDecodeJobs( ...
    binFile, macLogCsv, msg1OutputCsv, targetPreambleIdx, targetSeq, ...
    hostToIqTimeBiasSec, allowWeakMsg1Fallback, forceAcceptOnlyHintTbs, maxMsg1CandidatesPerSeq, ...
    manualLikeMsg3Mode, ue.NULRB, rawFs, detFs, decim, string(ue.DuplexMode), msg3UserHints);

if saveJobsCsv
    writetable(jobs, jobsCsv);
    printStatus(sprintf('[AUTO] 已写出解码任务表: %s', jobsCsv));
end
printStatus(sprintf('[AUTO] 任务统计: matched=%d, matched_reliable=%d, matched_weak=%d, weak_only=%d, no_prach=%d', ...
    nnz(startsWith(string(jobs.match_status), "matched")), ...
    nnz(string(jobs.match_status) == "matched_reliable"), ...
    nnz(string(jobs.match_status) == "matched_weak"), ...
    nnz(string(jobs.match_status) == "weak_only"), ...
    nnz(string(jobs.match_status) == "no_prach_same_preamble")));

runMask = startsWith(string(jobs.match_status), "matched");
if ~any(runMask)
    warning('没有可执行的 Msg3 解码任务。请先检查 jobs CSV / Msg1 阶段门限。');
    return;
end

if isfinite(maxJobsToDecode)
    runIdx = find(runMask);
    runIdx = runIdx(1:min(numel(runIdx), maxJobsToDecode));
    tmpMask = false(size(runMask));
    tmpMask(runIdx) = true;
    runMask = tmpMask;
end

%% =========================
% 5) Stage-C: 批量 Msg3 解码
% =========================
summaryRows = repmat(makeEmptySummaryRow(), 0, 1);
runIndices = find(runMask);

printStatus(' ');
printStatus(sprintf('[STEP3/3] 开始批量 Msg3 解码，共 %d 条任务。', numel(runIndices)));
appendTextFile(pipelineLogPath, sprintf('\n[START] Msg3 batch decode\nbin=%s\nmac=%s\njobs=%s\nsummary=%s\n\n', ...
    binFile, macLogCsv, jobsCsv, summaryCsv));
printStatus(sprintf('[AUTO] 流水线日志: %s', pipelineLogPath));
for ii = 1:numel(runIndices)
    rowIdx = runIndices(ii);
    printStatus('------------------------------------------------------------');
    printStatus(sprintf('[AUTO][%d/%d] seq=%d, preamble=%d, match=%s, |dt|=%.6fs', ...
        ii, numel(runIndices), jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), ...
        string(jobs.match_status(rowIdx)), jobs.time_err_sec(rowIdx)));
    printStatus(sprintf('  msg1: time=%.6fs, hit=%.4f, timing=%.4f, reliable=%d', ...
        jobs.picked_msg1_sec(rowIdx), jobs.msg1_hit_score(rowIdx), jobs.msg1_timing_score(rowIdx), jobs.msg1_is_reliable(rowIdx)));
    printStatus(sprintf('  link: policy=%s reason=%s occ=%d det_occ=%d det_id=%d cand=%d', ...
        string(jobs.bridge_policy_name(rowIdx)), string(jobs.bridge_reason_code(rowIdx)), ...
        jobs.preamble_occ_idx(rowIdx), jobs.picked_msg1_occ_idx(rowIdx), jobs.picked_det_id(rowIdx), jobs.msg1_candidate_count(rowIdx)));
    printStatus(sprintf('  msg3: rnti=0x%s, frame=%d, sf=%d, rb_start=%d, rb_count=%d', ...
        string(jobs.tc_rnti_hex(rowIdx)), jobs.msg3_frame(rowIdx), jobs.msg3_sf(rowIdx), ...
        jobs.msg3_rb_start(rowIdx), jobs.msg3_rb_count(rowIdx)));

    sumRow = makeEmptySummaryRow();
    sumRow.seq = jobs.seq(rowIdx);
    sumRow.preamble_idx = jobs.preamble_idx(rowIdx);
    sumRow.expected_msg1_sec = jobs.expected_msg1_sec(rowIdx);
    sumRow.expected_msg1_sec_iq = jobs.expected_msg1_sec_iq(rowIdx);
    sumRow.picked_msg1_sec = jobs.picked_msg1_sec(rowIdx);
    sumRow.time_err_sec = jobs.time_err_sec(rowIdx);
    sumRow.msg1_hit_score = jobs.msg1_hit_score(rowIdx);
    sumRow.msg1_timing_score = jobs.msg1_timing_score(rowIdx);
    sumRow.msg1_is_reliable = jobs.msg1_is_reliable(rowIdx);
    sumRow.match_status = string(jobs.match_status(rowIdx));
    sumRow.success_level = string(jobs.success_level(rowIdx));
    sumRow.tc_rnti_hex = string(jobs.tc_rnti_hex(rowIdx));
    sumRow.msg3_frame = jobs.msg3_frame(rowIdx);
    sumRow.msg3_sf = jobs.msg3_sf(rowIdx);
    sumRow.msg3_delay_ms = jobs.msg3_delay_ms(rowIdx);
    sumRow.msg3_rb_start = jobs.msg3_rb_start(rowIdx);
    sumRow.msg3_rb_count = jobs.msg3_rb_count(rowIdx);
    sumRow.preamble_occ_idx = jobs.preamble_occ_idx(rowIdx);
    sumRow.picked_msg1_occ_idx = jobs.picked_msg1_occ_idx(rowIdx);
    sumRow.picked_det_id = jobs.picked_det_id(rowIdx);
    sumRow.msg1_candidate_count = jobs.msg1_candidate_count(rowIdx);
    sumRow.selected_candidate_rank = NaN;
    sumRow.selected_policy_name = string(jobs.bridge_policy_name(rowIdx));
    sumRow.selected_reason_code = string(jobs.bridge_reason_code(rowIdx));
    sumRow.selected_interface_variant = "";

    try
        cfgList = cfgCell{rowIdx};
        if ~iscell(cfgList)
            cfgList = {cfgList};
        end
        decAttempts = cell(numel(cfgList), 1);
        matPaths = strings(numel(cfgList), 1);
        successIdx = NaN;
        chosenIdx = 1;

        for candIdx = 1:numel(cfgList)
            candCfg = cfgList{candIdx};
            candCfg.prach_seqidx     = chs.SeqIdx;
            candCfg.prach_highspeed  = chs.HighSpeed;
            candCfg.prach_cshiftidx  = chs.CyclicShiftIdx;
            candCfg.prach_freqoffset = chs.FreqOffset;
            logTag = sprintf('seq_%04d_pre_%02d_cand%02d', jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), candIdx);
            if saveMsg3ResultMat
                msg3ResultMatPath = fullfile(msg3ResultDir, [logTag '.mat']);
            else
                msg3ResultMatPath = '';
            end
            matPaths(candIdx) = string(msg3ResultMatPath);
            effectiveMsg1Sec = cfgEffectiveMsg1Sec(candCfg);
            msg3HintSummary = formatMsg3HintSummary(candCfg);

            printStatus(sprintf('  try : cand=%d/%d msg1=%.6fs det_id=%d det_occ=%d', ...
                candIdx, numel(cfgList), effectiveMsg1Sec, candCfg.msg1_det_id, candCfg.msg1_det_occ_idx));
            printStatus(sprintf('        policy=%s reason=%s variant=%s msg3=(%d,%d) delay=%d rb=(%d,%d)', ...
                string(candCfg.bridge_policy_name), string(candCfg.bridge_reason_code), ...
                string(candCfg.interface_variant), candCfg.msg3_frame, candCfg.msg3_sf, candCfg.msg3_delay_ms, ...
                candCfg.msg3_rb_start, candCfg.msg3_rb_count));
            printStatus(sprintf('        hints : %s', msg3HintSummary));
            appendTextFile(pipelineLogPath, sprintf( ...
                '\n============================================================\n[SEQ=%d PRE=%d CAND=%d/%d]\npolicy=%s\nreason=%s\nvariant=%s\nmsg1=%.6fs det_id=%d det_occ=%d rnti=0x%s msg3=(%d,%d) delay=%d rb=(%d,%d)\nhints=%s\n', ...
                jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), candIdx, numel(cfgList), char(string(candCfg.bridge_policy_name)), ...
                char(string(candCfg.bridge_reason_code)), char(string(candCfg.interface_variant)), ...
                effectiveMsg1Sec, candCfg.msg1_det_id, candCfg.msg1_det_occ_idx, char(string(candCfg.tc_rnti_hex)), ...
                candCfg.msg3_frame, candCfg.msg3_sf, candCfg.msg3_delay_ms, candCfg.msg3_rb_start, candCfg.msg3_rb_count, char(msg3HintSummary)));

            dec = runMsg3Decoder(candCfg, msg3Script, pipelineLogPath, msg3ResultMatPath, quietMsg3Console);
            decAttempts{candIdx} = dec;
            if isfield(dec, 'decode_ok') && logical(dec.decode_ok)
                successIdx = candIdx;
                chosenIdx = candIdx;
                break;
            end
        end

        if ~isnan(successIdx)
            dec = decAttempts{successIdx};
        else
            bestCorrVec = nan(numel(decAttempts), 1);
            for kk = 1:numel(decAttempts)
                if ~isempty(decAttempts{kk}) && isfield(decAttempts{kk}, 'best_corr')
                    bestCorrVec(kk) = decAttempts{kk}.best_corr;
                end
            end
            validBest = find(isfinite(bestCorrVec));
            if isempty(validBest)
                chosenIdx = 1;
            else
                [~, localBestIdx] = max(bestCorrVec(validBest));
                chosenIdx = validBest(localBestIdx);
            end
            dec = decAttempts{chosenIdx};
        end

        sumRow.msg3_log_path = string(pipelineLogPath);
        sumRow.msg3_result_mat_path = matPaths(chosenIdx);
        sumRow.selected_candidate_rank = chosenIdx;
        sumRow.msg3_hint_tbs_first = jobs.msg3_hint_tbs_first(rowIdx);
        sumRow.msg3_hint_cs = jobs.msg3_hint_cs(rowIdx);
        sumRow.msg3_hint_ncellid = jobs.msg3_hint_ncellid(rowIdx);
        sumRow.msg3_hint_cshift_base = jobs.msg3_hint_cshift_base(rowIdx);
        sumRow.msg3_hint_seq_group = jobs.msg3_hint_seq_group(rowIdx);
        if isfield(cfgList{chosenIdx}, 'interface_variant')
            sumRow.selected_interface_variant = string(cfgList{chosenIdx}.interface_variant);
        end
        if isfield(cfgList{chosenIdx}, 'bridge_policy_name')
            sumRow.selected_policy_name = string(cfgList{chosenIdx}.bridge_policy_name);
        end
        if isfield(cfgList{chosenIdx}, 'bridge_reason_code')
            sumRow.selected_reason_code = string(cfgList{chosenIdx}.bridge_reason_code);
        end
        sumRow.decode_ok = logical(dec.decode_ok);
        if dec.decode_ok
            sumRow.decode_status = "decoded_ok";
        else
            sumRow.decode_status = "decoded_fail";
        end
        sumRow.decoded_hex = string(dec.decoded_hex);
        sumRow.best_corr = dec.best_corr;
        sumRow.best_delta = dec.best_delta;
        sumRow.best_decode_delta = dec.best_decode_delta;
        sumRow.best_decode_rv = dec.best_decode_rv;
        sumRow.best_decode_tbs = dec.best_decode_tbs;
        sumRow.best_decode_shortened = dec.best_decode_shortened;
        sumRow.best_decode_ncellid = dec.best_decode_ncellid;
        sumRow.best_decode_rb_start = dec.best_decode_rb_start;
        sumRow.best_decode_rb_count = dec.best_decode_rb_count;
        sumRow.best_decode_cs = dec.best_decode_cs;
        sumRow.best_decode_cshift_base = dec.best_decode_cshift_base;
        sumRow.best_decode_noise = dec.best_decode_noise;
        sumRow.best_decode_phy_hop = string(dec.best_decode_phy_hop);
        sumRow.error_message = "";
        if dec.decode_ok
            printStatus(sprintf('[AUTO][OK] seq=%d preamble=%d cand=%d corr=%.4f delta=%+d tbs=%d rv=%d hex=%s', ...
                jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), chosenIdx, dec.best_corr, dec.best_decode_delta, ...
                dec.best_decode_tbs, dec.best_decode_rv, shortHexForPrint(string(dec.decoded_hex))));
            if saveMsg3ResultMat
                printStatus(sprintf('  saved: mat=%s', matPaths(chosenIdx)));
            end
        else
            printStatus(sprintf('[AUTO][FAIL] seq=%d preamble=%d bestCand=%d bestCorr=%.4f bestDelta=%+d', ...
                jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), chosenIdx, dec.best_corr, dec.best_delta));
            printStatus(sprintf('  hex  : %s', shortHexForPrint(string(dec.decoded_hex))));
        end
    catch ME
        sumRow.decode_ok = false;
        sumRow.decode_status = "decoder_error";
        sumRow.error_message = string(ME.message);
        printStatus(sprintf('[AUTO][ERR] seq=%d preamble=%d err=%s', ...
            jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), ME.message));
        appendTextFile(pipelineLogPath, sprintf('\n[ERROR] seq=%d preamble=%d err=%s\n', ...
            jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), ME.message));
    end

    summaryRows(end+1,1) = sumRow; %#ok<SAGROW>
    % Checkpoint every 5 jobs for crash safety; avoids O(N²) rewrite each iteration.
    if mod(ii, 5) == 0
        writetable(struct2table(summaryRows), summaryCsv);
    end
end

summaryT = struct2table(summaryRows);
writetable(summaryT, summaryCsv);
printStatus(' ');
printStatus(sprintf('[AUTO] 解码总结已写出: %s', summaryCsv));

okN = nnz(summaryT.decode_ok);
printStatus(sprintf('[AUTO] 完成: 成功 %d / %d', okN, height(summaryT)));
printStatus('[AUTO] 最终汇总表:');
disp(buildConsoleSummaryTable(summaryT));

%% =========================
% 局部函数
% =========================

function binFile = resolveBinFile(binFile)
    if strlength(string(binFile)) > 0 && isfile(binFile)
        return;
    end
    [f, p] = uigetfile('*.bin', '请选择上行IQ .bin 文件');
    if isequal(f, 0)
        error('未选择 .bin 文件，流程终止。');
    end
    binFile = fullfile(p, f);
end

function macLogCsv = resolveMacCsv(macLogCsv, binFile)
    if strlength(string(macLogCsv)) > 0 && isfile(macLogCsv)
        return;
    end
    binFolder = fileparts(binFile);
    csvList = dir(fullfile(binFolder, '*.csv'));
    if numel(csvList) == 1
        macLogCsv = fullfile(csvList(1).folder, csvList(1).name);
        return;
    end
    [f, p] = uigetfile('*.csv', '请选择对应的 MAC 先验 CSV');
    if isequal(f, 0)
        error('未选择 MAC CSV，无法自动提取 Msg3 参数。');
    end
    macLogCsv = fullfile(p, f);
end

function outputDir = resolveOutputDir(outputDir, scriptDir, binFile)
    if strlength(string(outputDir)) > 0
        return;
    end
    outputDir = fileparts(binFile);
end

function out = resolveMsg1CsvPath(reuseExistingMsg1Csv, existingMsg1Csv, outputDir, msg1OutputCsvName)
    if reuseExistingMsg1Csv && strlength(string(existingMsg1Csv)) > 0
        out = existingMsg1Csv;
        return;
    end
    out = fullfile(outputDir, msg1OutputCsvName);
end

function prefix = makeRunPrefix(binFile)
    [binFolder, binStem, ~] = fileparts(binFile);
    [~, folderName] = fileparts(binFolder);
    folderName = string(strtrim(folderName));
    binStem = string(strtrim(binStem));
    folderNum = str2double(folderName);
    if isfinite(folderNum)
        folderTag = sprintf('%02d', round(folderNum));
    else
        folderTag = sanitizeFileToken(folderName);
    end
    binTag = sanitizeFileToken(binStem);
    rawFolderTag = sanitizeFileToken(folderName);
    if startsWith(lower(string(binTag)), lower(string(folderTag)) + "-")
        prefix = char(binTag);
    elseif strlength(string(rawFolderTag)) > 0 && startsWith(lower(string(binTag)), lower(string(rawFolderTag)) + "-")
        prefix = sprintf('%s-%s', char(folderTag), extractAfter(string(binTag), strlength(string(rawFolderTag)) + 1));
    else
        prefix = sprintf('%s-%s', char(folderTag), char(binTag));
    end
end

function out = sanitizeFileToken(in)
    out = regexprep(char(string(in)), '[^\w\-]+', '-');
    out = regexprep(out, '-{2,}', '-');
    out = regexprep(out, '^-|-$', '');
    if isempty(out)
        out = 'run';
    end
end

function out = applyRunPrefixIfNeeded(nameIn, runPrefix)
    nameIn = char(string(nameIn));
    runPrefix = char(string(runPrefix));
    if startsWith(lower(string(nameIn)), lower(string(runPrefix)) + "-")
        out = nameIn;
    else
        out = sprintf('%s-%s', runPrefix, nameIn);
    end
end

function tf = isMsg1CsvSafeToReuse(msg1CsvPath, binFile)
    tf = false;
    if ~isfile(msg1CsvPath) || ~isfile(binFile)
        return;
    end
    csvFolder = string(fileparts(msg1CsvPath));
    binFolder = string(fileparts(binFile));
    tf = strcmpi(char(csvFolder), char(binFolder));
end

function runMsg1Detector(cfg, scriptPath, logPath, quietConsole)
    cfg.auto_clear_console = false;
    if quietConsole
        appendTextFile(logPath, sprintf('[START] Msg1 detect\nbin=%s\noutputCsv=%s\n', ...
            cfg.binFile, cfg.outputCsv));
        captured = runWithHeartbeat(@() executeMsg1Script(scriptPath, cfg), ...
            '[STEP1/3] Msg1 still running', logPath, 10);
        appendTextFile(logPath, captured);
    else
        executeMsg1Script(scriptPath, cfg);
    end
end

function dec = runMsg3Decoder(cfg, scriptPath, logPath, resultMatPath, quietConsole)
    cfg.auto_show_plots = false;
    cfg.auto_clear_console = false;
    if quietConsole
        variantText = "";
        if isfield(cfg, 'interface_variant')
            variantText = string(cfg.interface_variant);
        end
        policyText = "";
        if isfield(cfg, 'bridge_policy_name')
            policyText = string(cfg.bridge_policy_name);
        end
        reasonText = "";
        if isfield(cfg, 'bridge_reason_code')
            reasonText = string(cfg.bridge_reason_code);
        end
        appendTextFile(logPath, sprintf('[Msg3] preamble=%d rnti=%s policy=%s reason=%s variant=%s msg3=(%d,%d) delay=%d rb=(%d,%d)\n', ...
            cfg.preamble_idx, string(cfg.tc_rnti_hex), policyText, reasonText, variantText, cfg.msg3_frame, cfg.msg3_sf, cfg.msg3_delay_ms, cfg.msg3_rb_start, cfg.msg3_rb_count));
        [captured, dec] = runWithHeartbeatResult(@() executeMsg3Script(scriptPath, cfg), ...
            '[STEP3/3] Msg3 still running', logPath, 15);
        appendTextFile(logPath, captured);
    else
        dec = executeMsg3Script(scriptPath, cfg);
        captured = "";
    end
    dec.msg3_log_path = string(logPath);
    dec.captured_console = string(captured);
    if strlength(string(resultMatPath)) > 0
        save(resultMatPath, 'dec');
    end
end

function executeMsg1Script(scriptPath, cfg)
    MSG1_AUTO_CFG = cfg; %#ok<NASGU>
    run(scriptPath);
end

function dec = executeMsg3Script(scriptPath, cfg)
    AUTO_CFG = cfg; %#ok<NASGU>
    run(scriptPath);
    if exist('AUTO_DECODE_RESULT', 'var') && isstruct(AUTO_DECODE_RESULT)
        dec = AUTO_DECODE_RESULT;
    else
        error('Auto_Decode_Msg3.m 未返回 AUTO_DECODE_RESULT。');
    end
end

function s = fmtOptScalar(cfg, fieldName)
    if isfield(cfg, fieldName)
        s = sprintf('%.6g', double(cfg.(fieldName)));
    else
        s = '(default)';
    end
end

function cfg = setMsg1CfgDefault(cfg, fieldName, value)
    if ~isfield(cfg, fieldName)
        cfg.(fieldName) = value;
    end
end

function txt = fmtMaybeNumber(S, fieldName)
    v = getStructFieldOrDefault(S, fieldName, NaN);
    if isempty(v) || any(~isfinite(double(v(:))))
        txt = '(csv/default)';
    else
        txt = sprintf('%.6g', double(v(1)));
    end
end

function v = getStructFieldOrDefault(S, fieldName, defaultVal)
    if isstruct(S) && isfield(S, fieldName)
        v = S.(fieldName);
    else
        v = defaultVal;
    end
end

function v = resolveUserOrCsvHint(userVal, csvVal, defaultVal, doRound)
    if nargin < 4
        doRound = false;
    end
    if ~isempty(userVal) && all(isfinite(double(userVal(:))))
        v = double(userVal(1));
    elseif ~isempty(csvVal) && all(isfinite(double(csvVal(:))))
        v = double(csvVal(1));
    else
        v = double(defaultVal);
    end
    if doRound
        v = round(v);
    end
end

function txt = formatMsg3HintSummary(cfg)
    txt = sprintf('tbs=%s cs=%s ncellid=%s cshift=%s seq_group=%s', ...
        fmtOptScalar(cfg, 'msg3_hint_tbs_first'), ...
        fmtOptScalar(cfg, 'msg3_hint_cs'), ...
        fmtOptScalar(cfg, 'msg3_hint_ncellid'), ...
        fmtOptScalar(cfg, 'msg3_hint_cshift_base'), ...
        fmtOptScalar(cfg, 'msg3_hint_seq_group'));
end

function v = toDoubleScalarIfPresent(T, rowIdx, colName, defaultVal)
    if isempty(colName)
        v = defaultVal;
    else
        v = toDoubleScalar(T{rowIdx, colName}, defaultVal);
    end
end

function tbsBits = resolveMsg3HintTbs(T, rowIdx, colBits, colBytes, defaultBits)
    tbsBits = defaultBits;
    if ~isempty(colBits)
        v = toDoubleScalar(T{rowIdx, colBits}, defaultBits);
        if isfinite(v) && v > 0
            tbsBits = round(v);
            return;
        end
    end
    if ~isempty(colBytes)
        v = toDoubleScalar(T{rowIdx, colBytes}, defaultBits / 8);
        if isfinite(v) && v > 0
            % MAC/日志里常见 tbsize=字节数；这里统一转成 bit hint 给 Msg3 解码器
            tbsBits = round(v * 8);
        end
    end
end

function writeTextFile(pathOut, txt)
    fid = fopen(pathOut, 'w');
    if fid < 0
        error('无法写日志文件: %s', pathOut);
    end
    cleaner = onCleanup(@() fclose(fid));
    fwrite(fid, char(string(txt)));
end

function appendTextFile(pathOut, txt)
    fid = fopen(pathOut, 'a');
    if fid < 0
        error('无法追加日志文件: %s', pathOut);
    end
    cleaner = onCleanup(@() fclose(fid));
    fwrite(fid, char(string(txt)));
end

function captured = runWithHeartbeat(runFn, label, logPath, periodSec)
    t0 = tic;
    diaryPath = [tempname '.log'];
    heartbeat = timer( ...
        'ExecutionMode', 'fixedSpacing', ...
        'Period', periodSec, ...
        'BusyMode', 'drop', ...
        'TimerFcn', @(~,~) heartbeatTick(label, logPath, toc(t0)));
    cleaner = onCleanup(@() stopDeleteTimer(heartbeat));
    diaryCleaner = onCleanup(@() stopDiarySafely());
    start(heartbeat);
    diary(diaryPath);
    diary on;
    runFn();
    diary off;
    captured = readTextIfExists(diaryPath);
    heartbeatTick([label ' done'], logPath, toc(t0));
end

function [captured, result] = runWithHeartbeatResult(runFn, label, logPath, periodSec)
    t0 = tic;
    result = [];
    diaryPath = [tempname '.log'];
    heartbeat = timer( ...
        'ExecutionMode', 'fixedSpacing', ...
        'Period', periodSec, ...
        'BusyMode', 'drop', ...
        'TimerFcn', @(~,~) heartbeatTick(label, logPath, toc(t0)));
    cleaner = onCleanup(@() stopDeleteTimer(heartbeat));
    diaryCleaner = onCleanup(@() stopDiarySafely());
    start(heartbeat);
    diary(diaryPath);
    diary on;
    result = runFn();
    diary off;
    captured = readTextIfExists(diaryPath);
    heartbeatTick([label ' done'], logPath, toc(t0));
end

function heartbeatTick(label, logPath, elapsedSec)
    fprintf(2, '%s ... elapsed=%.1fs log=%s\n', char(string(label)), elapsedSec, logPath);
    drawnow limitrate;
end

function stopDeleteTimer(t)
    try
        stop(t);
    catch
    end
    try
        delete(t);
    catch
    end
end

function stopDiarySafely()
    try
        diary off;
    catch
    end
end

function txt = readTextIfExists(pathIn)
    txt = "";
    try
        if isfile(pathIn)
            txt = string(fileread(pathIn));
        end
    catch
    end
end

function out = shortHexForPrint(hexText)
    s = char(string(hexText));
    if isempty(s)
        out = '<empty>';
    elseif numel(s) <= 24
        out = s;
    else
        out = [s(1:24) '...'];
    end
end

function sec = cfgEffectiveMsg1Sec(cfg)
    sec = NaN;
    if isfield(cfg, 'approx_prach_sec_iq')
        v = double(cfg.approx_prach_sec_iq);
        if isfinite(v)
            sec = v;
            return;
        end
    end
    if isfield(cfg, 'approx_prach_sec_csv')
        v = double(cfg.approx_prach_sec_csv);
        if isfinite(v)
            sec = v;
        end
    end
end

function printStatus(txt)
    fprintf('%s\n', char(string(txt)));
    drawnow;
end

function T = buildConsoleSummaryTable(summaryT)
    n = height(summaryT);
    hexShort = strings(n,1);
    for i = 1:n
        hexShort(i) = string(shortHexForPrint(summaryT.decoded_hex(i)));
    end

    T = table( ...
        summaryT.seq, ...
        summaryT.preamble_idx, ...
        summaryT.decode_status, ...
        summaryT.decode_ok, ...
        summaryT.selected_policy_name, ...
        summaryT.tc_rnti_hex, ...
        summaryT.selected_candidate_rank, ...
        summaryT.msg1_is_reliable, ...
        summaryT.msg1_hit_score, ...
        summaryT.best_corr, ...
        summaryT.best_decode_tbs, ...
        hexShort, ...
        'VariableNames', { ...
            'seq', 'preamble', 'status', 'ok', 'policy', 'rnti', 'cand', ...
            'msg1_rel', 'msg1_hit', 'best_corr', 'tbs', 'hex'});
end

function [jobs, cfgCell] = buildDecodeJobs(binFile, macLogCsv, prachDetCsv, targetPreambleIdx, targetSeq, ...
    hostToIqTimeBiasSec, allowWeakMsg1Fallback, forceAcceptOnlyHintTbs, maxMsg1CandidatesPerSeq, ...
    manualLikeMsg3Mode, msg3Nulrb, msg3RawFs, msg3DetFs, msg3Decim, msg3DuplexMode, msg3UserHints)

    macT = safeReadTable(macLogCsv);
    prachT = safeReadTable(prachDetCsv);

    colSeq = mustFindCol(macT, {'seq'});
    colPreamble = mustFindCol(macT, {'preamble_index', 'preamble_idx'});
    colRnti = mustFindCol(macT, {'rar_rnti_hex', 'tc_rnti', 'tc_rnti_hex'});
    colMsg3TargetFrame = mustFindCol(macT, {'msg3_target_frame'});
    colMsg3TargetSf = mustFindCol(macT, {'msg3_target_subframe'});
    colMsg3SchedFrame = findCol(macT, {'msg3_sched_frame'});
    colMsg3SchedSf = findCol(macT, {'msg3_sched_subframe'});
    colRbStart = mustFindCol(macT, {'msg3_rb_start'});
    colRbCount = findCol(macT, {'msg3_count', 'msg3_rb_count'});
    colTimingOffset = findCol(macT, {'timing_offset'});
    colMsg3HintTbsBits = findCol(macT, {'msg3_tbs_bits', 'msg3_tbsize_bits', 'tbs_bits', 'tbsize_bits'});
    colMsg3HintTbsBytes = findCol(macT, {'msg3_tbs_bytes', 'msg3_tbsize', 'tbsize', 'tb_size', 'tb_size_bytes'});
    colMsg3HintCs = findCol(macT, {'msg3_hint_cs', 'msg3_cs', 'cyclic_shift_2_for_drms', 'msg3_cyclic_shift_2_for_drms', 'cs'});
    colMsg3HintNCellId = findCol(macT, {'msg3_hint_ncellid', 'msg3_ncellid', 'ncellid', 'nid_cell', 'cellid', 'n_id_cell'});
    colMsg3HintCshiftBase = findCol(macT, {'msg3_hint_cshift_base', 'msg3_cshift_base', 'cshift_base', 'n_dmrs_1', 'cyclicshift', 'cyclic_shift'});
    colMsg3HintSeqGroup = findCol(macT, {'msg3_hint_seq_group', 'msg3_seq_group', 'seq_group', 'groupassignmentpusch', 'group_assignment_pusch'});
    colMsg1Frame = findCol(macT, {'msg1_frame'});
    colMsg1Sf = findCol(macT, {'msg1_subframe'});
    colMsg1Ts = mustFindCol(macT, {'msg1_timestamp'});
    colSuccess = findCol(macT, {'success_level'});

    seqVals = toDoubleVec(macT.(colSeq));
    preVals = round(toDoubleVec(macT.(colPreamble)));

    rowMask = true(height(macT), 1);
    if ~isempty(targetPreambleIdx)
        rowMask = rowMask & ismember(preVals, round(double(targetPreambleIdx(:))));
    end
    if ~isempty(targetSeq)
        rowMask = rowMask & (round(seqVals) == round(double(targetSeq(1))));
    end

    rows = find(rowMask);
    if isempty(rows)
        error('MAC CSV 中没有符合 targetPreambleIdx / targetSeq 的记录。');
    end

    expectedSec = nan(numel(rows), 1);
    expectedSecIq = nan(numel(rows), 1);
    for i = 1:numel(rows)
        expectedSec(i) = estimateMsg1RelativeSec(macLogCsv, macT{rows(i), colMsg1Ts});
        if isfinite(expectedSec(i))
            expectedSecIq(i) = expectedSec(i) + hostToIqTimeBiasSec;
        end
    end

    bridgePolicy = resolveBridgePolicy(manualLikeMsg3Mode);
    [rows, expectedSec, expectedSecIq] = sortMacRowsForBridge(rows, seqVals, expectedSec, expectedSecIq);

    prachTime = toDoubleVec(prachT.time_sec);
    prachPre = round(toDoubleVec(prachT.preamble_idx));
    prachHit = getOptionalColumnAsDouble(prachT, 'hit_score', nan(height(prachT),1));
    prachTiming = getOptionalColumnAsDouble(prachT, 'timing_score', nan(height(prachT),1));
    prachReliable = getOptionalColumnAsLogical(prachT, 'is_reliable_for_msg3', false(height(prachT),1));
    prachDetId = (1:height(prachT)).';

    [primaryIdxByLocal, primaryStatusByLocal, noteByLocal, candidateIdxByLocal, macOccByLocal, detOccByLocal, primaryReasonByLocal] = ...
        assignPrachCandidates(rows, preVals, expectedSecIq, prachPre, prachTime, prachHit, prachTiming, ...
            prachReliable, allowWeakMsg1Fallback, maxMsg1CandidatesPerSeq, bridgePolicy);

    jobRows = repmat(makeEmptyJobRow(), numel(rows), 1);
    cfgCell = cell(numel(rows), 1);

    for i = 1:numel(rows)
        r = rows(i);
        seq = round(seqVals(r));
        preamble = round(preVals(r));
        expSec = expectedSec(i);
        expSecIq = expectedSecIq(i);
        pickIdx = primaryIdxByLocal(i);
        matchStatus = primaryStatusByLocal(i);
        note = noteByLocal(i);
        candidateIdx = candidateIdxByLocal{i};

        jr = makeEmptyJobRow();
        jr.seq = seq;
        jr.preamble_idx = preamble;
        jr.preamble_occ_idx = macOccByLocal(i);
        jr.expected_msg1_sec = expSec;
        jr.expected_msg1_sec_iq = expSecIq;
        jr.tc_rnti_hex = string(normalizeHexText(macT{r, colRnti}));
        jr.msg3_frame = round(toDoubleScalar(macT{r, colMsg3TargetFrame}, NaN));
        jr.msg3_sf = round(toDoubleScalar(macT{r, colMsg3TargetSf}, NaN));
        if ~isfinite(jr.msg3_frame) || ~isfinite(jr.msg3_sf)
            error('Msg3 target_frame/target_subframe 无法提取。');
        end
        jr.msg3_rb_start = round(toDoubleScalar(macT{r, colRbStart}, 2));
        if isempty(colRbCount)
            jr.msg3_rb_count = 1;
        else
            jr.msg3_rb_count = max(1, round(toDoubleScalar(macT{r, colRbCount}, 1)));
        end
        if isempty(colTimingOffset)
            jr.timing_offset_cmd = 48;
        else
            jr.timing_offset_cmd = round(toDoubleScalar(macT{r, colTimingOffset}, 48));
        end
        jr.msg3_hint_tbs_first = resolveUserOrCsvHint(getStructFieldOrDefault(msg3UserHints, 'tbs_bits', NaN), ...
            resolveMsg3HintTbs(macT, r, colMsg3HintTbsBits, colMsg3HintTbsBytes, 144), 144, true);
        jr.msg3_hint_cs = resolveUserOrCsvHint(getStructFieldOrDefault(msg3UserHints, 'cs', NaN), ...
            toDoubleScalarIfPresent(macT, r, colMsg3HintCs, 0), 0, true);
        jr.msg3_hint_ncellid = resolveUserOrCsvHint(getStructFieldOrDefault(msg3UserHints, 'ncellid', NaN), ...
            toDoubleScalarIfPresent(macT, r, colMsg3HintNCellId, 0), 0, true);
        jr.msg3_hint_cshift_base = resolveUserOrCsvHint(getStructFieldOrDefault(msg3UserHints, 'cshift_base', NaN), ...
            toDoubleScalarIfPresent(macT, r, colMsg3HintCshiftBase, 0), 0, true);
        jr.msg3_hint_seq_group = resolveUserOrCsvHint(getStructFieldOrDefault(msg3UserHints, 'seq_group', NaN), ...
            toDoubleScalarIfPresent(macT, r, colMsg3HintSeqGroup, 0), 0, true);
        jr.success_level = string(getSuccessText(macT, r, colSuccess));
        jr.match_status = string(matchStatus);
        jr.match_note = string(note);
        jr.msg1_candidate_count = numel(candidateIdx);

        if isfinite(pickIdx)
            jr.picked_msg1_sec = prachTime(pickIdx);
            jr.time_err_sec = abs(jr.picked_msg1_sec - expSecIq);
            jr.msg1_hit_score = prachHit(pickIdx);
            jr.msg1_timing_score = prachTiming(pickIdx);
            jr.msg1_is_reliable = logical(prachReliable(pickIdx));
            jr.picked_msg1_occ_idx = detOccByLocal(i);
            jr.picked_det_id = prachDetId(pickIdx);
        end
        jr.bridge_policy_name = string(bridgePolicy);
        jr.bridge_reason_code = string(primaryReasonByLocal(i));

        if startsWith(string(matchStatus), "matched")
            msg1Frame = toRowNumber(macT, r, colMsg1Frame, NaN);
            msg1Sf = toRowNumber(macT, r, colMsg1Sf, NaN);
            targetMsg3Frame = jr.msg3_frame;
            targetMsg3Sf = jr.msg3_sf;
            schedMsg3Frame = toRowNumber(macT, r, colMsg3SchedFrame, NaN);
            schedMsg3Sf = toRowNumber(macT, r, colMsg3SchedSf, NaN);
            msg3DelayMs = inferMsg3DelayMs(msg1Frame, msg1Sf, targetMsg3Frame, targetMsg3Sf);
            jr.msg3_delay_ms = msg3DelayMs;
            rbCountSourceName = "";
            if ~isempty(colRbCount)
                rbCountSourceName = string(colRbCount);
            end
            cfgList = {};
            for kk = 1:numel(candidateIdx)
                candIdx = candidateIdx(kk);
                cfg = struct();
                cfg.binFile = binFile;
                cfg.preamble_idx = preamble;
                cfg.approx_prach_sec_csv = expSec;
                cfg.approx_prach_sec_iq = prachTime(candIdx);
                cfg.host_to_iq_time_bias_sec = hostToIqTimeBiasSec;
                cfg.tc_rnti_hex = char(jr.tc_rnti_hex);
                cfg.msg3_frame = targetMsg3Frame;
                cfg.msg3_sf = targetMsg3Sf;
                cfg.msg3_delay_ms = msg3DelayMs;
                cfg.msg3_rb_start = jr.msg3_rb_start;
                cfg.msg3_rb_count = jr.msg3_rb_count;
                cfg.msg3_nulrb = msg3Nulrb;
                cfg.msg3_rawFs = msg3RawFs;
                cfg.msg3_detFs = msg3DetFs;
                cfg.msg3_decim = msg3Decim;
                cfg.msg3_duplex_mode = string(msg3DuplexMode);
                cfg.timing_offset_cmd = jr.timing_offset_cmd;
                cfg.msg3_hint_rb_start = jr.msg3_rb_start;
                cfg.msg3_hint_cs = jr.msg3_hint_cs;
                cfg.msg3_hint_ncellid = jr.msg3_hint_ncellid;
                cfg.msg3_hint_cshift_base = jr.msg3_hint_cshift_base;
                cfg.msg3_hint_seq_group = jr.msg3_hint_seq_group;
                cfg.msg3_hint_tbs_first = jr.msg3_hint_tbs_first;
                cfg.msg3_accept_only_hint_tbs = logical(forceAcceptOnlyHintTbs);
                cfg.msg1_det_id = prachDetId(candIdx);
                cfg.msg1_det_occ_idx = findDetOccurrenceIndex(preamble, candIdx, prachPre, prachTime);
                cfg.msg1_candidate_rank = kk;
                cfg.manual_like_mode = logical(manualLikeMsg3Mode);
                cfg.bridge_policy_name = string(bridgePolicy);
                cfg.bridge_reason_code = string(primaryReasonByLocal(i));
                policyCtx = struct( ...
                    'bridgePolicy', string(bridgePolicy), ...
                    'msg1TimeSec', prachTime(candIdx), ...
                    'targetFrame', targetMsg3Frame, ...
                    'targetSf', targetMsg3Sf, ...
                    'schedFrame', schedMsg3Frame, ...
                    'schedSf', schedMsg3Sf, ...
                    'heuristicDelayMs', msg3DelayMs, ...
                    'csvRbCount', jr.msg3_rb_count, ...
                    'rbCountSourceName', rbCountSourceName, ...
                    'hostToIqTimeBiasSec', hostToIqTimeBiasSec);
                cfgVariants = buildMsg3BridgePolicyCfgs(cfg, policyCtx);
                cfgList = [cfgList; cfgVariants(:)]; %#ok<AGROW>
            end
            cfgCell{i} = cfgList;
        end

        jobRows(i,1) = jr;
    end

    jobs = struct2table(jobRows);
end

function [primaryIdxByLocal, primaryStatusByLocal, noteByLocal, candidateIdxByLocal, macOccByLocal, detOccByLocal, primaryReasonByLocal] = ...
    assignPrachCandidates(rows, preVals, expectedSecIq, prachPre, prachTime, prachHit, prachTiming, prachReliable, ...
    allowWeakMsg1Fallback, maxMsg1CandidatesPerSeq, bridgePolicy)

    n = numel(rows);
    primaryIdxByLocal = nan(n, 1);
    primaryStatusByLocal = repmat("no_prach_same_preamble", n, 1);
    noteByLocal = repmat("", n, 1);
    candidateIdxByLocal = repmat({[]}, n, 1);
    macOccByLocal = nan(n, 1);
    detOccByLocal = nan(n, 1);
    primaryReasonByLocal = repmat("", n, 1);

    localPreVals = round(preVals(rows));
    uniquePre = unique(localPreVals(~isnan(localPreVals))).';

    for preamble = uniquePre
        macLocal = find(localPreVals == preamble);
        detAll = find(isfinite(prachTime) & isfinite(prachPre) & (prachPre == preamble));
        if isempty(detAll)
            for ii = 1:numel(macLocal)
                macOccByLocal(macLocal(ii)) = ii;
                noteByLocal(macLocal(ii)) = "同 preamble 无任何 Msg1 检测";
                primaryReasonByLocal(macLocal(ii)) = "no_prach_same_preamble";
            end
            continue;
        end

        [~, detTimeOrd] = sort(prachTime(detAll), 'ascend');
        detAll = detAll(detTimeOrd);
        detReliable = detAll(prachReliable(detAll));
        detWeak = detAll(~prachReliable(detAll));

        if isManualCompatibleBridgePolicy(bridgePolicy)
            if allowWeakMsg1Fallback || isempty(detReliable)
                primaryQueue = detAll(:).';
            else
                primaryQueue = detReliable(:).';
            end
            primaryStatusQueue = repmat("matched_weak", 1, numel(primaryQueue));
            primaryStatusQueue(ismember(primaryQueue, detReliable)) = "matched_reliable";
            primaryReasonQueue = repmat("seq_occurrence_primary", 1, numel(primaryQueue));
        elseif ~isempty(detReliable)
            primaryQueue = detReliable(:).';
            primaryStatusQueue = repmat("matched_reliable", 1, numel(primaryQueue));
            primaryReasonQueue = repmat("reliable_primary", 1, numel(primaryQueue));
            if allowWeakMsg1Fallback && ~isempty(detWeak)
                primaryQueue = [primaryQueue, detWeak(:).'];
                primaryStatusQueue = [primaryStatusQueue, repmat("matched_weak", 1, numel(detWeak))];
                primaryReasonQueue = [primaryReasonQueue, repmat("weak_fallback", 1, numel(detWeak))];
            end
        elseif allowWeakMsg1Fallback
            primaryQueue = detWeak(:).';
            primaryStatusQueue = repmat("matched_weak", 1, numel(primaryQueue));
            primaryReasonQueue = repmat("weak_fallback", 1, numel(primaryQueue));
        else
            primaryQueue = [];
            primaryStatusQueue = strings(1,0);
            primaryReasonQueue = strings(1,0);
        end

        for occ = 1:numel(macLocal)
            localIdx = macLocal(occ);
            macOccByLocal(localIdx) = occ;

            if occ <= numel(primaryQueue)
                pickIdx = primaryQueue(occ);
                primaryIdxByLocal(localIdx) = pickIdx;
                primaryStatusByLocal(localIdx) = primaryStatusQueue(occ);
                detOccByLocal(localIdx) = find(detAll == pickIdx, 1, 'first');
                primaryReasonByLocal(localIdx) = primaryReasonQueue(occ);
                noteByLocal(localIdx) = sprintf('同 preamble 第%d次事件 -> 第%d个检测候选', occ, detOccByLocal(localIdx));
            elseif ~isempty(detAll) && ~isempty(detWeak) && ~allowWeakMsg1Fallback
                primaryStatusByLocal(localIdx) = "weak_only";
                primaryReasonByLocal(localIdx) = "weak_blocked";
                noteByLocal(localIdx) = "同 preamble 有检测，但仅存在弱候选且当前不允许回退";
            else
                primaryStatusByLocal(localIdx) = "no_prach_same_preamble";
                primaryReasonByLocal(localIdx) = "no_candidate_for_occurrence";
                noteByLocal(localIdx) = sprintf('同 preamble 仅检测到%d次，当前是第%d次事件', numel(primaryQueue), occ);
            end

            candidateIdxByLocal{localIdx} = buildCandidateOrder( ...
                detAll, detReliable, detWeak, occ, expectedSecIq(localIdx), prachTime, prachHit, prachTiming, ...
                allowWeakMsg1Fallback, maxMsg1CandidatesPerSeq, primaryIdxByLocal(localIdx), bridgePolicy);
        end
    end
end

function candIdx = buildCandidateOrder(detAll, detReliable, detWeak, macOcc, expSecIq, prachTime, prachHit, prachTiming, ...
    allowWeakMsg1Fallback, maxMsg1CandidatesPerSeq, primaryIdx, bridgePolicy)

    if isManualCompatibleBridgePolicy(bridgePolicy)
        if allowWeakMsg1Fallback || isempty(detReliable)
            candPool = detAll(:);
        else
            candPool = detReliable(:);
        end
    elseif ~isempty(detReliable)
        candPool = detReliable(:);
        if allowWeakMsg1Fallback
            candPool = [candPool; detWeak(:)];
        end
    elseif allowWeakMsg1Fallback
        candPool = detAll(:);
    else
        candIdx = [];
        return;
    end

    if isempty(candPool)
        candIdx = [];
        return;
    end

    detOcc = nan(size(candPool));
    for ii = 1:numel(candPool)
        detOcc(ii) = find(detAll == candPool(ii), 1, 'first');
    end
    occDist = abs(detOcc - macOcc);
    if isfinite(expSecIq)
        timeErr = abs(prachTime(candPool) - expSecIq);
    else
        timeErr = inf(size(candPool));
    end
    reliablePenalty = ~ismember(candPool, detReliable);
    if isManualCompatibleBridgePolicy(bridgePolicy)
        sortKey = [occDist(:), timeErr(:), -prachHit(candPool), -prachTiming(candPool), prachTime(candPool), reliablePenalty(:)];
        [~, ord] = sortrows(sortKey, [1 2 3 4 5 6]);
    else
        sortKey = [reliablePenalty(:), occDist(:), timeErr(:), -prachHit(candPool), -prachTiming(candPool), prachTime(candPool)];
        [~, ord] = sortrows(sortKey, [1 2 3 4 5 6]);
    end
    candIdx = candPool(ord).';

    if isfinite(primaryIdx)
        candIdx = [primaryIdx, candIdx(candIdx ~= primaryIdx)];
    end
    candIdx = unique(candIdx, 'stable');
    candIdx = candIdx(1:min(numel(candIdx), maxMsg1CandidatesPerSeq));
end

function occIdx = findDetOccurrenceIndex(preamble, detIdx, prachPre, prachTime)
    occIdx = NaN;
    detAll = find(isfinite(prachTime) & isfinite(prachPre) & (prachPre == preamble));
    if isempty(detAll)
        return;
    end
    [~, ord] = sort(prachTime(detAll), 'ascend');
    detAll = detAll(ord);
    occIdx = find(detAll == detIdx, 1, 'first');
end

function cfgList = buildMsg3BridgePolicyCfgs(baseCfg, policyCtx)
    if strcmpi(char(policyCtx.bridgePolicy), 'manual_like_forced')
        cfg = baseCfg;
        cfg.approx_prach_sec_csv = policyCtx.msg1TimeSec;
        cfg.approx_prach_sec_iq = NaN;
        cfg.host_to_iq_time_bias_sec = 0;
        cfg.msg3_delay_ms = policyCtx.heuristicDelayMs;
        cfg.msg3_rb_count = policyCtx.csvRbCount;
        cfg.interface_variant = "manual_like";
        cfg.bridge_policy_name = "manual_like_forced";
        cfg.bridge_reason_code = "manual_like_forced";
        cfgList = {cfg};
        return;
    end

    cfgList = {};

    baseManualCfg = applyMsg3BridgeSettings(baseCfg, policyCtx.msg1TimeSec, policyCtx.targetFrame, policyCtx.targetSf, policyCtx.heuristicDelayMs, policyCtx.csvRbCount, 0);
    baseManualCfg.interface_variant = "manual_baseline";
    baseManualCfg.bridge_policy_name = "manual_compatible_baseline";
    baseManualCfg.bridge_reason_code = "seq_occurrence_primary";
    cfgList{end+1,1} = baseManualCfg;

    heuristicCfg = applyMsg3BridgeSettings(baseCfg, policyCtx.msg1TimeSec, policyCtx.targetFrame, policyCtx.targetSf, ...
        policyCtx.heuristicDelayMs, policyCtx.csvRbCount, policyCtx.hostToIqTimeBiasSec);
    heuristicCfg.approx_prach_sec_csv = baseCfg.approx_prach_sec_csv;
    heuristicCfg.interface_variant = "heuristic";
    heuristicCfg.bridge_policy_name = "heuristic_fallback";
    heuristicCfg.bridge_reason_code = "heuristic_fallback";
    cfgList = [cfgList; buildMsg3InterfaceVariantCfgs(heuristicCfg, policyCtx.rbCountSourceName, false)];

    cfgList = dedupeInterfaceCfgs(cfgList);
end

function cfg = applyMsg3BridgeSettings(cfg, msg1TimeSec, msg3Frame, msg3Sf, msg3DelayMs, msg3RbCount, hostBiasSec)
    cfg.approx_prach_sec_csv = msg1TimeSec;
    cfg.approx_prach_sec_iq = msg1TimeSec;
    cfg.host_to_iq_time_bias_sec = hostBiasSec;
    cfg.msg3_frame = msg3Frame;
    cfg.msg3_sf = msg3Sf;
    cfg.msg3_delay_ms = msg3DelayMs;
    cfg.msg3_rb_count = msg3RbCount;
end

function cfgList = buildMsg3InterfaceVariantCfgs(baseCfg, rbCountSourceName, useSchedLabel)
    cfgList = {baseCfg};

    addRb1Variant = strcmpi(char(rbCountSourceName), 'msg3_count') && baseCfg.msg3_rb_count ~= 1;
    addDelay11Variant = baseCfg.msg3_delay_ms ~= 11;

    if addRb1Variant || addDelay11Variant
        cfg = baseCfg;
        if addRb1Variant
            cfg.msg3_rb_count = 1;
        end
        if addDelay11Variant
            cfg.msg3_delay_ms = 11;
        end
        cfg.interface_variant = makeInterfaceVariantLabel(baseCfg.interface_variant, addDelay11Variant, addRb1Variant, useSchedLabel);
        cfgList{end+1,1} = cfg;
    end
end

function label = makeInterfaceVariantLabel(baseLabel, useDelay11, useRb1, useSched)
    parts = strings(0,1);
    if strlength(string(baseLabel)) > 0
        parts(end+1,1) = string(baseLabel);
    end
    if useSched
        parts(end+1,1) = "sched";
    end
    if useDelay11
        parts(end+1,1) = "delay11";
    end
    if useRb1
        parts(end+1,1) = "rb1";
    end
    label = strjoin(parts, "_");
end

function out = dedupeInterfaceCfgs(cfgList)
    out = {};
    seen = strings(0,1);
    for i = 1:numel(cfgList)
        cfg = cfgList{i};
        key = sprintf('%d|%d|%d|%d|%g', cfg.msg3_frame, cfg.msg3_sf, cfg.msg3_delay_ms, cfg.msg3_rb_count, cfgEffectiveMsg1Sec(cfg));
        if any(seen == string(key))
            continue;
        end
        seen(end+1,1) = string(key); %#ok<AGROW>
        out{end+1,1} = cfg; %#ok<AGROW>
    end
end

function policy = resolveBridgePolicy(manualLikeMsg3Mode)
    if logical(manualLikeMsg3Mode)
        policy = "manual_like_forced";
    else
        policy = "manual_compatible_baseline";
    end
end

function tf = isManualCompatibleBridgePolicy(policy)
    tf = any(strcmpi(char(string(policy)), {'manual_compatible_baseline', 'manual_like_forced'}));
end

function [rows, expectedSec, expectedSecIq] = sortMacRowsForBridge(rows, seqVals, expectedSec, expectedSecIq)
    if isempty(rows)
        return;
    end
    seqKey = seqVals(rows);
    seqMissing = ~isfinite(seqKey);
    seqKey(seqMissing) = inf;

    expKey = expectedSecIq(:);
    expMissing = ~isfinite(expKey);
    expKey(expMissing) = inf;

    rowKey = rows(:);
    sortKey = [seqMissing(:), seqKey(:), expMissing(:), expKey(:), rowKey(:)];
    [~, ord] = sortrows(sortKey, [1 2 3 4 5]);
    rows = rows(ord);
    expectedSec = expectedSec(ord);
    expectedSecIq = expectedSecIq(ord);
end

function T = safeReadTable(csvPath)
    [~, name, ~] = fileparts(csvPath);
    if contains(lower(string(name)), "msg1_chunk_realign") || contains(lower(string(name)), "auto_msg3_")
        try
            T = readtable(csvPath, 'VariableNamingRule', 'preserve');
            return;
        catch
        end
    end

    try
        T = readLooseCsvTable(csvPath);
    catch
        try
            T = readtable(csvPath, 'VariableNamingRule', 'preserve');
        catch
            T = readtable(csvPath);
        end
    end
end

function suggestBiasIfPossible(jobs, currentBias)
    valid = isfinite(jobs.picked_msg1_sec) & isfinite(jobs.expected_msg1_sec);
    if ~any(valid)
        return;
    end
    biasCand = jobs.picked_msg1_sec(valid) - jobs.expected_msg1_sec(valid);
    biasCand = sort(biasCand(:));
    if isempty(biasCand)
        return;
    end
    medBias = median(biasCand);
    fprintf('[AUTO] 当前没有任务进入 Msg3。根据同 preamble 最近匹配，建议尝试 hostToIqTimeBiasSec ≈ %+0.6f s', medBias);
    if isfinite(currentBias)
        fprintf(' (当前=%+0.6f s, 差值=%+0.6f s)', currentBias, medBias - currentBias);
    end
    fprintf('\n');
end

function col = mustFindCol(T, candidates)
    col = findCol(T, candidates);
    if isempty(col)
        error('缺少必要列: %s', strjoin(candidates, ','));
    end
end

function col = findCol(T, candidates)
    col = '';
    names = T.Properties.VariableNames;
    namesLower = lower(string(names));
    for i = 1:numel(candidates)
        key = lower(string(candidates{i}));
        idx = find(namesLower == key, 1, 'first');
        if ~isempty(idx)
            col = names{idx};
            return;
        end
    end
end

function v = toDoubleVec(x)
    if isnumeric(x) || islogical(x)
        v = double(x);
        return;
    end
    sx = string(x);
    sx = strrep(sx, '''', '');
    sx = strtrim(sx);
    v = str2double(sx);
end

function out = toDoubleScalar(x, defaultVal)
    v = toDoubleVec(x);
    if isempty(v) || ~isfinite(v(1))
        out = defaultVal;
    else
        out = double(v(1));
    end
end

function out = toRowNumber(T, row, col, defaultVal)
    if isempty(col)
        out = defaultVal;
        return;
    end
    out = toDoubleScalar(T{row, col}, defaultVal);
end

function val = pickMsg3Field(T, row, colPrimary, colFallback)
    val = toRowNumber(T, row, colPrimary, NaN);
    if ~isfinite(val)
        val = toRowNumber(T, row, colFallback, NaN);
    end
    if ~isfinite(val)
        error('无法从 MAC CSV 提取 Msg3 frame/subframe。');
    end
    val = round(val);
end

function txt = normalizeHexText(x)
    txt = upper(strtrim(char(string(x))));
    txt = strrep(txt, '''', '');
    txt = strrep(txt, '0X', '');
    if isempty(txt)
        error('CSV里的 RNTI 为空。');
    end
end

function out = inferMsg3DelayMs(msg1Frame, msg1Sf, msg3Frame, msg3Sf)
    if ~all(isfinite([msg1Frame, msg1Sf, msg3Frame, msg3Sf]))
        out = 11;
        return;
    end
    out = round((msg3Frame - msg1Frame) * 10 + (msg3Sf - msg1Sf));
    if out <= 0 || out > 100
        out = 11;
    end
end

function sec = estimateMsg1RelativeSec(macLogCsvPath, msg1TsRaw)
    startSec = parseStartSecFromFilename(macLogCsvPath);
    msg1Sec = parseHmsSec(msg1TsRaw);
    if ~isfinite(startSec) || ~isfinite(msg1Sec)
        sec = NaN;
        return;
    end
    sec = msg1Sec - startSec;
    if sec < 0
        sec = sec + 24 * 3600;
    end
end

function sec = parseStartSecFromFilename(pathIn)
    [~, name, ~] = fileparts(pathIn);
    tok = regexp(name, '_(\d{6})_(\d{6})$', 'tokens', 'once');
    if isempty(tok)
        sec = NaN;
        return;
    end
    hhmmss = tok{1};
    micros = tok{2};
    hh = str2double(hhmmss(1:2));
    mm = str2double(hhmmss(3:4));
    ss = str2double(hhmmss(5:6));
    us = str2double(micros);
    sec = hh * 3600 + mm * 60 + ss + us * 1e-6;
end

function sec = parseHmsSec(x)
    txt = strtrim(char(string(x)));
    txt = strrep(txt, '''', '');
    tok = regexp(txt, '^(\d{2}):(\d{2}):(\d{2})', 'tokens', 'once');
    if isempty(tok)
        sec = NaN;
        return;
    end
    hh = str2double(tok{1});
    mm = str2double(tok{2});
    ss = str2double(tok{3});
    frac = 0;
    dotPos = strfind(txt, '.');
    if ~isempty(dotPos)
        fracTxt = extractAfter(string(txt), dotPos(1));
        fracTxt = regexprep(fracTxt, '[^0-9].*$', '');
        if strlength(fracTxt) > 0
            frac = str2double("0." + fracTxt);
        end
    end
    sec = hh * 3600 + mm * 60 + ss + frac;
end

function txt = getSuccessText(T, row, col)
    if isempty(col)
        txt = "";
    else
        txt = string(T{row, col});
    end
end

function v = getOptionalColumnAsDouble(T, colName, defaultVal)
    col = findCol(T, {colName});
    if isempty(col)
        v = defaultVal;
    else
        v = toDoubleVec(T.(col));
        bad = ~isfinite(v);
        if any(bad)
            if isscalar(defaultVal)
                v(bad) = defaultVal;
            else
                v(bad) = defaultVal(bad);
            end
        end
    end
end

function v = getOptionalColumnAsLogical(T, colName, defaultVal)
    col = findCol(T, {colName});
    if isempty(col)
        v = logical(defaultVal);
        return;
    end
    raw = T.(col);
    if islogical(raw)
        v = raw;
    else
        vv = toDoubleVec(raw);
        v = false(size(vv));
        v(isfinite(vv)) = vv(isfinite(vv)) ~= 0;
    end
end

function row = makeEmptyJobRow()
    row = struct( ...
        'seq', NaN, ...
        'preamble_idx', NaN, ...
        'preamble_occ_idx', NaN, ...
        'expected_msg1_sec', NaN, ...
        'expected_msg1_sec_iq', NaN, ...
        'picked_msg1_sec', NaN, ...
        'picked_msg1_occ_idx', NaN, ...
        'picked_det_id', NaN, ...
        'msg1_candidate_count', NaN, ...
        'time_err_sec', NaN, ...
        'msg1_hit_score', NaN, ...
        'msg1_timing_score', NaN, ...
        'msg1_is_reliable', false, ...
        'match_status', "", ...
        'match_note', "", ...
        'bridge_policy_name', "", ...
        'bridge_reason_code', "", ...
        'success_level', "", ...
        'tc_rnti_hex', "", ...
        'msg3_frame', NaN, ...
        'msg3_sf', NaN, ...
        'msg3_delay_ms', NaN, ...
        'msg3_rb_start', NaN, ...
        'msg3_rb_count', NaN, ...
        'msg3_hint_tbs_first', NaN, ...
        'msg3_hint_cs', NaN, ...
        'msg3_hint_ncellid', NaN, ...
        'msg3_hint_cshift_base', NaN, ...
        'msg3_hint_seq_group', NaN, ...
        'timing_offset_cmd', NaN);
end

function row = makeEmptySummaryRow()
    row = struct( ...
        'seq', NaN, ...
        'preamble_idx', NaN, ...
        'preamble_occ_idx', NaN, ...
        'expected_msg1_sec', NaN, ...
        'expected_msg1_sec_iq', NaN, ...
        'picked_msg1_sec', NaN, ...
        'picked_msg1_occ_idx', NaN, ...
        'picked_det_id', NaN, ...
        'msg1_candidate_count', NaN, ...
        'selected_candidate_rank', NaN, ...
        'selected_policy_name', "", ...
        'selected_reason_code', "", ...
        'selected_interface_variant', "", ...
        'time_err_sec', NaN, ...
        'msg1_hit_score', NaN, ...
        'msg1_timing_score', NaN, ...
        'msg1_is_reliable', false, ...
        'match_status', "", ...
        'success_level', "", ...
        'tc_rnti_hex', "", ...
        'msg3_frame', NaN, ...
        'msg3_sf', NaN, ...
        'msg3_delay_ms', NaN, ...
        'msg3_rb_start', NaN, ...
        'msg3_rb_count', NaN, ...
        'msg3_hint_tbs_first', NaN, ...
        'msg3_hint_cs', NaN, ...
        'msg3_hint_ncellid', NaN, ...
        'msg3_hint_cshift_base', NaN, ...
        'msg3_hint_seq_group', NaN, ...
        'msg3_log_path', "", ...
        'msg3_result_mat_path', "", ...
        'decode_ok', false, ...
        'decode_status', "", ...
        'decoded_hex', "", ...
        'best_corr', NaN, ...
        'best_delta', NaN, ...
        'best_decode_delta', NaN, ...
        'best_decode_rv', NaN, ...
        'best_decode_tbs', NaN, ...
        'best_decode_shortened', NaN, ...
        'best_decode_ncellid', NaN, ...
        'best_decode_rb_start', NaN, ...
        'best_decode_rb_count', NaN, ...
        'best_decode_cs', NaN, ...
        'best_decode_cshift_base', NaN, ...
        'best_decode_noise', NaN, ...
        'best_decode_phy_hop', "", ...
        'error_message', "");
end
