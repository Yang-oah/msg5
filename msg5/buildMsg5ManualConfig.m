function cfg = buildMsg5ManualConfig()
% buildMsg5ManualConfig  Msg5 (RRC Connection Setup Complete) decoder config.
%
%   cfg = buildMsg5ManualConfig()
%
%   Starts from the Msg3 config defaults (so the reused msg3/ decode functions
%   accept the struct verbatim) and applies Msg5-specific overrides:
%     - larger maxTbs (Msg5 carries the NAS payload, larger than Msg3)
%     - wider timing search window (the Msg1->Msg5 gap is longer, more drift)
%     - Msg5 schedule fields under cfg.msg5.* (mapped into cfg.msg3.* by
%       decodeMsg5ManualConfig)
%     - Msg1 SFN/subframe fields (needed by calcMsg5StartSample)
%
%   Fill required fields then call decodeMsg5ManualConfig:
%     cfg = buildMsg5ManualConfig();
%     cfg.binFile        = 'capture.bin';
%     cfg.rawFs = 30.72e6; cfg.detFs = 15.36e6; cfg.NULRB = 50;
%     cfg.NCellID = 153;   cfg.RNTI = 0x0C90;   % C-RNTI (= TC-RNTI)
%     cfg.msg1.timeSec   = 2.4553;              % IQ anchor (Stage A CSV)
%     cfg.msg1.frame     = 228; cfg.msg1.subframe = 9;
%     cfg.msg5.frame     = 240; cfg.msg5.subframe = 3;
%     cfg.msg5.rbStart   = 2;   cfg.msg5.rbCount  = 3;  cfg.msg5.mcs = 4;
%     cfg.rar.taCmd      = 48;                  % cumulative TA if known
%     result = decodeMsg5ManualConfig(cfg);

cfg = buildMsg3ManualConfig();   % base Msg3 defaults (msg3/ on path)

% ---- Msg1 SFN/subframe (required for calcMsg5StartSample) ----------------
cfg.msg1.frame    = NaN;   % Msg1 SFN     (MAC CSV: msg1_frame)
cfg.msg1.subframe = NaN;   % Msg1 subframe (MAC CSV: msg1_subframe)

% ---- Msg5 schedule (required) --------------------------------------------
cfg.msg5.frame    = NaN;   % Msg5 SFN      (MAC CSV: msg5_target_frame)
cfg.msg5.subframe = NaN;   % Msg5 subframe (MAC CSV: msg5_target_subframe)
cfg.msg5.rbStart  = 0;     % UL grant RB start (MAC CSV: msg5_rb_start)
cfg.msg5.rbCount  = 1;     % UL grant RB count (MAC CSV: msg5_rb_count)
cfg.msg5.mcs      = 0;     % MCS index (MAC CSV: msg5_mcs)
cfg.msg5.riv      = NaN;   % optional RIV; if finite, overrides rbStart/rbCount

% ---- Msg5 decode overrides -----------------------------------------------
cfg.decode.maxTbs           = 2048;  % Msg5 + NAS payload exceeds the Msg3 512 cap
cfg.search.halfWidthSamples = 4800;  % wider window absorbs Msg1->Msg5 timing drift
end
