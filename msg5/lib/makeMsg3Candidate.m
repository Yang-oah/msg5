function candidate = makeMsg3Candidate(cfg, overrides)
% makeMsg3Candidate  Build a Msg3 decode candidate struct with LTE ue/chs.
%
%   candidate = makeMsg3Candidate(cfg)
%   candidate = makeMsg3Candidate(cfg, overrides)
%
%   Constructs LTE UE and PUSCH channel structs for one Msg3 decode attempt.
%   Fields come from cfg; any field in overrides replaces the cfg default.
%
%   Inputs
%     cfg       - config struct from buildMsg3ManualConfig()
%     overrides - optional struct with any subset of:
%                   .ncellID        physical cell ID  (default: cfg.NCellID)
%                   .rbStart        RB start index    (default: cfg.msg3.rbStart)
%                   .rbCount        RB count          (default: cfg.msg3.rbCount)
%                   .cyclicShift    n_DMRS_1          (default: cfg.dmrs.cyclicShift)
%                   .dynCyclicShift n_DMRS_2          (default: cfg.dmrs.dynCyclicShift)
%                   .seqGroup       groupAssignPUSCH  (default: cfg.dmrs.seqGroup)
%                   .rv             redundancy version (default: cfg.decode.rvCandidates(1))
%                   .shortened      0/1 SRS-shortened  (default: 0)
%                   .phyHop         'Off'|'Inter-subframe' (default: 'Off')
%                   .modulation     override MCS-derived modulation string
%
%   Output
%     candidate.ue   - LTE UE config struct
%     candidate.chs  - LTE PUSCH channel struct
%     candidate.meta - scalar-field struct for logging

if nargin < 2
    overrides = struct();
end

ncellID        = pick(overrides, 'ncellID',        cfg.NCellID);
rbStart        = pick(overrides, 'rbStart',        cfg.msg3.rbStart);
rbCount        = pick(overrides, 'rbCount',        cfg.msg3.rbCount);
cyclicShift    = pick(overrides, 'cyclicShift',    cfg.dmrs.cyclicShift);
dynCyclicShift = pick(overrides, 'dynCyclicShift', cfg.dmrs.dynCyclicShift);
seqGroup       = pick(overrides, 'seqGroup',       cfg.dmrs.seqGroup);
nsubframe      = pick(overrides, 'nsubframe',      cfg.msg3.subframe);
rv             = pick(overrides, 'rv',             cfg.decode.rvCandidates(1));
shortened      = pick(overrides, 'shortened',      0);
phyHop         = pick(overrides, 'phyHop',        'Off');
hopping        = pick(overrides, 'hopping',       'Group'); % DMRS group hopping; 'Group'=standard LTE default

if isfield(overrides, 'modulation') && ~isempty(overrides.modulation)
    modulation = overrides.modulation;
elseif isfield(cfg.msg3, 'modulation') && ~isempty(cfg.msg3.modulation)
    modulation = cfg.msg3.modulation;
else
    modulation = getMsg3ModulationFromMcs(cfg.msg3.mcs);
end

% LTE UE struct
ue.NULRB       = cfg.NULRB;
ue.DuplexMode  = cfg.duplexMode;
ue.NCellID     = ncellID;
ue.RNTI        = cfg.RNTI;   % required by ltePUSCHDecode for descrambling; defaults to 1 if omitted
ue.NFrame      = cfg.msg3.frame;
ue.NSubframe   = nsubframe;
ue.SeqGroup    = seqGroup;
ue.CyclicShift = cyclicShift;
ue.NTxAnts     = 1;
ue.CyclicPrefixUL = 'Normal';   % match baseline ue_try; affects SC-FDMA symbol layout
ue.Shortened      = shortened;  % SRS shortening must be on the UE struct (the one passed
                                 % to ltePUSCHDecode), not only on chs — baseline sets ue_try.Shortened
ue.Hopping        = hopping;    % DMRS sequence group hopping: 'Group' (standard LTE default,
                                 % most eNBs) or 'Off'. Controls cell-specific PRS f_gh(n_s);
                                 % wrong value → corr≈0.3 for all NSubframes.

% LTE PUSCH channel struct
rbEnd = rbStart + rbCount - 1;
if rbEnd >= cfg.NULRB
    error('makeMsg3Candidate: rbStart=%d + rbCount=%d exceeds NULRB=%d', ...
        rbStart, rbCount, cfg.NULRB);
end
chs.PRBSet         = (rbStart : rbEnd).';
chs.Modulation     = modulation;
chs.NLayers        = 1;
chs.RV             = rv;
chs.Shortened      = shortened;
chs.CyclicShift    = cyclicShift;
chs.DynCyclicShift = dynCyclicShift;
chs.Hopping        = phyHop;
chs.NTurboDecIts   = 12;   % match old Auto_Decode_Msg3.m; default 5 may be too low

meta.ncellID        = ncellID;
meta.rbStart        = rbStart;
meta.rbCount        = rbCount;
meta.cyclicShift    = cyclicShift;
meta.dynCyclicShift = dynCyclicShift;
meta.seqGroup       = seqGroup;
meta.nsubframe      = nsubframe;
meta.rv             = rv;
meta.shortened      = shortened;
meta.phyHop         = phyHop;
meta.hopping        = hopping;
meta.modulation     = modulation;

candidate.ue   = ue;
candidate.chs  = chs;
candidate.meta = meta;
end

function v = pick(s, field, default)
if isfield(s, field) && ~isempty(s.(field))
    v = s.(field);
else
    v = default;
end
end
