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
binFile = 'E:\0326\3\3-0326-oai-uL-2565M-20db-1-1_20260326_151059_648459.bin';
macLogCsv = 'E:\0326\3\20db-1-1_20260326_151059_648459.csv';
outputDir = 'E:\0326\.omx\tmp\verify-seq11-root';

% 可选：只跑指定 preamble / seq。留空([])表示按照 MAC CSV 里的所有事件自动跑。
targetPreambleIdx = 38;
targetSeq = 11;

% 可选：若已有人跑过 Msg1 检测，可直接复用现成 CSV，跳过第一阶段。
reuseExistingMsg1Csv = true;
existingMsg1Csv = 'E:\0326\3\03-0326-oai-uL-2565M-20db-1-1_20260326_151059_648459-msg1.csv';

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

% 只解前 N 条匹配任务。inf=全部。
maxJobsToDecode = 1;

% 输出文件名
msg1OutputCsvName = '';
jobsCsvName = 'auto_msg3_jobs.csv';
summaryCsvName = 'auto_msg3_summary.csv';
msg1LogName = 'msg1_detect.log';
msg3MasterLogName = 'msg3_all.log';
msg3LogDirName = 'msg3_logs';
msg3ResultDirName = 'msg3_results';

% === Msg1阶段只暴露这些“必要基础参数” ===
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

% 这几个是比较高层、稳定的Msg1控制旋钮；更深的超参仍留在原脚本手调
msg1SpeedPreset = 'balanced';          % balanced | fast | ultra
msg1BlindSearchProtection = 'light';   % off | light | strong
msg1MinReliableHitScoreForMsg3 = 0.12;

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
msg1LogName = applyRunPrefixIfNeeded(msg1LogName, runPrefix);
msg3MasterLogName = applyRunPrefixIfNeeded(msg3MasterLogName, runPrefix);
msg3LogDirName = applyRunPrefixIfNeeded(msg3LogDirName, runPrefix);
msg3ResultDirName = applyRunPrefixIfNeeded(msg3ResultDirName, runPrefix);

if ~exist(outputDir, 'dir')
    mkdir(outputDir);
end

msg1OutputCsv = resolveMsg1CsvPath(reuseExistingMsg1Csv, existingMsg1Csv, outputDir, msg1OutputCsvName);
jobsCsv = fullfile(outputDir, jobsCsvName);
summaryCsv = fullfile(outputDir, summaryCsvName);
msg1LogPath = fullfile(outputDir, msg1LogName);
msg3MasterLogPath = fullfile(outputDir, msg3MasterLogName);
msg3LogDir = fullfile(outputDir, msg3LogDirName);
msg3ResultDir = fullfile(outputDir, msg3ResultDirName);

if ~exist(msg3LogDir, 'dir')
    mkdir(msg3LogDir);
end
if ~exist(msg3ResultDir, 'dir')
    mkdir(msg3ResultDir);
end

msg1Script = fullfile(scriptDir, 'PRACH_msg1_chunk_realign_opt.m');
msg3Script = fullfile(scriptDir, 'Auto_Decode_Msg3.m');

printStatus('================ 全自动 Msg1->Msg3 流水线 ================');
printStatus('entry     : Run_Full_Auto_Msg1_Msg3.m');
printStatus('pipeline  : Msg1(PRACH_msg1_chunk_realign_opt.m) -> Msg3(Auto_Decode_Msg3.m)');
printStatus(sprintf('binFile   : %s', binFile));
printStatus(sprintf('macLogCsv : %s', macLogCsv));
printStatus(sprintf('outputDir : %s', outputDir));
printStatus(sprintf('bias      : %+0.6f s', hostToIqTimeBiasSec));
printStatus(sprintf('logs      : %s', msg3LogDir));
printStatus(sprintf('results   : %s', msg3ResultDir));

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
    printStatus(sprintf('[AUTO] Msg1 日志: %s', msg1LogPath));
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

    runMsg1Detector(msg1Cfg, msg1Script, msg1LogPath, quietMsg1Console);
    if ~isfile(msg1OutputCsv)
        error('Msg1检测完成后未发现输出CSV: %s', msg1OutputCsv);
    end
    if quietMsg1Console
        printStatus(sprintf('[AUTO] Msg1 详细日志已写出: %s', msg1LogPath));
    end
end

%% =========================
% 4) Stage-B: 用 MAC CSV 合并/筛选 Msg1 候选
% =========================
printStatus(' ');
printStatus('[STEP2/3] 合并 Msg1 检测结果 与 MAC 先验');
[jobs, cfgCell] = buildDecodeJobs( ...
    binFile, macLogCsv, msg1OutputCsv, targetPreambleIdx, targetSeq, ...
    hostToIqTimeBiasSec, allowWeakMsg1Fallback, forceAcceptOnlyHintTbs, maxMsg1CandidatesPerSeq, manualLikeMsg3Mode);

writetable(jobs, jobsCsv);
printStatus(sprintf('[AUTO] 已写出解码任务表: %s', jobsCsv));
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
writeTextFile(msg3MasterLogPath, sprintf('[START] Msg3 batch decode\nbin=%s\nmac=%s\njobs=%s\nsummary=%s\n\n', ...
    binFile, macLogCsv, jobsCsv, summaryCsv));
printStatus(sprintf('[AUTO] 总日志: %s', msg3MasterLogPath));
for ii = 1:numel(runIndices)
    rowIdx = runIndices(ii);
    cfg = cfgCell{rowIdx};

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
        logPaths = strings(numel(cfgList), 1);
        matPaths = strings(numel(cfgList), 1);
        successIdx = NaN;
        chosenIdx = 1;

        for candIdx = 1:numel(cfgList)
            candCfg = cfgList{candIdx};
            logTag = sprintf('seq_%04d_pre_%02d_cand%02d', jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), candIdx);
            msg3LogPath = fullfile(msg3LogDir, [logTag '.log']);
            msg3ResultMatPath = fullfile(msg3ResultDir, [logTag '.mat']);
            logPaths(candIdx) = string(msg3LogPath);
            matPaths(candIdx) = string(msg3ResultMatPath);
            effectiveMsg1Sec = cfgEffectiveMsg1Sec(candCfg);

            printStatus(sprintf('  try : cand=%d/%d msg1=%.6fs det_id=%d det_occ=%d log=%s', ...
                candIdx, numel(cfgList), effectiveMsg1Sec, candCfg.msg1_det_id, candCfg.msg1_det_occ_idx, msg3LogPath));
            printStatus(sprintf('        policy=%s reason=%s variant=%s msg3=(%d,%d) delay=%d rb=(%d,%d)', ...
                string(candCfg.bridge_policy_name), string(candCfg.bridge_reason_code), ...
                string(candCfg.interface_variant), candCfg.msg3_frame, candCfg.msg3_sf, candCfg.msg3_delay_ms, ...
                candCfg.msg3_rb_start, candCfg.msg3_rb_count));
            appendTextFile(msg3MasterLogPath, sprintf( ...
                '\n============================================================\n[SEQ=%d PRE=%d CAND=%d/%d]\npolicy=%s\nreason=%s\nvariant=%s\nmsg1=%.6fs det_id=%d det_occ=%d rnti=0x%s msg3=(%d,%d) delay=%d rb=(%d,%d)\nlog=%s\n', ...
                jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), candIdx, numel(cfgList), char(string(candCfg.bridge_policy_name)), ...
                char(string(candCfg.bridge_reason_code)), char(string(candCfg.interface_variant)), ...
                effectiveMsg1Sec, candCfg.msg1_det_id, candCfg.msg1_det_occ_idx, char(string(candCfg.tc_rnti_hex)), ...
                candCfg.msg3_frame, candCfg.msg3_sf, candCfg.msg3_delay_ms, candCfg.msg3_rb_start, candCfg.msg3_rb_count, msg3LogPath));

            dec = runMsg3Decoder(candCfg, msg3Script, msg3LogPath, msg3ResultMatPath, quietMsg3Console);
            decAttempts{candIdx} = dec;
            if isfield(dec, 'captured_console')
                appendTextFile(msg3MasterLogPath, dec.captured_console);
            end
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

        sumRow.msg3_log_path = logPaths(chosenIdx);
        sumRow.msg3_result_mat_path = matPaths(chosenIdx);
        sumRow.selected_candidate_rank = chosenIdx;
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
            printStatus(sprintf('  saved: log=%s', logPaths(chosenIdx)));
            printStatus(sprintf('  saved: mat=%s', matPaths(chosenIdx)));
        else
            printStatus(sprintf('[AUTO][FAIL] seq=%d preamble=%d bestCand=%d bestCorr=%.4f bestDelta=%+d', ...
                jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), chosenIdx, dec.best_corr, dec.best_delta));
            printStatus(sprintf('  hex  : %s', shortHexForPrint(string(dec.decoded_hex))));
            printStatus(sprintf('  saved: log=%s', logPaths(chosenIdx)));
            printStatus(sprintf('  saved: mat=%s', matPaths(chosenIdx)));
        end
    catch ME
        sumRow.decode_ok = false;
        sumRow.decode_status = "decoder_error";
        sumRow.error_message = string(ME.message);
        printStatus(sprintf('[AUTO][ERR] seq=%d preamble=%d err=%s', ...
            jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), ME.message));
        appendTextFile(msg3MasterLogPath, sprintf('\n[ERROR] seq=%d preamble=%d err=%s\n', ...
            jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), ME.message));
    end

    summaryRows(end+1,1) = sumRow; %#ok<SAGROW>
    writetable(struct2table(summaryRows), summaryCsv);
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
        writeTextFile(logPath, sprintf('[START] Msg1 detect\nscript=%s\nbin=%s\noutputCsv=%s\nmacLogCsv=%s\n', ...
            scriptPath, cfg.binFile, cfg.outputCsv, cfg.macLogCsv));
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
        writeTextFile(logPath, sprintf('[START] Msg3 decode\nscript=%s\nbin=%s\npreamble=%d\nrnti=%s\npolicy=%s\nreason=%s\nvariant=%s\nmsg3=(%d,%d)\ndelay=%d\nrb=(%d,%d)\n', ...
            scriptPath, cfg.binFile, cfg.preamble_idx, string(cfg.tc_rnti_hex), policyText, reasonText, variantText, cfg.msg3_frame, cfg.msg3_sf, cfg.msg3_delay_ms, cfg.msg3_rb_start, cfg.msg3_rb_count));
        [captured, dec] = runWithHeartbeatResult(@() executeMsg3Script(scriptPath, cfg), ...
            '[STEP3/3] Msg3 still running', logPath, 15);
        appendTextFile(logPath, captured);
    else
        dec = executeMsg3Script(scriptPath, cfg);
        captured = "";
    end
    dec.msg3_log_path = string(logPath);
    dec.captured_console = string(captured);
    save(resultMatPath, 'dec');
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
    heartbeat = timer( ...
        'ExecutionMode', 'fixedSpacing', ...
        'Period', periodSec, ...
        'BusyMode', 'drop', ...
        'TimerFcn', @(~,~) heartbeatTick(label, logPath, toc(t0)));
    cleaner = onCleanup(@() stopDeleteTimer(heartbeat));
    start(heartbeat);
    captured = evalc('runFn();');
    heartbeatTick([label ' done'], logPath, toc(t0));
end

function [captured, result] = runWithHeartbeatResult(runFn, label, logPath, periodSec)
    t0 = tic;
    result = [];
    heartbeat = timer( ...
        'ExecutionMode', 'fixedSpacing', ...
        'Period', periodSec, ...
        'BusyMode', 'drop', ...
        'TimerFcn', @(~,~) heartbeatTick(label, logPath, toc(t0)));
    cleaner = onCleanup(@() stopDeleteTimer(heartbeat));
    start(heartbeat);
    captured = evalc('result = runFn();');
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
    hostToIqTimeBiasSec, allowWeakMsg1Fallback, forceAcceptOnlyHintTbs, maxMsg1CandidatesPerSeq, manualLikeMsg3Mode)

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
                cfg.timing_offset_cmd = jr.timing_offset_cmd;
                cfg.msg3_hint_rb_start = jr.msg3_rb_start;
                cfg.msg3_hint_cs = 0;
                cfg.msg3_hint_ncellid = 0;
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
        cfg.msg3_delay_ms = 11;
        cfg.msg3_rb_count = 1;
        cfg.interface_variant = "manual_like";
        cfg.bridge_policy_name = "manual_like_forced";
        cfg.bridge_reason_code = "manual_like_forced";
        cfgList = {cfg};
        return;
    end

    cfgList = {};

    baseManualCfg = applyMsg3BridgeSettings(baseCfg, policyCtx.msg1TimeSec, policyCtx.targetFrame, policyCtx.targetSf, 11, 1, 0);
    baseManualCfg.interface_variant = "manual_baseline";
    baseManualCfg.bridge_policy_name = "manual_compatible_baseline";
    baseManualCfg.bridge_reason_code = "seq_occurrence_primary";
    cfgList{end+1,1} = baseManualCfg;

    if all(isfinite([policyCtx.schedFrame, policyCtx.schedSf]))
        schedManualCfg = applyMsg3BridgeSettings(baseCfg, policyCtx.msg1TimeSec, policyCtx.schedFrame, policyCtx.schedSf, 11, 1, 0);
        schedManualCfg.interface_variant = makeInterfaceVariantLabel("manual_baseline", false, false, true);
        schedManualCfg.bridge_policy_name = "manual_compatible_baseline";
        schedManualCfg.bridge_reason_code = "sched_frame_sf";
        cfgList{end+1,1} = schedManualCfg;
    end

    heuristicCfg = applyMsg3BridgeSettings(baseCfg, policyCtx.msg1TimeSec, policyCtx.targetFrame, policyCtx.targetSf, ...
        policyCtx.heuristicDelayMs, policyCtx.csvRbCount, policyCtx.hostToIqTimeBiasSec);
    heuristicCfg.approx_prach_sec_csv = baseCfg.approx_prach_sec_csv;
    heuristicCfg.interface_variant = "heuristic";
    heuristicCfg.bridge_policy_name = "heuristic_fallback";
    heuristicCfg.bridge_reason_code = "heuristic_fallback";
    cfgList = [cfgList; buildMsg3InterfaceVariantCfgs(heuristicCfg, policyCtx.rbCountSourceName, false)];

    if all(isfinite([policyCtx.schedFrame, policyCtx.schedSf]))
        heuristicSchedCfg = applyMsg3BridgeSettings(baseCfg, policyCtx.msg1TimeSec, policyCtx.schedFrame, policyCtx.schedSf, ...
            policyCtx.heuristicDelayMs, policyCtx.csvRbCount, policyCtx.hostToIqTimeBiasSec);
        heuristicSchedCfg.approx_prach_sec_csv = baseCfg.approx_prach_sec_csv;
        heuristicSchedCfg.interface_variant = makeInterfaceVariantLabel("heuristic", false, false, true);
        heuristicSchedCfg.bridge_policy_name = "heuristic_fallback";
        heuristicSchedCfg.bridge_reason_code = "sched_heuristic_fallback";
        cfgList = [cfgList; buildMsg3InterfaceVariantCfgs(heuristicSchedCfg, policyCtx.rbCountSourceName, true)];
    end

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
        key = sprintf('%s|%d|%d|%d|%d|%g', char(string(cfg.bridge_policy_name)), cfg.msg3_frame, cfg.msg3_sf, cfg.msg3_delay_ms, cfg.msg3_rb_count, cfgEffectiveMsg1Sec(cfg));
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
        'msg3_rb_start', NaN, ...
        'msg3_rb_count', NaN, ...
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
        'msg3_rb_start', NaN, ...
        'msg3_rb_count', NaN, ...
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
