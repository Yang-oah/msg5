function modStr = getMsg3ModulationFromMcs(mcs)
% getMsg3ModulationFromMcs  Map PUSCH MCS index to LTE Toolbox modulation string.
%
%   modStr = getMsg3ModulationFromMcs(mcs)
%
%   Implements 3GPP TS 36.213 Table 8.6.1-1 (PUSCH MCS table).
%   MCS 0-10:  QPSK   (Qm = 2)
%   MCS 11-20: 16QAM  (Qm = 4)
%   MCS 21-28: 64QAM  (Qm = 6)
%   MCS 29-31: reserved; returns 'QPSK' as safe fallback.
%
%   Msg3 from a RAR UL grant is almost always MCS 0-10 (QPSK) due to
%   coverage constraints, but the full table is supported.
%
%   Input
%     mcs    - MCS index (integer 0-31)
%
%   Output
%     modStr - modulation string accepted by LTE Toolbox:
%              'QPSK', '16QAM', or '64QAM'

validateattributes(mcs, {'numeric'}, {'scalar','integer','nonneg','<=',31}, ...
    'getMsg3ModulationFromMcs', 'mcs');

if mcs <= 10
    modStr = 'QPSK';
elseif mcs <= 20
    modStr = '16QAM';
elseif mcs <= 28
    modStr = '64QAM';
else
    % MCS 29-31 are reserved in Table 8.6.1-1; QPSK is the safe fallback
    warning('getMsg3ModulationFromMcs: MCS %d is reserved; defaulting to QPSK', mcs);
    modStr = 'QPSK';
end
end
