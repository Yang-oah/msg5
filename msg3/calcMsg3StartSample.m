function [startSample, debugInfo] = calcMsg3StartSample(cfg)
% calcMsg3StartSample  Compute the TA-corrected Msg3 nominal start sample.
%
%   [startSample, debugInfo] = calcMsg3StartSample(cfg)
%
%   Derives the search-window centre from:
%     1. Msg1 IQ-domain anchor time  (cfg.msg1.timeSec)
%     2. Nominal RAR->Msg3 delay     (cfg.msg3.delayMs, typically 11 ms)
%     3. TA advance from taCmd       (cfg.rar.taCmd)
%     4. Optional search bias        (cfg.search.biasDetSamples)
%
%   cfg.msg3.frame / cfg.msg3.subframe are informational only; the delay-
%   based estimate is used because it is anchored to the Msg1 detection time.
%
%   Inputs
%     cfg - struct from buildMsg3ManualConfig() containing at minimum:
%           .msg1.timeSec, .msg3.delayMs, .rar.taCmd,
%           .detFs, .search.biasDetSamples, .debug.verbose
%
%   Outputs
%     startSample - sample index (at detFs) of the TA-corrected search centre
%     debugInfo   - struct with intermediate values for diagnostics

detFs  = cfg.detFs;
sf_det = round(detFs / 1000);

msg1StartDet     = round(cfg.msg1.timeSec * detFs);
nominalOffsetDet = round(cfg.msg3.delayMs * sf_det);
taAdvanceDet     = calcTimingOffsetFromTA(cfg.rar.taCmd, detFs);
biasDet          = cfg.search.biasDetSamples;

startSample = msg1StartDet + nominalOffsetDet - taAdvanceDet + biasDet;

debugInfo.msg1StartDet     = msg1StartDet;
debugInfo.nominalOffsetDet = nominalOffsetDet;
debugInfo.taAdvanceDet     = taAdvanceDet;
debugInfo.biasDet          = biasDet;
debugInfo.startSample      = startSample;

if cfg.debug.verbose
    fprintf('  [TimingCalc] Msg1 anchor: %d samp (%.6f s @ %.3f MHz)\n', ...
        msg1StartDet, cfg.msg1.timeSec, detFs/1e6);
    fprintf('  [TimingCalc] Nominal delay: %d samp (%.1f ms)\n', ...
        nominalOffsetDet, cfg.msg3.delayMs);
    fprintf('  [TimingCalc] TA advance: %d samp (taCmd=%d)\n', ...
        taAdvanceDet, cfg.rar.taCmd);
    fprintf('  [TimingCalc] Msg3 search centre: sample %d\n', startSample);
end
end
