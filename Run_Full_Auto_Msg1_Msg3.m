% Run_Full_Auto_Msg1_Msg3.m
% 唯一推荐入口：
%   直接运行本脚本
% 执行链：
%   Run_Full_Auto_Msg1_Msg3.m
%     -> PRACH_msg1_detect_for_msg3.m
%     -> decodeMsg3ManualConfig (函数式 Msg3 解码器)
% 一键流水线：
%   1) 先跑 PRACH_msg1_detect_for_msg3.m 生成 Msg1 检测结果
%   2) 用 MAC CSV 先验(seq / preamble / msg3资源 / timing_offset) 与 Msg1 结果做匹配
%   3) 逐条调用 decodeMsg3ManualConfig 批量解码 Msg3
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
    addpath(fullfile(scriptDir, 'msg1'));
    addpath(fullfile(scriptDir, 'msg3'));
    addpath(fullfile(scriptDir, 'msg5'));
    addpath(fullfile(scriptDir, 'utils'));
    addpath(fullfile(scriptDir, 'diag'));
end

%% ===================== USER CONFIG =====================

% ---- [A] Files ----
% Path to the float32 IQ binary capture (8 bytes/sample, interleaved I/Q).
% Leave macLogCsv='' to auto-detect a single CSV next to the .bin, or
% to trigger the template-writer when no MAC CSV is found.
% Leave outputDir='' to write all outputs next to the .bin.
% binFile = 'E:\卫星检查\0430\1\1-0430-UL-829.2M-20M-30.72-10db-1-1_20260430_151643_007720.bin';
% binFile = 'E:\0326\3\3-0326-oai-uL-2565M-20db-1-1_20260326_151059_648459.bin';
binFile    = 'E:\0326\4\4-0326-oai-uL-2565M-20db-1-1_20260326_151304_029050.bin';
macLogCsv  = '';   % '' = auto-detect / trigger template writer
outputDir  = '';   % '' = same folder as binFile

% ---- [B] Radio / sampling (must match the capture) ----
% rawFs: actual ADC sample rate of the .bin file.
% detFs: rate used for PRACH detection (set equal to rawFs when decim=1).
% decim: integer decimation rawFs/detFs applied before detection.
% ue.NULRB: 50=10 MHz, 100=20 MHz.  detFs must match ltePRACHInfo output.
rawFs         = 30.72e6;    % capture ADC rate (Hz)
detFs         = 15.36e6;    % detection rate   (Hz); NULRB=50 -> 15.36e6
decim         = 2;          % rawFs / detFs
ue            = struct();
ue.NULRB      = 50;         % 50=10 MHz, 100=20 MHz
ue.DuplexMode = 'FDD';
ue.NFrame     = 0;
ue.NSubframe  = 0;

% ---- [C] PRACH params (from eNB SIB2) ----
% These must match the eNB's SIB2 broadcast exactly.
chs                = struct();
chs.Format         = 0;     % PRACH format: 0-3
chs.SeqIdx         = 0;     % rootSequenceIndex from SIB2
chs.CyclicShiftIdx = 1;     % zeroCorrelationZoneConfig from SIB2
chs.HighSpeed      = 0;     % 0=normal, 1=high-speed restricted set
chs.FreqOffset     = 2;     % prach-FrequencyOffset from SIB2

% ---- [D] Msg1 detection ----
% msg1SensitivityPreset: 'normal' (peakThresh=0.010) | 'weak' (0.002) | 'ultra_weak' (0.0005)
% msg1MinReliableHitScoreForMsg3: floor for “reliable” flag; raised to >= peakThresh internally.
% msg1OptOverrides: leave as struct() to use defaults; set fields to override.
%   Example: msg1OptOverrides.peakThresh = 5e-3;
%            msg1OptOverrides.peakThreshMode = 'fixed';
%            msg1OptOverrides.peakThreshSigma = 8.0;
%            msg1OptOverrides.detectStartSec = 3.0;
%            msg1OptOverrides.detectEndSec   = 10.0;
%            msg1OptOverrides.refineCfg.enable = false;
msg1SensitivityPreset          = 'normal';  % normal | weak | ultra_weak
msg1MinReliableHitScoreForMsg3 = 0.001;     % floor; raised to >= peakThresh internally
msg1OptOverrides               = struct();  % leave empty to use script defaults

% ---- [E] Msg3 decode hints (from eNB PHY/RRC config) ----
% Set NaN for any field the pipeline should auto-extract from the MAC CSV.
% tbs_bits : transport block size in bits (NaN = sweep all 27 ITBS values)
% cs       : cyclic_shift_2_for_drms (n_DMRS_2)
% ncellid  : physCellId
% cshift_base : n_DMRS_1 (base cyclic shift)
% seq_group   : groupAssignmentPUSCH
% Column meanings for the MAC CSV template are documented in CLAUDE.md config section [E].
% Keep these as NaN for PCAP-driven runs so every bin uses that bin's own
% generated CSV/SIB2 values. Put finite numbers here only for deliberate
% manual override/debugging.
% msg3UserHints = struct('tbs_bits',56,'cs',0,'ncellid',153,'cshift_base',0,'seq_group',0);
msg3UserHints = struct( ...
    'tbs_bits',   NaN, ...  % NaN = derive per row from CSV/MCS when present
    'cs',         NaN, ...
    'ncellid',    NaN, ...
    'cshift_base',NaN, ...
    'seq_group',  NaN);
% msg3OptOverrides: leave as struct() to use defaults; set fields to override buildMsg3ManualConfig.
% Msg3 is QPSK with a fixed TBS=144 (confirmed: preamble=38 decodes as QPSK/144
% and fails under 16QAM). TBS is a single fixed value, no sweep.
% Diagnostic conclusion: seqs 3-10 fail CRC at corr~0.99 under every RNTI/nsf/rv
% in the capture -> their Msg3 is corrupted on-air (RACH collision/cancellation),
% not a decode-parameter problem. Decoding the successful procedures (seq 2, 12)
% is the correct outcome; no RNTI rescue needed.
% --- msg3OptOverrides quick reference (override buildMsg3ManualConfig defaults) ---
% Nest exactly like the cfg struct. Most-used knobs:
%   DELTA / TIMING SEARCH (the "delta" window around the nominal Msg3 start):
%     msg3OptOverrides.search.halfWidthSamples  = 2400; % +/- window @ detFs (default 2400 ~= +/-0.156 ms)
%     msg3OptOverrides.search.coarseStepSamples = 20;   % coarse step (~halfWidth/step evals)
%     msg3OptOverrides.search.biasDetSamples    = 0;    % shift window center (+later / -earlier)
%     msg3OptOverrides.search.nsubframeRange     = 0:9; % DMRS NSubframe sweep
%   RESCUES (only if CRC keeps failing at high corr):
%     msg3OptOverrides.rescue.ncellIDRange = 0:503;     % NCellID sweep (default [] = off)
%     msg3OptOverrides.rescue.cfoSpanHz    = 300;       % +/- CFO rescue span (default 0 = off)
%   CFO:
%     msg3OptOverrides.decode.ultimateCfoCorrect = true; % pick better of CP- vs DMRS-based CFO
% Full list/defaults: msg3\buildMsg3ManualConfig.m (cfg.search / cfg.rescue / cfg.decode).
msg3OptOverrides = struct();  % leave empty to use decoder defaults

% ---- [F] Run options ----
% verbose: true = full console detail (today's behavior); false = concise summary only.
verbose            = false;  % true: full logs  false: concise per-seq + final table
maxJobsToDecode    = inf;    % limit to first N matched jobs (inf = all)

% Commonly edited run-control flags:
reuseExistingMsg1Csv      = false;  % force reuse of a specific Msg1 CSV (set existingMsg1Csv below)
existingMsg1Csv           = '';     % path to existing Msg1 CSV when reuseExistingMsg1Csv=true
autoSkipMsg1WhenCsvExists = true;   % silently reuse Msg1 CSV when one already exists for this bin
allowWeakMsg1Fallback     = true;   % fall back to weak Msg1 candidates when no reliable ones exist
maxMsg1CandidatesPerSeq   = 3;      % max Msg1 candidates to try per seq
manualLikeMsg3Mode        = false;  % force manual-like bridge policy (debug; usually leave false)
forceAcceptOnlyHintTbs    = false;  % lock TBS to hint value; leave false for auto-batch runs

% Filters: run only specific preamble/seq values (leave [] for all events from MAC CSV).
targetPreambleIdx  = [];
targetSeq          = [];

% Host log time -> IQ time fixed offset (seconds); 0 if log and IQ share the same clock.
hostToIqTimeBiasSec = 0;

% --- Advanced / rarely changed ---
% Output file names (runPrefix is prepended automatically when not already present).
msg1OutputCsvName = '';              % '' = <prefix>-msg1.csv
jobsCsvName       = 'auto_msg3_jobs.csv';
summaryCsvName    = 'auto_msg3_summary.csv';
pipelineLogName   = 'pipeline.log';
msg3ResultDirName = 'msg3_results';
saveJobsCsv       = false;  % write intermediate jobs CSV (summary already contains equiv. info)
saveMsg3ResultMat = false;  % write per-candidate .mat debug packages (deep debug only)

%% =======================================================

% --- Derived values (do not edit below this line in normal use) ---
% Older/working Auto_Decode_Msg3 used this PRACH-format timing bias and a
% very wide delta search.  The function decoder uses a much narrower default
% search, so applying the bias to every candidate can move the true Msg3 out
% of range.  Keep old compatibility by trying both timing centres:
%   bias=0                    (RAR Msg1->Msg3 subframe gap as-is)
%   bias=prachFormatDuration  (legacy/old-pipeline anchor convention)
% rather than silently forcing one interpretation.
prachFormatDelayBiasTable = [0, 1, 1, 3];  % format 0/1/2/3 duration in ms
msg3PrachFormatBiasMs     = prachFormatDelayBiasTable(chs.Format + 1);


%% =========================
% 2) 路径解析
% =========================
binFile   = resolveBinFile(binFile);
outputDir = resolveOutputDir(outputDir, scriptDir, binFile);
runPrefix = makeRunPrefix(binFile);
macLogCsv = resolveMacCsv(macLogCsv, binFile, runPrefix);
if strlength(string(macLogCsv)) == 0
    if ~exist(outputDir, 'dir'), mkdir(outputDir); end
    handleMissingMacCsv(binFile, runPrefix, outputDir);
    return;
end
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

msg1Script = fullfile(scriptDir, 'msg1', 'PRACH_msg1_detect_for_msg3.m');

writeTextFile(pipelineLogPath, sprintf('[pipeline start] %s\n', datestr(now, 'yyyy-mm-dd HH:MM:SS')));
printStatus('================ 全自动 Msg1->Msg3 流水线 ================');
printStatus('entry     : Run_Full_Auto_Msg1_Msg3.m');
printStatus('pipeline  : Msg1(PRACH_msg1_detect_for_msg3.m) -> Msg3(decodeMsg3ManualConfig)');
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
    printStatus(sprintf('[AUTO] 初始参数: rawFs=%.3fMHz, detFs=%.3fMHz, decim=%d, sensitivity=%s, reliable_th=%.4g', ...
        rawFs/1e6, detFs/1e6, decim, string(msg1SensitivityPreset), msg1MinReliableHitScoreForMsg3));
    msg1Cfg = buildNewDetectorMsg1Cfg(binFile, msg1OutputCsv, rawFs, detFs, ue, chs, ...
        msg1SensitivityPreset, msg1MinReliableHitScoreForMsg3, msg1OptOverrides);
    printStatus(sprintf('[AUTO] Msg1 检测器: peakThresh=%s reliableHit=%.4g', ...
        fmtOptScalar(msg1Cfg, 'peakThresh'), msg1MinReliableHitScoreForMsg3));

    runMsg1Detector(msg1Cfg, msg1Script, pipelineLogPath, ~verbose);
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
    manualLikeMsg3Mode, ue.NULRB, rawFs, detFs, decim, string(ue.DuplexMode), msg3UserHints, msg3PrachFormatBiasMs);

if saveJobsCsv
    writetable(jobs, jobsCsv);
    printStatus(sprintf('[AUTO] 已写出解码任务表: %s', jobsCsv));
end
printStatus(sprintf('[AUTO] 任务统计: matched=%d, matched_reliable=%d, matched_weak=%d, matched_reused=%d, weak_only=%d, no_prach=%d', ...
    nnz(startsWith(string(jobs.match_status), "matched")), ...
    nnz(string(jobs.match_status) == "matched_reliable"), ...
    nnz(string(jobs.match_status) == "matched_weak"), ...
    nnz(string(jobs.match_status) == "matched_reused"), ...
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
    if verbose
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
    end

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
            candCfg.prach_seqidx       = chs.SeqIdx;
            candCfg.prach_highspeed    = chs.HighSpeed;
            candCfg.prach_cshiftidx    = chs.CyclicShiftIdx;
            candCfg.prach_freqoffset   = chs.FreqOffset;
            candCfg.prach_format       = chs.Format;
            if ~isfield(candCfg, 'msg3_delay_bias_ms')
                candCfg.msg3_delay_bias_ms = 0;
            end
            if ~isfield(candCfg, 'prach_format_delay_bias_ms')
                candCfg.prach_format_delay_bias_ms = msg3PrachFormatBiasMs;
            end
            candCfg.msg3Overrides      = msg3OptOverrides;
            logTag = sprintf('seq_%04d_pre_%02d_cand%02d', jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), candIdx);
            if saveMsg3ResultMat
                msg3ResultMatPath = fullfile(msg3ResultDir, [logTag '.mat']);
            else
                msg3ResultMatPath = '';
            end
            matPaths(candIdx) = string(msg3ResultMatPath);
            effectiveMsg1Sec = cfgEffectiveMsg1Sec(candCfg);
            msg3HintSummary = formatMsg3HintSummary(candCfg);

            if verbose
                printStatus(sprintf('  try : cand=%d/%d msg1=%.6fs det_id=%d', ...
                    candIdx, numel(cfgList), effectiveMsg1Sec, candCfg.msg1_det_id));
                printStatus(sprintf('        policy=%s reason=%s variant=%s msg3=(%d,%d) delay=%d bias=%+.1f rb=(%d,%d)', ...
                    string(candCfg.bridge_policy_name), string(candCfg.bridge_reason_code), ...
                    string(candCfg.interface_variant), candCfg.msg3_frame, candCfg.msg3_sf, candCfg.msg3_delay_ms, ...
                    double(candCfg.msg3_delay_bias_ms), candCfg.msg3_rb_start, candCfg.msg3_rb_count));
                printStatus(sprintf('        hints : %s', msg3HintSummary));
            end
            appendTextFile(pipelineLogPath, sprintf( ...
                '\n============================================================\n[SEQ=%d PRE=%d CAND=%d/%d]\npolicy=%s\nreason=%s\nvariant=%s\nmsg1=%.6fs det_id=%d det_occ=%d rnti=0x%s msg3=(%d,%d) delay=%d bias=%+.1f rb=(%d,%d)\nhints=%s\n', ...
                jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), candIdx, numel(cfgList), char(string(candCfg.bridge_policy_name)), ...
                char(string(candCfg.bridge_reason_code)), char(string(candCfg.interface_variant)), ...
                effectiveMsg1Sec, candCfg.msg1_det_id, candCfg.msg1_det_occ_idx, char(string(candCfg.tc_rnti_hex)), ...
                candCfg.msg3_frame, candCfg.msg3_sf, candCfg.msg3_delay_ms, double(candCfg.msg3_delay_bias_ms), ...
                candCfg.msg3_rb_start, candCfg.msg3_rb_count, char(msg3HintSummary)));

            dec = runMsg3Decoder(candCfg, pipelineLogPath, msg3ResultMatPath, ~verbose);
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
            if verbose
                printStatus(sprintf('[AUTO][OK] seq=%d preamble=%d cand=%d corr=%.4f delta=%+d tbs=%d rv=%d hex=%s', ...
                    jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), chosenIdx, dec.best_corr, dec.best_decode_delta, ...
                    dec.best_decode_tbs, dec.best_decode_rv, shortHexForPrint(string(dec.decoded_hex))));
                if saveMsg3ResultMat
                    printStatus(sprintf('  saved: mat=%s', matPaths(chosenIdx)));
                end
            end
            % Always print one concise, informative result line.
            printStatus(sprintf('[seq=%2d pre=%2d] OK    rnti=%-4s corr=%.3f delta=%+d tbs=%d  hex=%s', ...
                jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), string(jobs.tc_rnti_hex(rowIdx)), ...
                dec.best_corr, dec.best_decode_delta, dec.best_decode_tbs, ...
                shortHexForPrint(string(dec.decoded_hex))));
        else
            if verbose
                printStatus(sprintf('[AUTO][FAIL] seq=%d preamble=%d bestCand=%d bestCorr=%.4f bestDelta=%+d', ...
                    jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), chosenIdx, dec.best_corr, dec.best_delta));
                printStatus(sprintf('  hex  : %s', shortHexForPrint(string(dec.decoded_hex))));
            end
            % Always print one concise result line, with a failure classification:
            % high corr but no CRC pass = signal present but corrupted/collided;
            % low corr = no clean Msg3 in the window.
            if dec.best_corr >= 0.7
                failReason = 'CRC fail (corrupted/collided)';
            else
                failReason = 'no clean Msg3 signal';
            end
            printStatus(sprintf('[seq=%2d pre=%2d] FAIL  rnti=%-4s corr=%.3f delta=%+d  (%s)', ...
                jobs.seq(rowIdx), jobs.preamble_idx(rowIdx), string(jobs.tc_rnti_hex(rowIdx)), ...
                dec.best_corr, dec.best_delta, failReason));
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

    % Stage D: decode Msg5 (RRC Connection Setup Complete) if the MAC CSV
    % carried a Msg5 schedule for this event. Isolated so it never affects the
    % Msg3 result above; tags sumRow.msg5_status.
    sumRow = runStageDMsg5(sumRow, jobs, rowIdx, binFile, ue, rawFs, detFs);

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

function macLogCsv = resolveMacCsv(macLogCsv, binFile, runPrefix)
    if strlength(string(macLogCsv)) > 0 && isfile(macLogCsv)
        return;
    end
    binFolder = fileparts(binFile);
    preferred = fullfile(binFolder, sprintf('%s-msg3.csv', char(string(runPrefix))));
    if isfile(preferred)
        macLogCsv = preferred;
        return;
    end
    csvList = dir(fullfile(binFolder, '*.csv'));
    % Filter out known pipeline-output CSVs so they don't pollute the count.
    pipelinePatterns = {'-msg1.csv', '-auto_msg3_jobs.csv', '-auto_msg3_summary.csv', ...
                        'msg1_for_msg3_candidates.csv', '-msg3_template.csv', ...
                        '-pcap-cell-config.csv', '-pcap-msg3-events.csv', ...
                        '-pcap-raw-fields.csv'};
    keep = true(numel(csvList), 1);
    for k = 1:numel(csvList)
        for pi = 1:numel(pipelinePatterns)
            if strEnds(csvList(k).name, pipelinePatterns{pi})
                keep(k) = false;
                break;
            end
        end
    end
    csvList = csvList(keep);
    if numel(csvList) == 1
        macLogCsv = fullfile(csvList(1).folder, csvList(1).name);
        return;
    end
    % No unique MAC CSV found — write a template and stop cleanly.
    % (caller must handle the empty-string return and call return)
    macLogCsv = '';
end

function didStop = handleMissingMacCsv(binFile, runPrefix, outputDir)
% Write a MAC CSV template next to the .bin and return true so the caller
% can stop the script cleanly.  Returns false when a CSV was found (no-op).
    didStop = false;
    templateName = sprintf('%s-msg3_template.csv', runPrefix);
    templatePath = fullfile(outputDir, templateName);
    writeMsg3TemplateCsv(templatePath);
    fprintf('[AUTO] No MAC CSV found for this recording.\n');
    fprintf('[AUTO] Wrote a template to: %s\n', templatePath);
    fprintf('[AUTO] Fill in one row per Msg3 event and re-run. Column meanings are documented in Run_Full_Auto_Msg1_Msg3.m config section [E].\n');
    didStop = true;
end

function writeMsg3TemplateCsv(pathOut)
% Write a MAC CSV template with the columns consumed by buildDecodeJobs().
% Required columns are kept first. Optional Msg3 hint columns can be left
% blank when msg3UserHints in USER CONFIG already supplies those values.
    header = ['seq,preamble_index,rar_rnti_hex,msg3_target_frame,msg3_target_subframe,msg3_rb_start,' ...
        'msg1_timestamp,msg1_frame,msg1_subframe,timing_offset,msg3_count,' ...
        'msg3_tbs_bits,msg3_hint_cs,msg3_hint_ncellid,msg3_hint_cshift_base,msg3_hint_seq_group,success_level,' ...
        'msg5_target_frame,msg5_target_subframe,msg5_rb_start,msg5_rb_count,msg5_mcs,msg5_crnti_hex'];
    exampleRow = '1,38,0C90,145,2,2,,228,9,48,1,144,0,0,1,0,success,157,3,2,3,4,';
    fid = fopen(pathOut, 'w');
    if fid < 0
        error('Cannot write MAC CSV template: %s', pathOut);
    end
    cleaner = onCleanup(@() fclose(fid));
    fprintf(fid, '%s\n%s\n', header, exampleRow);
end

function tf = strEnds(str, suffix)
    tf = numel(str) >= numel(suffix) && strcmp(str(end-numel(suffix)+1:end), suffix);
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

function dec = runMsg3Decoder(cfg, logPath, resultMatPath, quietConsole)
    cfg.auto_show_plots = false;
    cfg.auto_clear_console = false;
    if quietConsole
        % Console stays concise (the outer [seq=...] line is the per-seq
        % summary), but pipeline.log keeps the FULL decoder trace. So we force
        % the decoder's detail prints ON and capture them silently with evalc:
        % the [DeltaSearch]/[CFO]/[NSubframeSweep]/[Decode] output goes to the
        % log file without flooding the Command Window. (Trade-off: no live
        % "still running" heartbeat during a seq's decode; the per-seq result
        % line prints when each seq finishes.)
        if ~isfield(cfg, 'msg3Overrides'), cfg.msg3Overrides = struct(); end
        if ~isfield(cfg.msg3Overrides, 'debug'), cfg.msg3Overrides.debug = struct(); end
        cfg.msg3Overrides.debug.verbose = true;   % full detail -> captured into the log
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
        biasMs = 0;
        if isfield(cfg, 'msg3_delay_bias_ms'), biasMs = double(cfg.msg3_delay_bias_ms); end
        appendTextFile(logPath, sprintf('[Msg3] preamble=%d rnti=%s policy=%s reason=%s variant=%s msg3=(%d,%d) delay=%d bias=%+.1f rb=(%d,%d)\n', ...
            cfg.preamble_idx, string(cfg.tc_rnti_hex), policyText, reasonText, variantText, cfg.msg3_frame, cfg.msg3_sf, ...
            cfg.msg3_delay_ms, biasMs, cfg.msg3_rb_start, cfg.msg3_rb_count));
        % evalc runs in THIS function's workspace, so `dec` is assigned here while
        % the decoder's Command Window output is captured into `captured`.
        captured = evalc('dec = executeMsg3ManualDecoder(cfg);');
        appendTextFile(logPath, captured);
    else
        dec = executeMsg3ManualDecoder(cfg);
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


function dec = executeMsg3ManualDecoder(candCfg)
% Translate flat pipeline candCfg → new cfg format, call decodeMsg3ManualConfig,
% then re-wrap result into the legacy dec field names the pipeline expects.
    cfg = buildMsg3CfgFromJobCfg(candCfg);
    r   = decodeMsg3ManualConfig(cfg);
    dec = mapManualResultToDec(r);
end

function sumRow = runStageDMsg5(sumRow, jobs, rowIdx, binFile, ue, rawFs, detFs)
% Stage D: decode Msg5 (RRC Connection Setup Complete) for one event when the
% MAC CSV carried a Msg5 UL-grant. Reuses the per-event Msg1 anchor
% (picked_msg1_sec) and the resolved Msg3 PHY hints (NCellID/seqGroup/
% cyclicShift/dynCyclicShift). C-RNTI defaults to the TC-RNTI used for Msg3.
% Fully isolated in a try so a Msg5 failure never disturbs the Msg3 result.
sumRow.msg5_status = "skipped_no_schedule";
m5f   = jobs.msg5_frame(rowIdx);
m5rb  = jobs.msg5_rb_start(rowIdx);
m5mcs = jobs.msg5_mcs(rowIdx);
msg1Sec = jobs.picked_msg1_sec(rowIdx);
if ~isfinite(m5f) || ~isfinite(m5rb) || ~isfinite(m5mcs) || ~isfinite(msg1Sec)
    return;   % no Msg5 schedule (or no Msg1 anchor) for this event
end
try
    cfg = buildMsg5ManualConfig();
    cfg.binFile    = char(binFile);
    cfg.rawFs      = double(rawFs);
    cfg.detFs      = double(detFs);
    cfg.NULRB      = double(ue.NULRB);
    cfg.duplexMode = char(string(ue.DuplexMode));
    cfg.NCellID    = double(jobs.msg3_hint_ncellid(rowIdx));
    % C-RNTI: explicit msg5_crnti_hex if present, else the TC-RNTI.
    crntiHex = strtrim(strrep(char(string(jobs.msg5_crnti_hex(rowIdx))), '0x', ''));
    if isempty(crntiHex) || ~all(ismember(lower(crntiHex), '0123456789abcdef'))
        crntiHex = strtrim(strrep(char(string(jobs.tc_rnti_hex(rowIdx))), '0x', ''));
    end
    cfg.RNTI = hex2dec(crntiHex);
    cfg.msg1.timeSec  = double(msg1Sec);
    cfg.msg1.frame    = double(jobs.msg1_frame(rowIdx));
    cfg.msg1.subframe = double(jobs.msg1_subframe(rowIdx));
    cfg.msg5.frame    = double(m5f);
    cfg.msg5.subframe = double(jobs.msg5_subframe(rowIdx));
    cfg.msg5.rbStart  = double(m5rb);
    rbc = double(jobs.msg5_rb_count(rowIdx));
    if isfinite(rbc) && rbc >= 1
        cfg.msg5.rbCount = rbc;
    end
    cfg.msg5.mcs            = double(m5mcs);
    cfg.dmrs.seqGroup       = double(jobs.msg3_hint_seq_group(rowIdx));
    cfg.dmrs.cyclicShift    = double(jobs.msg3_hint_cshift_base(rowIdx));
    cfg.dmrs.dynCyclicShift = double(jobs.msg3_hint_cs(rowIdx));
    if ~isfinite(cfg.dmrs.dynCyclicShift)
        cfg.dmrs.dynCyclicShift = 0;
    end
    cfg.rar.taCmd     = double(jobs.timing_offset_cmd(rowIdx));
    cfg.debug.verbose = false;

    r = decodeMsg5ManualConfig(cfg);
    sumRow.msg5_decode_ok   = logical(r.decode_ok);
    sumRow.msg5_decoded_hex = string(r.decoded_hex);
    sumRow.msg5_best_corr   = r.best_corr;
    sumRow.msg5_tbs         = r.best_decode_tbs;
    sumRow.msg5_delta       = r.best_decode_delta;
    if r.decode_ok
        sumRow.msg5_status = "ok";
    elseif r.best_corr >= 0.7
        sumRow.msg5_status = "crc_fail";
    else
        sumRow.msg5_status = "no_signal";
    end
catch ME
    sumRow.msg5_status      = "error";
    sumRow.msg5_decoded_hex = string(ME.message);
end
end

function cfg = buildMsg3CfgFromJobCfg(candCfg)
% Map the flat pipeline candCfg struct to buildMsg3ManualConfig format.
    cfg = buildMsg3ManualConfig();
    cfg.binFile    = char(candCfg.binFile);
    cfg.rawFs      = double(candCfg.msg3_rawFs);
    cfg.detFs      = double(candCfg.msg3_detFs);
    cfg.NULRB      = double(candCfg.msg3_nulrb);
    cfg.duplexMode = char(string(candCfg.msg3_duplex_mode));
    cfg.NCellID    = double(candCfg.msg3_hint_ncellid);
    % Parse RNTI from hex string (handles '0x0C90' or 'C90' or decimal fallback)
    rntiStr = strtrim(strrep(char(string(candCfg.tc_rnti_hex)), '0x', ''));
    if ~isempty(rntiStr) && all(ismember(lower(rntiStr), '0123456789abcdef'))
        cfg.RNTI = hex2dec(rntiStr);
    else
        cfg.RNTI = str2double(rntiStr);
    end
    % manual_like_forced sets approx_prach_sec_iq = NaN and puts the IQ-
    % domain time (host_to_iq_time_bias_sec = 0) into approx_prach_sec_csv.
    msg1Sec = double(candCfg.approx_prach_sec_iq);
    if ~isfinite(msg1Sec) && isfield(candCfg, 'approx_prach_sec_csv')
        msg1Sec = double(candCfg.approx_prach_sec_csv);
    end
    cfg.msg1.timeSec      = msg1Sec;
    cfg.msg3.frame        = double(candCfg.msg3_frame);
    cfg.msg3.subframe     = double(candCfg.msg3_sf);
    cfg.msg3.delayMs      = double(candCfg.msg3_delay_ms);
    cfg.msg3.rbStart      = double(candCfg.msg3_rb_start);
    cfg.msg3.rbCount      = double(candCfg.msg3_rb_count);
    cfg.rar.taCmd         = double(candCfg.timing_offset_cmd);
    cfg.dmrs.seqGroup       = double(candCfg.msg3_hint_seq_group);
    cfg.dmrs.cyclicShift    = double(candCfg.msg3_hint_cshift_base);
    cfg.dmrs.dynCyclicShift = double(candCfg.msg3_hint_cs);
    if ~isfinite(cfg.NCellID)
        error('Msg3 NCellID is missing. Use the per-bin PCAP generated CSV or set msg3UserHints.ncellid deliberately.');
    end
    if ~isfinite(cfg.dmrs.seqGroup)
        error('Msg3 seq_group/groupAssignmentPUSCH is missing. Verify this bin''s SIB2 PCAP extraction or set msg3UserHints.seq_group deliberately.');
    end
    if ~isfinite(cfg.dmrs.cyclicShift)
        error('Msg3 cshift_base/cyclicShift is missing. Verify this bin''s SIB2 PCAP extraction or set msg3UserHints.cshift_base deliberately.');
    end
    if ~isfinite(cfg.dmrs.dynCyclicShift)
        cfg.dmrs.dynCyclicShift = 0;
    end
    tbs = double(candCfg.msg3_hint_tbs_first);
    if isfinite(tbs) && tbs > 0
        cfg.decode.tbsHint = tbs;
    end
    if isfield(candCfg, 'msg3_accept_only_hint_tbs')
        cfg.decode.strictMode = logical(candCfg.msg3_accept_only_hint_tbs);
    end
    % Optional manual timing bias. This is normally zero because msg3_delay_ms
    % is already Msg1-start -> Msg3-start from the MAC/PCAP frame relation.
    if isfield(candCfg, 'msg3_delay_bias_ms') && candCfg.msg3_delay_bias_ms ~= 0
        cfg.msg3.delayMs = cfg.msg3.delayMs + double(candCfg.msg3_delay_bias_ms);
    end
    if isfield(candCfg, 'msg3Overrides') && isstruct(candCfg.msg3Overrides)
        cfg = applyNestedOverrides(cfg, candCfg.msg3Overrides);
    end
end

function base = applyNestedOverrides(base, ov)
% Apply one- or two-level struct overrides: ov.field or ov.group.field -> base.
    for fn = fieldnames(ov).'
        f = fn{1};
        if isstruct(ov.(f)) && isfield(base, f) && isstruct(base.(f))
            for sf = fieldnames(ov.(f)).'
                s = sf{1};
                base.(f).(s) = ov.(f).(s);
            end
        else
            base.(f) = ov.(f);
        end
    end
end

function dec = mapManualResultToDec(r)
% Re-wrap decodeMsg3ManualConfig output into legacy pipeline field names.
    dec.decode_ok         = r.decode_ok;
    dec.decoded_hex       = r.decoded_hex;
    dec.best_corr         = r.best_corr;
    dec.best_delta        = r.best_delta;
    dec.best_decode_delta = r.best_decode_delta;
    dec.best_decode_rv    = r.best_decode_rv;
    dec.best_decode_tbs   = r.best_decode_tbs;
    dec.best_decode_rb_start = r.best_decode_rb_start;
    dec.best_decode_rb_count = r.best_decode_rb_count;
    dec.cfo_final_hz      = r.cfo_final_hz;
    if r.decode_ok && isfield(r.debug, 'accepted')
        a = r.debug.accepted;
        dec.best_decode_shortened   = double(a.meta.shortened);
        dec.best_decode_ncellid     = double(a.meta.ncellID);
        dec.best_decode_cs          = double(a.meta.dynCyclicShift);
        dec.best_decode_cshift_base = double(a.meta.cyclicShift);
        dec.best_decode_noise       = double(a.noise);
        dec.best_decode_phy_hop     = string(a.meta.phyHop);
    else
        dec.best_decode_shortened   = NaN;
        dec.best_decode_ncellid     = NaN;
        dec.best_decode_cs          = NaN;
        dec.best_decode_cshift_base = NaN;
        dec.best_decode_noise       = NaN;
        dec.best_decode_phy_hop     = "";
    end
end

function s = fmtOptScalar(cfg, fieldName)
    if isfield(cfg, fieldName)
        s = sprintf('%.6g', double(cfg.(fieldName)));
    else
        s = '(default)';
    end
end

function cfg = buildNewDetectorMsg1Cfg(binFile, outputCsv, rawFs, detFs, ue, chs, ...
    sensitivityPreset, minReliableHitScoreForMsg3, optOverrides)
% Build MSG1_AUTO_CFG for PRACH_msg1_detect_for_msg3.m.
% sensitivityPreset maps to peakThresh; optOverrides can override any field.
    cfg = struct();
    cfg.binFile = binFile;
    cfg.outputCsv = outputCsv;
    cfg.rawFs = rawFs;
    cfg.detFs = detFs;
    cfg.ue = ue;
    cfg.chs = chs;
    switch lower(string(sensitivityPreset))
        case 'normal'
            cfg.peakThresh = 0.010;
        case 'weak'
            cfg.peakThresh = 0.002;
        case {'ultra_weak', 'ultraweak'}
            cfg.peakThresh = 0.0005;
        otherwise
            cfg.peakThresh = 0.010;
    end
    passFields = {'peakThresh','peakThreshMode','peakThreshSigma','detectStartSec','detectEndSec','refineCfg'};
    for fi = 1:numel(passFields)
        fn = passFields{fi};
        if isfield(optOverrides, fn)
            cfg.(fn) = optOverrides.(fn);
        end
    end
    % Clamp AFTER all overrides so the invariant holds against the final
    % cfg.peakThresh (which optOverrides.peakThresh may have changed).
    cfg.minReliableHitScoreForMsg3 = max(minReliableHitScoreForMsg3, cfg.peakThresh);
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
end

function heartbeatTick(label, ~, elapsedSec)
    % Compact liveness tick: no log path (printed once at startup) to avoid
    % flooding the console on every heartbeat.
    fprintf(2, '%s ... %.0fs\n', char(string(label)), elapsedSec);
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
        summaryT.msg5_status, ...
        summaryT.msg5_decode_ok, ...
        'VariableNames', { ...
            'seq', 'preamble', 'status', 'ok', 'policy', 'rnti', 'cand', ...
            'msg1_rel', 'msg1_hit', 'best_corr', 'tbs', 'hex', ...
            'msg5_status', 'msg5_ok'});
end

function [jobs, cfgCell] = buildDecodeJobs(binFile, macLogCsv, prachDetCsv, targetPreambleIdx, targetSeq, ...
    hostToIqTimeBiasSec, allowWeakMsg1Fallback, forceAcceptOnlyHintTbs, maxMsg1CandidatesPerSeq, ...
    manualLikeMsg3Mode, msg3Nulrb, msg3RawFs, msg3DetFs, msg3Decim, msg3DuplexMode, msg3UserHints, msg3PrachFormatBiasMs)

    macT = safeReadTable(macLogCsv);
    prachT = safeReadTable(prachDetCsv);

    % MAC CSV schema:
    %   Required columns drive task identity and Msg3 resource placement.
    %   Optional hint columns override only when msg3UserHints.<field> is NaN.
    %   Column aliases are accepted because different log exporters name the
    %   same RAR/PUSCH fields differently.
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
    % Optional Msg5 (RRC Connection Setup Complete) UL-grant columns. Absent =>
    % Stage D skips Msg5 for that event.
    colMsg5Frame = findCol(macT, {'msg5_target_frame'});
    colMsg5Sf = findCol(macT, {'msg5_target_subframe'});
    colMsg5RbStart = findCol(macT, {'msg5_rb_start'});
    colMsg5RbCount = findCol(macT, {'msg5_rb_count'});
    colMsg5Mcs = findCol(macT, {'msg5_mcs'});
    colMsg5Crnti = findCol(macT, {'msg5_crnti_hex', 'crnti_hex', 'c_rnti_hex'});

    seqVals = toDoubleVec(macT.(colSeq));
    preVals = round(toDoubleVec(macT.(colPreamble)));

    rowMask = true(height(macT), 1);
    if ~isempty(targetPreambleIdx)
        rowMask = rowMask & ismember(preVals, round(double(targetPreambleIdx(:))));
    end
    if ~isempty(targetSeq)
        rowMask = rowMask & ismember(round(seqVals), round(double(targetSeq(:))));
    end

    rows = find(rowMask);
    if isempty(rows)
        error('MAC CSV 中没有符合 targetPreambleIdx / targetSeq 的记录。');
    end

    expectedSec = nan(numel(rows), 1);
    expectedSecIq = nan(numel(rows), 1);
    for i = 1:numel(rows)
        % msg1_timestamp is in host/log time.  Convert it to a relative
        % second offset, then apply hostToIqTimeBiasSec so it is comparable
        % with Msg1 detector time_sec, which is in IQ-file time.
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

    % Bridge MAC events to PRACH detections before building Msg3 configs.
    % The bridge is occurrence-based inside each preamble: the Nth MAC event
    % for a preamble prefers the Nth detection for that preamble, then uses
    % reliability, time error, and scores to order fallback candidates.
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
            resolveMsg3HintTbs(macT, r, colMsg3HintTbsBits, colMsg3HintTbsBytes, NaN), NaN, true);
        jr.msg3_hint_cs = resolveUserOrCsvHint(getStructFieldOrDefault(msg3UserHints, 'cs', NaN), ...
            toDoubleScalarIfPresent(macT, r, colMsg3HintCs, 0), 0, true);
        jr.msg3_hint_ncellid = resolveUserOrCsvHint(getStructFieldOrDefault(msg3UserHints, 'ncellid', NaN), ...
            toDoubleScalarIfPresent(macT, r, colMsg3HintNCellId, NaN), NaN, true);
        jr.msg3_hint_cshift_base = resolveUserOrCsvHint(getStructFieldOrDefault(msg3UserHints, 'cshift_base', NaN), ...
            toDoubleScalarIfPresent(macT, r, colMsg3HintCshiftBase, NaN), NaN, true);
        jr.msg3_hint_seq_group = resolveUserOrCsvHint(getStructFieldOrDefault(msg3UserHints, 'seq_group', NaN), ...
            toDoubleScalarIfPresent(macT, r, colMsg3HintSeqGroup, NaN), NaN, true);
        jr.success_level = string(getSuccessText(macT, r, colSuccess));
        jr.match_status = string(matchStatus);
        jr.match_note = string(note);
        jr.msg1_candidate_count = numel(candidateIdx);
        % Msg1 SFN/subframe + Msg5 schedule, carried for Stage D (Msg5 decode).
        jr.msg1_frame    = toDoubleScalarIfPresent(macT, r, colMsg1Frame, NaN);
        jr.msg1_subframe = toDoubleScalarIfPresent(macT, r, colMsg1Sf, NaN);
        jr.msg5_frame    = toDoubleScalarIfPresent(macT, r, colMsg5Frame, NaN);
        jr.msg5_subframe = toDoubleScalarIfPresent(macT, r, colMsg5Sf, NaN);
        jr.msg5_rb_start = toDoubleScalarIfPresent(macT, r, colMsg5RbStart, NaN);
        jr.msg5_rb_count = toDoubleScalarIfPresent(macT, r, colMsg5RbCount, NaN);
        jr.msg5_mcs      = toDoubleScalarIfPresent(macT, r, colMsg5Mcs, NaN);
        if isempty(colMsg5Crnti)
            jr.msg5_crnti_hex = "";
        else
            jr.msg5_crnti_hex = string(normalizeHexText(macT{r, colMsg5Crnti}));
        end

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
            [msg3DelayMs, delayFromFrames] = inferMsg3DelayMs(msg1Frame, msg1Sf, targetMsg3Frame, targetMsg3Sf);
            jr.msg3_delay_ms = msg3DelayMs;
            rbCountSourceName = "";
            if ~isempty(colRbCount)
                rbCountSourceName = string(colRbCount);
            end
            % cfgCell{i} is the actual Stage-C input.  One jobs row may
            % expand to multiple Msg3 cfg variants because real MAC logs can
            % be ambiguous about delay and RB count.  Stage-C tries variants
            % in order and accepts the first CRC-successful decode.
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
                cfg.msg3_delay_bias_ms = 0;
                cfg.prach_format_delay_bias_ms = msg3PrachFormatBiasMs;
                policyCtx = struct( ...
                    'bridgePolicy', string(bridgePolicy), ...
                    'msg1TimeSec', prachTime(candIdx), ...
                    'targetFrame', targetMsg3Frame, ...
                    'targetSf', targetMsg3Sf, ...
                    'schedFrame', schedMsg3Frame, ...
                    'schedSf', schedMsg3Sf, ...
                    'heuristicDelayMs', msg3DelayMs, ...
                    'delayFromFrames', delayFromFrames, ...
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
            elseif ~isempty(primaryQueue)
                % Do not silently drop later MAC/RAR events that reuse the
                % same preamble just because Msg1 detection produced fewer
                % same-preamble hits. Still build a decode job using the
                % best available same-preamble detection candidates; per-row
                % RNTI/RAR/MCS/timing remain distinct, so CRC is the arbiter.
                pickIdx = primaryQueue(end);
                primaryIdxByLocal(localIdx) = pickIdx;
                primaryStatusByLocal(localIdx) = "matched_reused";
                detOccByLocal(localIdx) = find(detAll == pickIdx, 1, 'first');
                primaryReasonByLocal(localIdx) = "reuse_same_preamble_detection";
                noteByLocal(localIdx) = sprintf('同 preamble 仅检测到%d次，当前第%d次事件复用第%d个检测候选并继续解码', ...
                    numel(primaryQueue), occ, detOccByLocal(localIdx));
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
        cfgList = addMsg3DelayBiasVariants(cfgList);
        cfgList = dedupeInterfaceCfgs(cfgList);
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
    delayFromFrames = isfield(policyCtx, 'delayFromFrames') && logical(policyCtx.delayFromFrames);
    cfgList = [cfgList; buildMsg3InterfaceVariantCfgs(heuristicCfg, policyCtx.rbCountSourceName, false, delayFromFrames)];

    cfgList = addMsg3DelayBiasVariants(cfgList);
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

function cfgList = buildMsg3InterfaceVariantCfgs(baseCfg, rbCountSourceName, useSchedLabel, delayFromFrames)
    if nargin < 4, delayFromFrames = false; end
    cfgList = {baseCfg};

    addRb1Variant = strcmpi(char(rbCountSourceName), 'msg3_count') && baseCfg.msg3_rb_count ~= 1;
    % Only add a delay=11 fallback when the delay was NOT computed from real
    % msg1_frame/msg1_subframe data in the CSV.  When those fields are present,
    % inferMsg3DelayMs already gives the correct scheduled gap (e.g. 18 ms);
    % adding 11 ms on top is a legacy artefact from when frame info was absent.
    addDelay11Variant = ~delayFromFrames && (baseCfg.msg3_delay_ms ~= 11);

    % Each axis (rb count, delay) varies independently — no cross-coupling.
    % When msg3_count is the rb column its value is often a transmission count
    % rather than an RB count, so rb=1 is the most likely correct value.
    % Variants added (up to 3 extra beyond the base):
    %   addRb1 only          -> (delay=original, rb=1)
    %   addDelay11 only      -> (delay=11,       rb=original)
    %   both                 -> (delay=original, rb=1)
    %                           (delay=11,       rb=original)
    %                           (delay=11,       rb=1)
    if addRb1Variant
        cfg = baseCfg;
        cfg.msg3_rb_count = 1;
        cfg.interface_variant = makeInterfaceVariantLabel(baseCfg.interface_variant, false, true, useSchedLabel);
        cfgList{end+1,1} = cfg;
    end

    if addDelay11Variant
        cfg = baseCfg;
        cfg.msg3_delay_ms = 11;
        cfg.interface_variant = makeInterfaceVariantLabel(baseCfg.interface_variant, true, false, useSchedLabel);
        cfgList{end+1,1} = cfg;
    end

    if addRb1Variant && addDelay11Variant
        cfg = baseCfg;
        cfg.msg3_rb_count = 1;
        cfg.msg3_delay_ms = 11;
        cfg.interface_variant = makeInterfaceVariantLabel(baseCfg.interface_variant, true, true, useSchedLabel);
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

function cfgList = addMsg3DelayBiasVariants(cfgList)
% Try both timing-anchor conventions.  The old decoder globally added the
% PRACH format duration (format 3 => +3 ms) and survived because it searched
% +/-24000 samples.  The new decoder's default window is deliberately narrow,
% so each convention must be represented by its own centre.
out = {};
for i = 1:numel(cfgList)
    cfg = cfgList{i};
    if ~isfield(cfg, 'msg3_delay_bias_ms') || ~isfinite(double(cfg.msg3_delay_bias_ms))
        cfg.msg3_delay_bias_ms = 0;
    end
    out{end+1,1} = cfg; %#ok<AGROW>

    legacyBias = 0;
    if isfield(cfg, 'prach_format_delay_bias_ms')
        legacyBias = double(cfg.prach_format_delay_bias_ms);
    end
    if isfinite(legacyBias) && legacyBias ~= 0 && abs(double(cfg.msg3_delay_bias_ms) - legacyBias) > eps
        cfgBias = cfg;
        cfgBias.msg3_delay_bias_ms = legacyBias;
        cfgBias.interface_variant = makeInterfaceVariantLabelWithExtra(cfg.interface_variant, sprintf('bias%+.1fms', legacyBias));
        out{end+1,1} = cfgBias; %#ok<AGROW>
    end
end
cfgList = out;
end

function label = makeInterfaceVariantLabelWithExtra(baseLabel, extra)
parts = strings(0,1);
if strlength(string(baseLabel)) > 0
    parts(end+1,1) = string(baseLabel);
end
parts(end+1,1) = string(extra);
label = strjoin(parts, "_");
end

function out = dedupeInterfaceCfgs(cfgList)
    out = {};
    seen = strings(0,1);
    for i = 1:numel(cfgList)
        cfg = cfgList{i};
        biasMs = 0;
        if isfield(cfg, 'msg3_delay_bias_ms')
            biasMs = double(cfg.msg3_delay_bias_ms);
        end
        key = sprintf('%d|%d|%d|%d|%g|%g', cfg.msg3_frame, cfg.msg3_sf, cfg.msg3_delay_ms, cfg.msg3_rb_count, cfgEffectiveMsg1Sec(cfg), biasMs);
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

function [out, fromFrames] = inferMsg3DelayMs(msg1Frame, msg1Sf, msg3Frame, msg3Sf)
% Returns delay in ms and whether it was computed from real frame data.
% fromFrames=false means the 11 ms default was used (frames were missing or
% out of range) and a delay=11 fallback variant is still worth trying.
    if ~all(isfinite([msg1Frame, msg1Sf, msg3Frame, msg3Sf]))
        out = 11; fromFrames = false;
        return;
    end
    computed = round((msg3Frame - msg1Frame) * 10 + (msg3Sf - msg1Sf));
    if computed <= 0 || computed > 100
        out = 11; fromFrames = false;
    else
        out = computed; fromFrames = true;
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
        'timing_offset_cmd', NaN, ...
        'msg1_frame', NaN, ...
        'msg1_subframe', NaN, ...
        'msg5_frame', NaN, ...
        'msg5_subframe', NaN, ...
        'msg5_rb_start', NaN, ...
        'msg5_rb_count', NaN, ...
        'msg5_mcs', NaN, ...
        'msg5_crnti_hex', "");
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
        'error_message', "", ...
        'msg5_status', "skipped_no_schedule", ...
        'msg5_decode_ok', false, ...
        'msg5_decoded_hex', "", ...
        'msg5_best_corr', NaN, ...
        'msg5_tbs', NaN, ...
        'msg5_delta', NaN);
end
