function result = decodeMsg5ManualConfig(cfg)
% decodeMsg5ManualConfig  Decode LTE Msg5 (RRC Connection Setup Complete).
%
%   result = decodeMsg5ManualConfig(cfg)
%
%   Msg5 is an uplink PUSCH structurally identical to Msg3, so this is a thin
%   wrapper: it maps the Msg5 schedule (cfg.msg5.*) and timing into the fields
%   the Msg3 decode core consumes (cfg.msg3.*), then calls the unchanged
%   decodeMsg3ManualConfig. All Msg3 rescues (NSubframe / NCellID / RNTI / CFO)
%   are available unchanged.
%
%   Build cfg with buildMsg5ManualConfig(); see that file for required fields.

% ---- Map Msg5 schedule into the reused cfg.msg3.* fields -----------------
cfg.msg3.rbStart = cfg.msg5.rbStart;
cfg.msg3.rbCount = cfg.msg5.rbCount;
cfg.msg3.mcs     = cfg.msg5.mcs;
if isfield(cfg.msg5,'riv') && isfinite(cfg.msg5.riv)
    cfg.rar.riv = cfg.msg5.riv;   % decodeMsg3ManualConfig resolves RIV when finite
end

% ---- Msg5 timing: delay from the Msg1 anchor via SFN/subframe delta ------
[delayMs, biasDet] = calcMsg5StartSample(cfg);
cfg.msg3.delayMs          = delayMs;
cfg.msg3.frame            = cfg.msg5.frame;     % informational (anchor uses delay)
cfg.msg3.subframe         = cfg.msg5.subframe;
cfg.search.biasDetSamples = cfg.search.biasDetSamples + biasDet;

% ---- Reuse the Msg3 decode core unchanged --------------------------------
result = decodeMsg3ManualConfig(cfg);
end
