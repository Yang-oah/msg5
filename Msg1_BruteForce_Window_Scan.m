% Msg1_BruteForce_Window_Scan.m
% 作用：
%   对 bin 做“逐窗口暴力扫 Msg1”。
%   每个窗口都对指定 preamble 集合做匹配滤波，记录该窗口最佳 preamble / score / 峰时间。
%
% 用途：
%   1) 看 Msg1 到底是不是根本没峰
%   2) 看疑似峰落在什么时间
%   3) 验证“是不是 Msg1 位置本身就不对”

clear; clc;

%% =========================
% 1) 用户输入区
% =========================
binFile = '';

rawFs = 30.72e6;
detFs = 30.72e6;
decim = 1;

ue = struct();
ue.NULRB      = 100;
ue.DuplexMode = 'FDD';
ue.NFrame     = 0;
ue.NSubframe  = 0;

chs = struct();
chs.Format         = 0;
chs.SeqIdx         = 602;
chs.CyclicShiftIdx = 8;
chs.HighSpeed      = 0;
chs.FreqOffset     = 6;

% 扫描设置
scanStartSec = 0;
scanEndSec   = inf;      % inf = 扫到文件尾
windowMs     = 2.0;      % 每个暴力窗口长度
stepMs       = 1.0;      % 窗口滑动步长
preambleSet  = 0:63;     % 可改成单个或多个 preamble，例如 [18]

showTopN = 30;
outputCsv = '';

if strlength(string(binFile)) == 0
    [f, p] = uigetfile('*.bin', '请选择 IQ bin 文件');
    if isequal(f, 0)
        error('未选择 bin 文件。');
    end
    binFile = fullfile(p, f);
end

%% =========================
% 2) 基础信息
% =========================
infoPRACH = ltePRACHInfo(ue, chs);
if abs(infoPRACH.SamplingRate - detFs) > 1
    error('当前配置期望采样率 %.3f MHz，但 detFs=%.3f MHz。', infoPRACH.SamplingRate/1e6, detFs/1e6);
end

fileInfo = dir(binFile);
assert(~isempty(fileInfo), '找不到文件: %s', binFile);
bytesPerComplex = 8;
numRawSamples = floor(fileInfo.bytes / bytesPerComplex);
totalSec = numRawSamples / rawFs;

if ~isfinite(scanEndSec)
    scanEndSec = totalSec;
end
scanEndSec = min(scanEndSec, totalSec);
assert(scanStartSec >= 0 && scanEndSec > scanStartSec, '扫描时段无效。');

windowSamplesDet = round(detFs * windowMs * 1e-3);
stepSamplesDet = round(detFs * stepMs * 1e-3);
scanStartDet = round(scanStartSec * detFs);
scanEndDet = round(scanEndSec * detFs);
windowStartsDet = scanStartDet : stepSamplesDet : max(scanStartDet, scanEndDet - windowSamplesDet);
nWin = numel(windowStartsDet);

fprintf('=== Msg1 暴力窗口扫描 ===\n');
fprintf('binFile: %s\n', binFile);
fprintf('Fs: raw=%.3fMHz det=%.3fMHz decim=%d\n', rawFs/1e6, detFs/1e6, decim);
fprintf('Scan: [%.6f, %.6f] sec, window=%.3fms, step=%.3fms, windows=%d\n', ...
    scanStartSec, scanEndSec, windowMs, stepMs, nWin);
fprintf('Preamble set: %s\n', mat2str(preambleSet));

%% =========================
% 3) 预生成参考序列
% =========================
refCache = buildPrachRefCacheLocal(ue, chs, preambleSet);

%% =========================
% 4) 逐窗口暴力扫描
% =========================
rows = repmat(struct( ...
    'window_idx', NaN, ...
    'window_start_sec', NaN, ...
    'best_preamble', NaN, ...
    'best_score', NaN, ...
    'peak_time_sec', NaN, ...
    'start_det_local0', NaN, ...
    'peak_sample_det', NaN), nWin, 1);

for i = 1:nWin
    if mod(i, max(1, floor(nWin/20))) == 0 || i == nWin
        fprintf('  progress: %d/%d\n', i, nWin);
    end
    winStartDet = windowStartsDet(i);
    winStartRaw = winStartDet * decim;
    xRaw = readIQBlockLocal(binFile, winStartRaw, windowSamplesDet * decim);
    xDet = resample(xRaw, 1, decim);

    cand = matchedFilterPrachTimingAllPreamblesFFTLocal(xDet, ue, chs, preambleSet, refCache);
    if isempty(cand)
        rows(i).window_idx = i;
        rows(i).window_start_sec = winStartDet / detFs;
        rows(i).best_preamble = NaN;
        rows(i).best_score = NaN;
        rows(i).peak_time_sec = NaN;
        continue;
    end
    cand = sortrows(cand, 'peak_score', 'descend');
    best = cand(1,:);
    rows(i).window_idx = i;
    rows(i).window_start_sec = winStartDet / detFs;
    rows(i).best_preamble = best.preamble_idx;
    rows(i).best_score = best.peak_score;
    rows(i).start_det_local0 = best.start_det_local0;
    rows(i).peak_sample_det = best.peak_sample_det;
    rows(i).peak_time_sec = (winStartDet + best.peak_sample_det) / detFs;
end

R = struct2table(rows);

if strlength(string(outputCsv)) > 0
    writetable(R, outputCsv);
    fprintf('已写出 CSV: %s\n', outputCsv);
end

%% =========================
% 5) 画图
% =========================
figure('Name', 'Msg1暴力扫-窗口最佳得分', 'Color', 'w');
plot(R.window_start_sec, R.best_score, '-o', 'LineWidth', 1.2, 'MarkerSize', 3);
grid on;
xlabel('窗口起点时间 (s)');
ylabel('窗口最佳 score');
title('Msg1 暴力扫描：每个窗口最佳得分');

figure('Name', 'Msg1暴力扫-窗口最佳 preamble', 'Color', 'w');
scatter(R.window_start_sec, R.best_preamble, 36, R.best_score, 'filled');
grid on;
xlabel('窗口起点时间 (s)');
ylabel('最佳 preamble');
title('Msg1 暴力扫描：每个窗口最佳 preamble（颜色=score）');
cb = colorbar;
cb.Label.String = 'score';

figure('Name', 'Msg1暴力扫-峰值时刻', 'Color', 'w');
scatter(R.peak_time_sec, R.best_score, 36, R.best_preamble, 'filled');
grid on;
xlabel('峰值时间 (s)');
ylabel('score');
title('Msg1 暴力扫描：峰值时间分布（颜色=preamble）');
cb = colorbar;
cb.Label.String = 'preamble';

%% =========================
% 6) 控制台输出
% =========================
fprintf('\n=== Top-%d windows by score ===\n', min(showTopN, height(R)));
R2 = sortrows(R, 'best_score', 'descend');
disp(R2(1:min(showTopN, height(R2)), :));

%% ===== local helpers =====
function cache = buildPrachRefCacheLocal(ue, chsBase, preambleSet)
cache.ref = cell(64,1);
cache.len = zeros(64,1);
cache.Eref = zeros(64,1);
pset = unique(round(double(preambleSet(:))));
pset = pset(pset >= 0 & pset <= 63);
for k = 1:numel(pset)
    p = pset(k);
    chs = chsBase;
    chs.PreambleIdx = double(p);
    ref = ltePRACH(ue, chs);
    ref = ref(:);
    cache.ref{p+1} = ref;
    cache.len(p+1) = numel(ref);
    cache.Eref(p+1) = sum(abs(ref).^2);
end
end

function candTable = matchedFilterPrachTimingAllPreamblesFFTLocal(xDet, ue, chsBase, preambleSet, refCache)
xDet = xDet(:);
Nx = numel(xDet);
absx2 = abs(xDet).^2;

preamble_idx = [];
peak_score = [];
peak_sample_det = [];
start_det_local0 = [];

for k = 1:numel(preambleSet)
    p = double(preambleSet(k));
    cidx = p + 1;
    ref = refCache.ref{cidx};
    if isempty(ref), continue; end
    L = refCache.len(cidx);
    if Nx < L, continue; end
    Er = refCache.Eref(cidx);

    mf = conj(flipud(ref));
    y = conv(xDet, mf);
    validIdx = L:Nx;
    yv = y(validIdx);
    Ex = filter(ones(L,1), 1, absx2);
    ExValid = Ex(validIdx);
    score = abs(yv).^2 ./ max(ExValid * Er, eps);
    [sMax, idxLocal] = max(score);
    kPeak = validIdx(idxLocal);
    preamble_idx(end+1,1) = p; %#ok<AGROW>
    peak_score(end+1,1) = sMax; %#ok<AGROW>
    peak_sample_det(end+1,1) = kPeak - 1; %#ok<AGROW>
    start_det_local0(end+1,1) = kPeak - L; %#ok<AGROW>
end

if isempty(preamble_idx)
    candTable = table([], [], [], [], 'VariableNames', {'preamble_idx','peak_score','peak_sample_det','start_det_local0'});
else
    candTable = table(preamble_idx, peak_score, peak_sample_det, start_det_local0);
end
end

function x = readIQBlockLocal(filename, startComplexSample, numComplexSamplesToRead)
fid = fopen(filename, 'rb');
if fid < 0, error('无法打开文件: %s', filename); end
cleaner = onCleanup(@() fclose(fid));
fseek(fid, startComplexSample * 8, 'bof');
raw = fread(fid, [2, numComplexSamplesToRead], 'float32=>double');
if size(raw,2) ~= numComplexSamplesToRead
    error('读取样点数不足。');
end
x = complex(raw(1,:), raw(2,:)).';
end
