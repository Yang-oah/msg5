function cpLen = getLteUlCpLength(ue, symbolIdx)
% getLteUlCpLength  Return the LTE uplink SC-FDMA cyclic prefix length.
%
%   cpLen = getLteUlCpLength(ue, symbolIdx)
%
%   Normal-CP LTE FDD uplink: 14 symbols per subframe.
%   Symbols 0 and 7 (first symbol of each 0.5 ms slot) carry an extended CP;
%   all other symbols carry a normal CP.
%
%     Extended CP (symbols 0, 7):  160 samples at 30.72 MHz  -> 80 at 15.36 MHz
%     Normal CP   (symbols 1-6, 8-13): 144 samples at 30.72 MHz -> 72 at 15.36 MHz
%
%   This function tries lteSCFDMAInfo (LTE Toolbox) first for the
%   authoritative value, then falls back to the analytic scaling formula.
%
%   Inputs
%     ue        - LTE UE config struct with at minimum:
%                   .NULRB        (e.g. 50 for 10 MHz)
%                   .DuplexMode   ('FDD' or 'TDD', default 'FDD')
%                 Optional:
%                   .SamplingRate (Hz; if absent, derived from NULRB)
%                   .CyclicPrefix ('Normal' or 'Extended', default 'Normal')
%     symbolIdx - SC-FDMA symbol index within the subframe (0-based, 0 to 13)
%
%   Output
%     cpLen - cyclic prefix length in samples at the active sampling rate

if symbolIdx < 0 || symbolIdx > 13
    error('getLteUlCpLength: symbolIdx must be 0-13, got %d', symbolIdx);
end

isExtended = (symbolIdx == 0 || symbolIdx == 7);

% Determine sampling rate
if isfield(ue, 'SamplingRate') && isfinite(ue.SamplingRate) && ue.SamplingRate > 0
    Fs = ue.SamplingRate;
else
    Fs = lteNulrbToFs(ue.NULRB);
end

% Extended-CP mode: all symbols have equal CP
cpMode = 'Normal';
if isfield(ue, 'CyclicPrefix')
    cpMode = ue.CyclicPrefix;
end
if strcmpi(cpMode, 'Extended')
    cpLen = round(512 * Fs / 30.72e6);
    return;
end

% Try LTE Toolbox for authoritative value
try
    info = lteSCFDMAInfo(ue);
    if isfield(info, 'CyclicPrefixLengths') && numel(info.CyclicPrefixLengths) >= 14
        cpLen = info.CyclicPrefixLengths(symbolIdx + 1);
        return;
    end
catch
end

% Analytic fallback: scale 30.72 MHz reference lengths
LTE_FUNDAMENTAL_FS = 30.72e6;
if isExtended
    cpLen = round(160 * Fs / LTE_FUNDAMENTAL_FS);
else
    cpLen = round(144 * Fs / LTE_FUNDAMENTAL_FS);
end
end

% ---- local helper --------------------------------------------------------
function Fs = lteNulrbToFs(nULRB)
% Standard LTE sampling rates per NULRB (3GPP 36.211)
switch nULRB
    case 6,   Fs = 1.92e6;
    case 15,  Fs = 3.84e6;
    case 25,  Fs = 7.68e6;
    case 50,  Fs = 15.36e6;
    case 75,  Fs = 23.04e6;
    case 100, Fs = 30.72e6;
    otherwise
        stds  = [6 15 25 50 75 100];
        rates = [1.92 3.84 7.68 15.36 23.04 30.72] * 1e6;
        [~, i] = min(abs(stds - nULRB));
        Fs = rates(i);
        warning('getLteUlCpLength: non-standard NULRB=%d, using Fs=%.3f MHz', ...
            nULRB, Fs/1e6);
end
end
