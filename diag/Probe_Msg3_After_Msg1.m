% Probe_Msg3_After_Msg1.m
% 用途：
%   不依赖 Msg3 summary / decode 结果，
%   直接从 Msg1 锚点出发，在 “Msg1 后若干 ms” 的范围内做原始 IQ 探测。
%
% 适用场景：
%   - 想判断 “Msg1 位置不对” 还是 “Msg3 解码参数不对”
%   - 当前 Msg3 根本没解出来，无法依赖 auto_msg3_summary.csv
%
% 输出：
%   1) 相对 Msg1 后多少 ms 的窗口能量曲线
%   2) 相对 Msg1 后多少 ms 的峰均比曲线
%   3) Top-N 候选 delay 列表

clear; clc;

%% =========================
% 1) 用户输入区
% =========================
binFile = '';
msg1Csv = '';

% 若已知 Msg1 时间，可直接手填（秒）；设为 NaN 则从 msg1Csv 里选
msg1TimeSecManual = NaN;

% 从 msg1Csv 自动选点时使用
targetPreambleIdx = 18;
targetOccurrenceRank = 1;   % 同一 preamble 下按 hit_score 降序取第几条

rawFs = 30.72e6;
detFs = 30.72e6;
decim = 1;

ue = struct();
ue.NULRB      = 100;
ue.DuplexMode = 'FDD';
ue.NFrame     = 0;
ue.NSubframe  = 0;

% 探测区间（相对 Msg1 的毫秒）
probeStartMs = 8.0;
probeEndMs   = 14.0;
probeStepMs  = 0.05;

% 每个探测窗口长度（通常 1ms 子帧是最直观的）
probeWindowMs = 1.0;

showTopN = 20;
outputCsv = '';

if strlength(string(binFile)) == 0
    [f, p] = uigetfile('*.bin', '请选择 IQ bin 文件');
    if isequal(f, 0)
        error('未选择 bin 文件。');
    end
    binFile = fullfile(p, f);
end

if ~isfinite(msg1TimeSecManual)
    if strlength(string(msg1Csv)) == 0
        [f, p] = uigetfile('*.csv', '请选择 msg1.csv');
        if isequal(f, 0)
            error('未选择 msg1 CSV。');
        end
        msg1Csv = fullfile(p, f);
    end
end

%% =========================
% 2) 解析 Msg1 锚点
% =========================
if isfinite(msg1TimeSecManual)
    msg1TimeSec = double(msg1TimeSecManual);
    anchorSource = 'manual';
    anchorInfo = table(msg1TimeSec, 'VariableNames', {'time_sec'});
else
    Tmsg1 = readtable(msg1Csv, 'VariableNamingRule', 'preserve');
    assert(any(strcmp('time_sec', Tmsg1.Properties.VariableNames)), 'msg1.csv 缺少 time_sec');
    assert(any(strcmp('preamble_idx', Tmsg1.Properties.VariableNames)), 'msg1.csv 缺少 preamble_idx');

    pre = double(Tmsg1.preamble_idx);
    hit = pickColOrDefault(Tmsg1, 'hit_score', nan(height(Tmsg1),1));
    timing = pickColOrDefault(Tmsg1, 'timing_score', nan(height(Tmsg1),1));
    rows = find(isfinite(pre) & round(pre) == round(double(targetPreambleIdx)));
    if isempty(rows)
        error('msg1.csv 中没有找到 preamble=%d 的记录。', round(double(targetPreambleIdx)));
    end

    Tsel = Tmsg1(rows, :);
    Tsel.hit_score = hit(rows);
    Tsel.timing_score = timing(rows);
    Tsel = sortrows(Tsel, {'hit_score', 'time_sec'}, {'descend', 'ascend'});
    idx = min(max(1, round(double(targetOccurrenceRank))), height(Tsel));
    anchorInfo = Tsel(idx, :);
    msg1TimeSec = double(anchorInfo.time_sec);
    anchorSource = 'msg1Csv';
end

%% =========================
% 3) 探测参数
% =========================
probeDelayMs = probeStartMs : probeStepMs : probeEndMs;
nProbe = numel(probeDelayMs);
probeWindowSamplesDet = round(detFs * probeWindowMs * 1e-3);
fileInfo = dir(binFile);
assert(~isempty(fileInfo), '找不到文件: %s', binFile);
totalRawSamples = floor(fileInfo.bytes / 8);
totalSec = totalRawSamples / rawFs;

energyMean = nan(nProbe, 1);
energyPeak = nan(nProbe, 1);
peakToAvg = nan(nProbe, 1);
startTimeSec = nan(nProbe, 1);

fprintf('=== Msg3-after-Msg1 原始探测 ===\n');
fprintf('binFile: %s\n', binFile);
fprintf('anchor: %.6f sec (%s)\n', msg1TimeSec, anchorSource);
fprintf('probe range: [%.3f, %.3f] ms, step=%.3f ms, window=%.3f ms\n', ...
    probeStartMs, probeEndMs, probeStepMs, probeWindowMs);
fprintf('Fs: raw=%.3fMHz det=%.3fMHz decim=%d NULRB=%d\n', rawFs/1e6, detFs/1e6, decim, ue.NULRB);

%% =========================
% 4) 逐 delay 探测
% =========================
for i = 1:nProbe
    t0 = msg1TimeSec + probeDelayMs(i) * 1e-3;
    startTimeSec(i) = t0;
    startDet = round(t0 * detFs);
    startRaw = startDet * decim;
    needRaw = probeWindowSamplesDet * decim;

    if startRaw < 0 || (startRaw + needRaw) > totalRawSamples
        continue;
    end

    xRaw = readIQBlockLocal(binFile, startRaw, needRaw);
    xDet = resample(xRaw, 1, decim);
    p = abs(xDet).^2;
    energyMean(i) = mean(p);
    energyPeak(i) = max(p);
    if isfinite(energyMean(i)) && energyMean(i) > 0
        peakToAvg(i) = energyPeak(i) / energyMean(i);
    end
end

R = table(probeDelayMs(:), startTimeSec(:), energyMean, energyPeak, peakToAvg, ...
    'VariableNames', {'delay_ms','start_time_sec','energy_mean','energy_peak','peak_to_avg'});

if strlength(string(outputCsv)) > 0
    writetable(R, outputCsv);
    fprintf('已写出 probe CSV: %s\n', outputCsv);
end

%% =========================
% 5) 画图
% =========================
figure('Name', 'Msg3-after-Msg1 探测能量', 'Color', 'w');
plot(R.delay_ms, R.energy_mean, 'LineWidth', 1.5, 'Color', [0.00 0.45 0.74]); hold on;
[bestEnergy, idxEnergy] = max(R.energy_mean);
if isfinite(bestEnergy)
    plot(R.delay_ms(idxEnergy), bestEnergy, 'ro', 'MarkerSize', 8, 'LineWidth', 1.5);
end
xline(11, '--k', '11ms', 'LineWidth', 1.2);
grid on;
xlabel('相对 Msg1 后的时延 (ms)');
ylabel('窗口平均能量');
title(sprintf('Msg1 后 %.1f~%.1f ms 的原始能量探测', probeStartMs, probeEndMs));

figure('Name', 'Msg3-after-Msg1 峰均比', 'Color', 'w');
plot(R.delay_ms, R.peak_to_avg, 'LineWidth', 1.5, 'Color', [0.85 0.33 0.10]); hold on;
[bestP2A, idxP2A] = max(R.peak_to_avg);
if isfinite(bestP2A)
    plot(R.delay_ms(idxP2A), bestP2A, 'ks', 'MarkerSize', 8, 'LineWidth', 1.5);
end
xline(11, '--k', '11ms', 'LineWidth', 1.2);
grid on;
xlabel('相对 Msg1 后的时延 (ms)');
ylabel('峰均比');
title(sprintf('Msg1 后 %.1f~%.1f ms 的峰均比探测', probeStartMs, probeEndMs));

%% =========================
% 6) 控制台摘要
% =========================
fprintf('\n=== 探测摘要 ===\n');
fprintf('名义 Msg3 延时参考: 11.000 ms\n');
if isfinite(bestEnergy)
    fprintf('最大平均能量位置: %.6f ms (time=%.6f sec), energy=%.6g\n', ...
        R.delay_ms(idxEnergy), R.start_time_sec(idxEnergy), bestEnergy);
end
if isfinite(bestP2A)
    fprintf('最大峰均比位置: %.6f ms (time=%.6f sec), p2a=%.6g\n', ...
        R.delay_ms(idxP2A), R.start_time_sec(idxP2A), bestP2A);
end

R2 = sortrows(R, 'energy_mean', 'descend');
fprintf('\nTop-%d delay by energy_mean:\n', min(showTopN, height(R2)));
disp(R2(1:min(showTopN, height(R2)), :));

%% ===== local helpers =====
function x = pickColOrDefault(T, name, defaultVec)
if any(strcmp(name, T.Properties.VariableNames))
    x = double(T.(name));
else
    x = defaultVec;
end
end

function x = readIQBlockLocal(filename, startComplexSample, numComplexSamplesToRead)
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
