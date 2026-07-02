%% Run_Manual_Msg5  Standalone single-event Msg5 decode harness.
%  Fill the USER CONFIG block for ONE event and run. Mirrors
%  Run_Manual_Msg3_Params.m. Uses an existing Msg1 IQ anchor time.
clear; clc;
thisDir = fileparts(mfilename('fullpath'));   % .../msg5
addpath(thisDir, fullfile(thisDir, 'lib'));   % lib/ vendors the msg3 decode core + utils
                                              % so this folder runs standalone (no siblings needed)

%% ===================== USER CONFIG =====================
cfg = buildMsg5ManualConfig();

% [A] Files / radio
cfg.binFile = '';            % path to float32 IQ .bin
cfg.rawFs   = 30.72e6;
cfg.detFs   = 15.36e6;       % must match SamplingRate for NULRB
cfg.NULRB   = 50;

% [B] Cell / UE identity
cfg.NCellID = 0;             % PCI
cfg.RNTI    = 0;             % C-RNTI (= TC-RNTI / rar_rnti_hex), decimal

% [C] Msg1 anchor (from Stage A CSV) + SFN/subframe (from MAC log)
cfg.msg1.timeSec  = NaN;     % IQ-domain Msg1 anchor seconds
cfg.msg1.frame    = NaN;     % msg1_frame
cfg.msg1.subframe = NaN;     % msg1_subframe

% [D] Msg5 schedule (from OAI log / pcap UL grant)
cfg.msg5.frame    = NaN;     % msg5_target_frame
cfg.msg5.subframe = NaN;     % msg5_target_subframe
cfg.msg5.rbStart  = 0;
cfg.msg5.rbCount  = 1;
cfg.msg5.mcs      = 0;
% cfg.msg5.riv    = NaN;     % set instead of rbStart/rbCount if using RIV

% [E] PHY hints (from SIB2 / DCI)
cfg.rar.taCmd           = 0; % cumulative TA if known, else RAR TA
cfg.dmrs.seqGroup       = 0;
cfg.dmrs.cyclicShift    = 0;
cfg.dmrs.dynCyclicShift = 0; % n_DMRS_2 from DCI-0 (sweep 0:7 below if unknown)

% [F] Rescues (enable if unsure of a parameter)
cfg.rescue.rntiEnable    = false;  cfg.rescue.rntiCandidates = [];
cfg.rescue.ncellIDEnable = false;  cfg.rescue.ncellIDRange   = [];

cfg.debug.verbose = true;
%% =======================================================

result = decodeMsg5ManualConfig(cfg);

fprintf('\n==== Msg5 result ====\n');
fprintf('decode_ok : %d\n', result.decode_ok);
fprintf('hex       : %s\n', result.decoded_hex);
fprintf('best_corr : %.4f\n', result.best_corr);
fprintf('delta     : %+d\n', result.best_decode_delta);
fprintf('TBS       : %d\n', result.best_decode_tbs);
