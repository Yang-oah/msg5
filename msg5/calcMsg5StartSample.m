function [delayMs, biasDetSamples, dbg] = calcMsg5StartSample(cfg)
% calcMsg5StartSample  Msg5 timing delay relative to the Msg1 IQ anchor.
%
%   [delayMs, biasDetSamples, dbg] = calcMsg5StartSample(cfg)
%
%   Msg5 (RRC Connection Setup Complete) is anchored off the SAME Msg1 IQ
%   detection used for Msg3, with a delay derived from the eNB SFN/subframe
%   deltas in the MAC log (more principled than a fixed nominal delay because
%   the Msg1->Msg5 gap varies per event).
%
%       delayMs = mod(msg5_frame - msg1_frame, 1024)*10 + (msg5_sf - msg1_sf)
%
%   The returned delayMs is placed into cfg.msg3.delayMs; the existing
%   calcMsg3StartSample (called inside decodeMsg3ManualConfig) then applies
%   the Msg1 anchor, TA advance and bias. biasDetSamples is 0 here (timing
%   bias stays a search-config concern).
%
%   Required cfg fields:
%     cfg.msg1.frame, cfg.msg1.subframe   Msg1 SFN / subframe (from MAC CSV)
%     cfg.msg5.frame, cfg.msg5.subframe   Msg5 SFN / subframe (from MAC CSV)

frameDelta = mod(double(cfg.msg5.frame) - double(cfg.msg1.frame), 1024);
delayMs    = frameDelta*10 + (double(cfg.msg5.subframe) - double(cfg.msg1.subframe));

biasDetSamples = 0;
dbg.frameDelta = frameDelta;
dbg.delayMs    = delayMs;
end
