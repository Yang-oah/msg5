function plotMsg3FailureDiag(binFile, rawFs, detFs, decim, ue_msg3, ...
    msg1TimeSec, msg3Frame, msg3Sf, msg3DelayMs, msg3RbStart, msg3RbCount, ...
    tcRnti, ncellid, cshiftBase, cs, searchHalfMs, dmrsCorrMode)
% plotMsg3FailureDiag  Visualise Msg3 DMRS correlation vs timing offset.
%
% Use this when Auto_Decode_Msg3.m fails (decode_ok=false). The plot shows
% whether a genuine PUSCH signal exists at the expected time-frequency
% position, identifying the nature of the failure:
%
%   Flat correlation across all offsets  -> Msg3 absent or parameters wrong
%   Clear peak but CRC fails             -> signal present, decoder mismatch
%
% INPUTS
%   binFile        - path to float32 IQ .bin file
%   rawFs          - raw capture sampling rate (Hz), e.g. 30.72e6
%   detFs          - detection sampling rate (Hz), e.g. 15.36e6
%   decim          - decimation factor (rawFs / detFs)
%   ue_msg3        - LTE UE struct (NULRB, DuplexMode, NFrame, NSubframe)
%   msg1TimeSec    - Msg1 anchor time in IQ domain (s from file start)
%   msg3Frame      - LTE frame number of Msg3 (from MAC log)
%   msg3Sf         - LTE subframe number of Msg3 (from MAC log)
%   msg3DelayMs    - nominal Msg1->Msg3 delay in ms (typically 11)
%   msg3RbStart    - Msg3 resource block start index
%   msg3RbCount    - number of resource blocks
%   tcRnti         - TC-RNTI (integer)
%   ncellid        - Physical Cell ID (0-503)
%   cshiftBase     - n_DMRS_1 base cyclic shift (0-7)
%   cs             - cyclic_shift_2_for_drms (0-7)
%   searchHalfMs   - half-width of timing scan in ms  [default: 0.5]
%   dmrsCorrMode   - 'coherent'|'noncoherent'|'hybrid' [default: 'hybrid']
%
% EXAMPLE
%   plotMsg3FailureDiag(binFile, 30.72e6, 15.36e6, 2, ue, ...
%       7.499, 145, 2, 11, 2, 1, hex2dec('0C90'), 0, 1, 0);

if nargin < 16 || isempty(searchHalfMs),  searchHalfMs = 0.5;     end
if nargin < 17 || isempty(dmrsCorrMode),  dmrsCorrMode = 'hybrid'; end

sf_det = detFs / 1000;

%% --- Compute nominal Msg3 IQ position ---
msg3NominalSec    = msg1TimeSec + msg3DelayMs * 1e-3;
msg3EstDet        = round(msg3NominalSec * detFs);
searchHalfSamples = round(searchHalfMs * 1e-3 * detFs);
deltaVec          = -searchHalfSamples : 8 : searchHalfSamples;
nDelta            = numel(deltaVec);

%% --- Load IQ covering full search range + guard ---
guard        = round(sf_det);
startDetLoad = max(0, msg3EstDet - searchHalfSamples - guard);
lenDetLoad   = round(sf_det) + 2 * searchHalfSamples + 2 * guard;

fileInfo = dir(binFile);
if isempty(fileInfo)
    error('plotMsg3FailureDiag: file not found: %s', binFile);
end
totalRaw = floor(fileInfo.bytes / 8);
startRaw = startDetLoad * decim;
lenRaw   = min(lenDetLoad * decim, totalRaw - startRaw);
if lenRaw <= 0
    error('plotMsg3FailureDiag: search region is outside the file boundaries.');
end

fprintf('[Msg3Diag] Loading IQ: detOffset=[%d, %d]  (%d raw samples)\n', ...
    startDetLoad, startDetLoad + lenDetLoad, lenRaw);
xRaw = readIQBlock(binFile, startRaw, lenRaw);
xDet = resample(xRaw, 1, decim);

%% --- Build DMRS reference ---
ue_d           = ue_msg3;
ue_d.NFrame    = mod(msg3Frame, 1024);
ue_d.NSubframe = mod(msg3Sf, 10);

pusch              = struct();
pusch.NLayers      = 1;
pusch.OrthCover    = 'Off';
pusch.PRBSet       = (msg3RbStart : msg3RbStart + msg3RbCount - 1).';
pusch.RV           = 0;
pusch.Modulation   = 'QPSK';
pusch.NTurboDecIts = 1;
pusch.Hopping      = 'Group';
pusch.NCellID      = ncellid;
pusch.RNTI         = tcRnti;
pusch.NDI          = 1;
pusch.CyclicShift  = mod(cshiftBase + cs, 8);

try
    dmrsRef = ltePUSCHDRS(ue_d, pusch);
catch ME
    error('plotMsg3FailureDiag: ltePUSCHDRS failed — %s', ME.message);
end
if isempty(dmrsRef)
    error('plotMsg3FailureDiag: ltePUSCHDRS returned empty — check ue/pusch parameters.');
end

%% --- Scan DMRS correlation vs delta ---
corrVec = nan(nDelta, 1);
for k = 1:nDelta
    delta    = deltaVec(k);
    detStart = msg3EstDet + delta - startDetLoad + 1;   % local 1-based
    detEnd   = detStart + round(sf_det) - 1;
    if detStart < 1 || detEnd > numel(xDet); continue; end

    rxSf = xDet(detStart : detEnd);
    try
        rxGrid = lteOFDMDemodulate(ue_d, rxSf);
        dmrsInd = ltePUSCHDRSIndices(ue_d, pusch);
        if isempty(dmrsInd) || max(dmrsInd) > numel(rxGrid); continue; end
        corrVec(k) = dmrsCorrMetric(dmrsRef, rxGrid(dmrsInd), dmrsCorrMode);
    catch
    end
end

%% --- Figure ---
deltaMs   = deltaVec / detFs * 1e3;
validMask = isfinite(corrVec);

figure('Name', 'Msg3 Failure Diag — DMRS Correlation vs Timing Offset', ...
    'Color', 'w', 'Position', [80 80 960 420]);

plot(deltaMs(validMask), corrVec(validMask), 'o-', ...
    'Color', [0.85 0.33 0.10], 'LineWidth', 1.3, 'MarkerSize', 4, ...
    'DisplayName', sprintf('DMRS corr (%s)', dmrsCorrMode));
hold on;

bestCorr    = NaN;
bestDeltaMs = NaN;
if any(validMask)
    [bestCorr, bestK] = max(corrVec(validMask));
    bestDeltaMs       = deltaMs(validMask);
    bestDeltaMs       = bestDeltaMs(bestK);
    plot(bestDeltaMs, bestCorr, 'rv', 'MarkerSize', 10, 'LineWidth', 2, ...
        'DisplayName', sprintf('Best  corr=%.4f  delta=%+.3f ms', bestCorr, bestDeltaMs));
end

xline(0,    '--k', 'LineWidth', 1.3, 'DisplayName', 'Nominal Msg3 (delta=0)');
yline(0.10, ':b',  'LineWidth', 1.2, 'DisplayName', 'Low credibility (0.10)');
yline(0.60, ':g',  'LineWidth', 1.2, 'DisplayName', 'Good correlation (0.60)');

grid on; ylim([0 1]);
xlabel('Timing offset \delta (ms, relative to nominal Msg3 position)');
ylabel('DMRS correlation score');
title(sprintf('Msg3 DMRS Correlation Scan  [RNTI=0x%04X  NCellID=%d  RB=[%d,+%d)  CShift=%d+%d]', ...
    tcRnti, ncellid, msg3RbStart, msg3RbCount, cshiftBase, cs), 'Interpreter', 'none');
legend('Location', 'best');

%% --- Console summary ---
fprintf('[Msg3Diag] Scanned %d offsets, %d valid.\n', nDelta, sum(validMask));
if ~any(validMask)
    fprintf('[Msg3Diag] RESULT: No valid offsets — check IQ range or LTE parameters.\n');
elseif bestCorr < 0.10
    fprintf('[Msg3Diag] RESULT: Peak corr=%.4f < 0.10 — Msg3 absent or severely misaligned.\n', bestCorr);
    fprintf('[Msg3Diag]   Suggestions: verify msg1TimeSec, msg3DelayMs, RB assignment, NCellID.\n');
elseif bestCorr < 0.60
    fprintf('[Msg3Diag] RESULT: Peak corr=%.4f (moderate) at delta=%+.3f ms.\n', bestCorr, bestDeltaMs);
    fprintf('[Msg3Diag]   Signal may exist. Try NCellID sweep or cshiftBase variants.\n');
else
    fprintf('[Msg3Diag] RESULT: Peak corr=%.4f (good) at delta=%+.3f ms — DMRS aligned.\n', bestCorr, bestDeltaMs);
    fprintf('[Msg3Diag]   CRC failure is likely a decoder parameter issue: check TBS, RV, Hopping mode.\n');
end
end
