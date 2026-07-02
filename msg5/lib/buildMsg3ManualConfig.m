function cfg = buildMsg3ManualConfig()
% buildMsg3ManualConfig  Return a fully-documented Msg3 decoder config struct
%                        with all fields set to sensible defaults.
%
% After calling, override the required fields and pass to decodeMsg3ManualConfig:
%
%   cfg = buildMsg3ManualConfig();
%   cfg.binFile           = 'path/to/capture.bin';
%   cfg.rawFs             = 30.72e6;
%   cfg.detFs             = 15.36e6;
%   cfg.NULRB             = 50;
%   cfg.NCellID           = 153;
%   cfg.RNTI              = 0x0C90;
%   cfg.msg1.preambleIdx  = 38;
%   cfg.msg1.timeSec      = 2.4553;   % from Stage A CSV: time_sec column
%   cfg.msg3.frame        = 145;
%   cfg.msg3.subframe     = 2;
%   cfg.rar.taCmd         = 48;
%   cfg.msg3.mcs          = 0;
%   cfg.msg3.rbStart      = 2;
%   cfg.msg3.rbCount      = 1;
%   result = decodeMsg3ManualConfig(cfg);

% ---- Radio parameters (required) ----------------------------------------
cfg.binFile    = '';         % path to float32 IQ binary
cfg.rawFs      = 30.72e6;   % capture sampling rate (Hz)
cfg.detFs      = 15.36e6;   % detection / demodulation rate (Hz)
cfg.NULRB      = 50;        % uplink RB count: 25=5MHz, 50=10MHz, 100=20MHz
cfg.duplexMode = 'FDD';     % 'FDD' or 'TDD'

% ---- Cell identity (required) --------------------------------------------
cfg.NCellID = 0;            % physical cell ID (0-503); used for DMRS generation

% ---- UE identity (required) ----------------------------------------------
cfg.RNTI = 0;               % TC-RNTI assigned in RAR (decimal)

% ---- Msg1 anchor (required) ----------------------------------------------
cfg.msg1.preambleIdx = 0;   % PRACH preamble index (0-63)
cfg.msg1.timeSec     = NaN; % IQ-domain Msg1 anchor time in seconds
                             % (use time_sec from Stage A CSV output)

% ---- Msg3 schedule (required) --------------------------------------------
cfg.msg3.frame    = 0;      % SFN of Msg3 subframe
cfg.msg3.subframe = 0;      % subframe index (0-9) of Msg3
cfg.msg3.delayMs  = 11;     % nominal RAR->Msg3 delay in ms (typically 11)

% ---- RAR UL grant (required) ---------------------------------------------
cfg.rar.taCmd    = 0;       % Timing Advance Command field (11-bit, 0-1282)
                             % NTA = taCmd * 16 * Ts  (3GPP 36.213 Sec 4.2.3)
cfg.rar.riv      = NaN;     % optional: 10-bit RIV from RAR UL grant
                             % if finite, rbStart/rbCount are derived via
                             % decodeRivToRbAlloc(); manual values are ignored
cfg.msg3.mcs     = 0;       % MCS index (0-28) from RAR UL grant
                             % determines modulation order and TBS candidate
cfg.msg3.rbStart = 0;       % resource block start (used when rar.riv is NaN)
cfg.msg3.rbCount = 1;       % number of consecutive RBs (used when rar.riv is NaN)

% ---- DMRS configuration --------------------------------------------------
cfg.dmrs.seqGroup       = 0; % groupAssignmentPUSCH / Delta_SS (0-29)
cfg.dmrs.cyclicShift    = 0; % n_DMRS_1: base cyclic shift from SIB2 (0-7)
cfg.dmrs.dynCyclicShift = 0; % n_DMRS_2: dynamic cyclic shift from DCI (0-7)

% ---- PRACH format (for timing compensation) ------------------------------
cfg.prach.format = 0;       % PRACH format 0-3; determines CP/preamble length

% ---- CFO estimation ------------------------------------------------------
cfg.cfo.mode         = 'dmrs_first'; % estimation mode:
                                      %   'dmrs_first' - CP coarse, then DMRS fine sweep (default)
                                      %   'cp_only'    - CP autocorrelation only
                                      %   'manual'     - use cfo.manualHz
                                      %   'none'       - no CFO correction
cfg.cfo.manualHz     = 0;            % Hz; only used when mode='manual'
cfg.cfo.coarseSpanHz = 2000;         % +/-Hz for coarse DMRS sweep
cfg.cfo.coarseStepHz = 100;
cfg.cfo.fineSpanHz   = 200;          % +/-Hz for fine sweep around coarse peak
cfg.cfo.fineStepHz   = 5;
cfg.cfo.cpMinRho     = 0.3;          % CP correlation SNR gate; below -> skip CP est

% ---- Delta search window -------------------------------------------------
cfg.search.enable            = true;  % true  = coarse-to-fine sweep (required for rescue)
                                       % false = skip sweep, decode at nominal position only
cfg.search.halfWidthSamples  = 2400;  % +/-samples @ detFs around nominal Msg3 start
cfg.search.coarseStepSamples = 20;    % step size for coarse pass (~240 evals over ±2400)
cfg.search.biasDetSamples    = 0;     % additional offset applied to nominal start
cfg.search.resampleGuard     = 800;   % extra samples read to avoid resample edge effects
cfg.search.topKDeltas        = 24;    % decode candidates retained from the DMRS
                                      % search (old Auto_Decode_Msg3 used 24);
                                      % keeps secondary peaks from being
                                      % discarded when the highest corr is
                                      % a wrong-anchor/noise peak.
cfg.search.greedyHalfWidthSamples = [];
                                      % Optional explicit adaptive timing
                                      % stages. Empty [] means derive stages
                                      % from TA using greedyTaMultipliers.
cfg.search.greedyTaMultipliers    = [1.0 2.5 5.0];
cfg.search.greedyMinHalfWidthSamples = 2400;
cfg.search.greedyMaxHalfWidthSamples = 24000;
                                      % TA-derived adaptive stages:
                                      % halfWidth = clamp(multiplier*TA,
                                      % minHalfWidth, maxHalfWidth).  The
                                      % decoder stops only on CRC pass.

% ---- NSubframe sweep -----------------------------------------------------
% PUSCH DMRS cyclic shift includes a slot-dependent PRS term n_PN(n_s); the
% IQ capture's frame boundary is not aligned to the eNB SFN, so the true
% over-the-air NSubframe is not derivable from the MAC CSV. Sweep 0:9 and
% pick the subframe that maximizes DMRS correlation; the winner also feeds
% PUSCH descrambling c_init (so it must be correct for CRC, not just DMRS).
cfg.search.nsubframeSweepEnable = true;
cfg.search.nsubframeRange       = 0:9;

% ---- Decode parameters ---------------------------------------------------
cfg.decode.tbsHint          = NaN;   % known TBS in bits; NaN = derive from MCS
cfg.decode.rvCandidates     = 0:3;   % redundancy version search order
cfg.decode.nsubframeList    = [];    % descrambling NSubframe candidates; empty = use
                                      % candidate's own NSubframe. The DMRS cyclic-shift
                                      % PRS can alias to a different subframe than the true
                                      % PUSCH scrambling subframe, so the decode-time
                                      % NSubframe is swept independently of the DMRS one.
cfg.decode.turboIterations  = 12;    % Turbo decoder iterations (more = slower/better)
cfg.decode.strictMode       = false; % if true: reject on TBS or LCID mismatch
cfg.decode.lcidGateEnable   = false; % enable LCID hard gate after CRC pass
cfg.decode.expectedLcid     = 0;     % LCID value expected in decoded MAC header
cfg.decode.maxTbs           = 512;   % sanity check: reject TBS above this
cfg.decode.cpeCompMode      = 'linear'; % CPE correction: 'off'|'common'|'linear'
cfg.decode.ultimateCfoCorrect = true;   % before decode, re-estimate CFO on the RAW subframe
                                         % with lteFrequencyOffset + lteFrequencyCorrect and
                                         % demodulate from that (baseline "v8 终极CFO矫正").
                                         % The DMRS-based CFO is CFO-invariant in the metric,
                                         % so it can be wrong-signed and corrupt the data while
                                         % corr stays ~1.0; the CP-based official estimator fixes it.
cfg.decode.minCorrForDecode = 0.10;  % minimum DMRS correlation required before
                                      % accepting any CRC-passing decode on the
                                      % main pass; lower than the rescue threshold
                                      % to allow weak but genuine signals through

% ---- Rescue passes (disabled by default; user supplies known parameters) -
cfg.rescue.ncellIDEnable    = false;
cfg.rescue.ncellIDRange     = [];
cfg.rescue.cfoEnable        = false;
cfg.rescue.cfoSpanHz        = 0;
cfg.rescue.cfoStepHz        = 0;
cfg.rescue.minCorrForDecode = 0.25;
% RNTI rescue: when primary RNTI (TC-RNTI from MAC CSV) produces high DMRS
% correlation but CRC always fails, the scrambling key is wrong.  Common
% cause: OAI logs RA-RNTI instead of TC-RNTI in rar_rnti_hex.
% RA-RNTI = 1 + t_id + 10*f_id  (subframe 1, FreqOffset 2 → 22).
% Enable and populate rntiCandidates to sweep alternative RNTIs.
cfg.rescue.rntiEnable       = false;
cfg.rescue.rntiCandidates   = [];

% ---- Debug ---------------------------------------------------------------
cfg.debug.showPlots = false;
cfg.debug.verbose   = true;
end
