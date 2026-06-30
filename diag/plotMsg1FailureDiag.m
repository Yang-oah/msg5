function plotMsg1FailureDiag(binFile, rawFs, detFs, decim, ue, chs, ...
    preamble_idx, expectedTimeSec, searchWindowSec, hitScoreThresh)
% plotMsg1FailureDiag  Visualize PRACH matched-filter output around an expected Msg1 position.
%
% Use this when Msg1 detection returns no candidates or only weak ones.
% The plot proves (or disproves) the presence of a PRACH correlation peak
% at the expected time-frequency position.
%
% INPUTS
%   binFile          - path to the float32 IQ .bin file
%   rawFs            - raw capture sampling rate (Hz), e.g. 30.72e6
%   detFs            - detection sampling rate (Hz), e.g. 15.36e6
%   decim            - decimation factor (rawFs / detFs)
%   ue               - LTE UE struct (NULRB, DuplexMode, NFrame, NSubframe)
%   chs              - PRACH channel struct (Format, SeqIdx, CyclicShiftIdx,
%                      HighSpeed, FreqOffset); PreambleIdx is set internally
%   preamble_idx     - preamble index to correlate against (0-63)
%   expectedTimeSec  - expected Msg1 IQ arrival time (seconds from file start)
%   searchWindowSec  - half-width of search window around expectedTimeSec (s)
%                      [default: 0.05]
%   hitScoreThresh   - detection threshold drawn on plot  [default: 0.005]
%
% EXAMPLE
%   plotMsg1FailureDiag(binFile, 30.72e6, 15.36e6, 2, ue, chs, 42, 7.5);

if nargin < 9  || isempty(searchWindowSec), searchWindowSec = 0.05;  end
if nargin < 10 || isempty(hitScoreThresh),  hitScoreThresh  = 0.005; end

%% --- Load IQ segment around expected time ---
fileInfo = dir(binFile);
if isempty(fileInfo)
    error('plotMsg1FailureDiag: file not found: %s', binFile);
end
totalRawSamples = floor(fileInfo.bytes / 8);
totalSec        = totalRawSamples / rawFs;

t0       = max(0, expectedTimeSec - searchWindowSec);
t1       = min(totalSec - 1/rawFs, expectedTimeSec + searchWindowSec);
startRaw = round(t0 * rawFs);
lenRaw   = min(round((t1 - t0) * rawFs), totalRawSamples - startRaw);

fprintf('[Msg1Diag] Loading IQ: t=[%.4f, %.4f] s  (%d raw samples)\n', t0, t1, lenRaw);
xRaw = readIQBlock(binFile, startRaw, lenRaw);
xDet = resample(xRaw, 1, decim);
Nx   = numel(xDet);

%% --- Generate PRACH reference for the target preamble ---
chs_p             = chs;
chs_p.PreambleIdx = double(preamble_idx);
ref  = ltePRACH(ue, chs_p);
ref  = ref(:);
L    = numel(ref);
Eref = sum(abs(ref).^2);

if Nx < L
    error('plotMsg1FailureDiag: search window (%.3f s each side) is shorter than one PRACH template (%d samples). Increase searchWindowSec.', ...
        searchWindowSec, L);
end

%% --- FFT-based matched filter ---
Nfft   = 2^nextpow2(Nx + L - 1);
mf     = conj(flipud(ref));
Y      = ifft(fft(xDet, Nfft) .* fft(mf, Nfft));
yValid = Y(L:Nx);

% Sliding energy normalisation (same window length as template)
absx2   = abs(xDet).^2;
Ex      = filter(ones(L,1), 1, absx2);
ExValid = Ex(L:Nx);
score   = abs(yValid).^2 ./ max(ExValid * Eref, eps);

%% --- Time axis (global seconds from file start) ---
detStart0 = floor(startRaw / decim);
validDet0 = detStart0 + (L-1 : Nx-1);   % 0-based global det indices
timeSec   = validDet0 / detFs;

[peakScore, peakLocal] = max(score);
peakTimeSec = timeSec(peakLocal);

%% --- Figure ---
figure('Name', sprintf('Msg1 Failure Diag — preamble %d', preamble_idx), ...
    'Color', 'w', 'Position', [80 80 960 400]);

plot(timeSec, score, 'Color', [0.00 0.45 0.74], 'LineWidth', 1.2, ...
    'DisplayName', 'MF score');
hold on;

plot(peakTimeSec, peakScore, 'rv', 'MarkerSize', 9, 'LineWidth', 1.8, ...
    'DisplayName', sprintf('Peak %.5f @ %.5f s', peakScore, peakTimeSec));

xline(expectedTimeSec, '--k', 'LineWidth', 1.4, ...
    'DisplayName', sprintf('Expected t=%.4f s', expectedTimeSec));

yline(hitScoreThresh, ':r', 'LineWidth', 1.3, ...
    'DisplayName', sprintf('Threshold %.4g', hitScoreThresh));

grid on;
xlabel('Time (s from file start)');
ylabel('Normalised MF score  |<ref,rx>|^2 / (E_{ref} E_x)');
title(sprintf('PRACH MF Correlation — preamble %d  [SeqIdx=%d  CShiftIdx=%d  FreqOffset=%d]', ...
    preamble_idx, chs.SeqIdx, chs.CyclicShiftIdx, chs.FreqOffset), 'Interpreter', 'none');
legend('Location', 'northeast');

%% --- Console summary ---
dt_ms = (peakTimeSec - expectedTimeSec) * 1e3;
fprintf('[Msg1Diag] Peak: score=%.6f  t=%.6f s  dt=%+.3f ms\n', peakScore, peakTimeSec, dt_ms);
if peakScore < hitScoreThresh
    fprintf('[Msg1Diag] RESULT: No credible PRACH peak found (peak < threshold).\n');
    fprintf('[Msg1Diag]   Check: correct preamble_idx? SeqIdx/CyclicShiftIdx match eNB? FreqOffset correct?\n');
elseif abs(dt_ms) > searchWindowSec * 1e3 * 0.8
    fprintf('[Msg1Diag] RESULT: Peak exists but is near window edge — widen searchWindowSec or adjust expectedTimeSec.\n');
else
    fprintf('[Msg1Diag] RESULT: Peak above threshold but detection failed — check hitScoreMin / timing tolerance.\n');
end
end
