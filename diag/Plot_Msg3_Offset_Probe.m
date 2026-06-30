% Plot_Msg3_Offset_Probe.m
% 作用：
%   读取 auto_msg3_summary.csv，直接在 MATLAB 中显示：
%   1) Msg3 最强相关峰相对 Msg1 后多少 ms
%   2) 该位置对应的相关性 best_corr
%
% 用途：
%   - 如果峰大多仍落在名义 delay（例如 11ms）附近，但 corr 很低，
%     更像 Msg3 参数/解码问题。
%   - 如果峰整体偏离名义 delay 很多，
%     更像 Msg1 锚点 / 时间基准问题。

clear; clc;

%% =========================
% 1) 用户输入区
% =========================
summaryCsv = '';
detFs = 30.72e6;
nominalMsg3DelayMs = 11;   % 若 summary 不含 msg3_delay_ms，则用这个名义值
targetPreambleIdx = [];    % 例如 18；留空表示看全部

if strlength(string(summaryCsv)) == 0
    [f, p] = uigetfile('*.csv', '请选择 auto_msg3_summary.csv');
    if isequal(f, 0)
        error('未选择 summary CSV。');
    end
    summaryCsv = fullfile(p, f);
end

%% =========================
% 2) 读表
% =========================
T = readtable(summaryCsv, 'VariableNamingRule', 'preserve');
if ~isempty(targetPreambleIdx)
    assert(any(strcmp('preamble_idx', T.Properties.VariableNames)), 'summary 缺少 preamble_idx，无法按 preamble 过滤');
    preambleAll = double(T.preamble_idx);
    T = T(isfinite(preambleAll) & round(preambleAll) == round(double(targetPreambleIdx(1))), :);
    if isempty(T)
        error('summary 中没有找到 preamble=%d 的记录。', round(double(targetPreambleIdx(1))));
    end
end

[bestDelta, hasRealDelta] = pickBestDeltaColumn(T);
bestCorr = pickNumericColumn(T, 'best_corr');
if any(strcmp('msg3_delay_ms', T.Properties.VariableNames))
    msg3DelayMs = pickNumericColumn(T, 'msg3_delay_ms');
else
    warning('summary 缺少 msg3_delay_ms，使用 nominalMsg3DelayMs=%.3f ms 作为名义 Msg3 时延。', nominalMsg3DelayMs);
    msg3DelayMs = nominalMsg3DelayMs * ones(height(T),1);
end
seq = pickNumericColumn(T, 'seq');
preamble = pickNumericColumn(T, 'preamble_idx');

probeDeltaMs = bestDelta / detFs * 1e3;
probeOffsetMs = msg3DelayMs + probeDeltaMs;

%% =========================
% 3) 图1：相对 Msg1 时延 vs 相关性
% =========================
figure('Name', 'Msg3相对Msg1时延_vs_corr', 'Color', 'w');
scatter(probeOffsetMs, bestCorr, 40, preamble, 'filled');
grid on;
xlabel('相对 Msg1 的 Msg3 探测位置 (ms)');
ylabel('best\_corr');
title(buildPlotTitle(buildDeltaAwareTitle('Msg3 最强相关峰相对 Msg1 的时延位置', hasRealDelta), targetPreambleIdx));
cb = colorbar;
cb.Label.String = 'preamble\_idx';
if any(isfinite(msg3DelayMs))
    xline(median(msg3DelayMs(isfinite(msg3DelayMs))), '--k', '名义 delay', 'LineWidth', 1.2);
end

%% =========================
% 4) 图2：相对名义 Msg3 起点的偏移分布
% =========================
figure('Name', 'Msg3偏移分布', 'Color', 'w');
histogram(probeDeltaMs, max(10, min(30, nnz(isfinite(probeDeltaMs)))));
grid on;
xlabel('相对名义 Msg3 起点偏移 (ms)');
ylabel('数量');
title(buildPlotTitle(buildDeltaAwareTitle('Msg3 探测偏移分布（0 = 正好落在名义位置）', hasRealDelta), targetPreambleIdx));
xline(0, '--k', 'LineWidth', 1.2);

%% =========================
% 5) 图3：逐事件棒棒图
% =========================
figure('Name', '逐事件Msg3偏移', 'Color', 'w');
n = height(T);
x = 1:n;
for i = 1:n
    if isfinite(probeDeltaMs(i))
        plot([x(i) x(i)], [0 probeDeltaMs(i)], '-', 'Color', [0.3 0.5 0.8], 'LineWidth', 1.5); hold on;
    end
end
scatter(x, probeDeltaMs, 48, bestCorr, 'filled');
grid on;
yline(0, '--k', 'LineWidth', 1.2);
xlabel('事件序号');
ylabel('相对名义 Msg3 起点偏移 (ms)');
title(buildPlotTitle(buildDeltaAwareTitle('逐事件 Msg3 偏移（颜色=best\_corr）', hasRealDelta), targetPreambleIdx));
labels = strings(n,1);
for i = 1:n
    labels(i) = sprintf('S%d/P%d', safeRound(seq(i)), safeRound(preamble(i)));
end
xticks(x);
xticklabels(labels);
xtickangle(45);
cb = colorbar;
cb.Label.String = 'best\_corr';

%% =========================
% 6) 控制台摘要
% =========================
fprintf('=== Msg3 时延探测摘要 ===\n');
fprintf('summaryCsv: %s\n', summaryCsv);
if ~isempty(targetPreambleIdx)
    fprintf('targetPreambleIdx: %d\n', round(double(targetPreambleIdx(1))));
end
fprintf('detFs: %.3f MHz\n', detFs/1e6);
fprintf('delta来源: %s\n', ternary(hasRealDelta, 'summary中的真实delta列', 'summary缺少delta列，按0样点退化处理'));
fprintf('probeDeltaMs median / maxAbs: %.6f / %.6f\n', ...
    median(probeDeltaMs(isfinite(probeDeltaMs))), max(abs(probeDeltaMs(isfinite(probeDeltaMs)))));
fprintf('probeOffsetMs median: %.6f\n', median(probeOffsetMs(isfinite(probeOffsetMs))));
fprintf('bestCorr median / max: %.6f / %.6f\n', ...
    median(bestCorr(isfinite(bestCorr))), max(bestCorr(isfinite(bestCorr))));

topN = min(15, n);
[~, ord] = sort(bestCorr, 'descend', 'MissingPlacement', 'last');
disp(table(seq(ord(1:topN)), preamble(ord(1:topN)), msg3DelayMs(ord(1:topN)), ...
    probeDeltaMs(ord(1:topN)), probeOffsetMs(ord(1:topN)), bestCorr(ord(1:topN)), ...
    'VariableNames', {'seq','preamble','nominal_delay_ms','delta_ms','probe_offset_ms','best_corr'}));

%% ===== local helpers =====
function x = pickNumericColumn(T, name)
assert(any(strcmp(name, T.Properties.VariableNames)), '缺少列: %s', name);
x = double(T.(name));
end

function [x, hasRealDelta] = pickBestDeltaColumn(T)
hasRealDelta = false;
if any(strcmp('best_decode_delta', T.Properties.VariableNames))
    x = double(T.best_decode_delta);
    if any(isfinite(x))
        hasRealDelta = true;
        return;
    end
end
if any(strcmp('best_delta', T.Properties.VariableNames))
    x = double(T.best_delta);
    if any(isfinite(x))
        hasRealDelta = true;
        return;
    end
end
warning('summary 缺少 best_delta/best_decode_delta，退化为 delta=0 样点，仅展示名义 Msg3 时延位置。');
x = zeros(height(T), 1);
end

function v = safeRound(x)
if ~isfinite(x), v = -1; else, v = round(x); end
end

function txt = buildPlotTitle(baseTitle, targetPreambleIdx)
if isempty(targetPreambleIdx)
    txt = baseTitle;
else
    txt = sprintf('%s（仅 preamble=%d）', baseTitle, round(double(targetPreambleIdx(1))));
end
end

function txt = buildDeltaAwareTitle(baseTitle, hasRealDelta)
if hasRealDelta
    txt = baseTitle;
else
    txt = [baseTitle '（delta缺失，按0样点退化）'];
end
end

function out = ternary(cond, a, b)
if cond
    out = a;
else
    out = b;
end
end
