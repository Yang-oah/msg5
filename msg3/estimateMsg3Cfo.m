function [cfoHz, dbg] = estimateMsg3Cfo(rxWin, ue_m3, chs_m3, cfg)
% estimateMsg3Cfo  Estimate Msg3 CFO before the delta search loop.
%
%   [cfoHz, dbg] = estimateMsg3Cfo(rxWin, ue_m3, chs_m3, cfg)
%
%   Supported modes (cfg.cfo.mode):
%     'dmrs_first'  CP coarse -> DMRS coarse sweep -> DMRS fine sweep
%     'cp_only'     CP autocorrelation estimate only
%     'manual'      Return cfg.cfo.manualHz unchanged
%     'none'        Return 0 Hz (no correction)
%
%   CP estimation uses getLteUlCpLength (no hard-coded lengths).
%   DMRS sweep correlates ltePUSCHDRS reference at a sparse delta probe set.
%
%   Inputs
%     rxWin  - complex IQ vector (length >= sf_det + 2*halfWidth samples)
%              at cfg.detFs; centre sample index = halfWidth + 1
%     ue_m3  - LTE UE struct for Msg3 (NCellID, NULRB, SeqGroup, etc.)
%     chs_m3 - LTE PUSCH channel struct for Msg3 (PRBSet, etc.)
%     cfg    - config struct from buildMsg3ManualConfig()
%
%   Outputs
%     cfoHz - estimated CFO in Hz; apply: rx .* exp(-1j*2*pi*cfoHz*t)
%     dbg   - struct:
%               .cfo_cp_hz       CP autocorrelation estimate (0 if skipped)
%               .cfo_dmrs_hz     DMRS-sweep final estimate (0 if skipped)
%               .cfo_source      'dmrs_fine'|'cp_only'|'manual'|'none'
%               .cp_rho          CP correlation normalised SNR (0-1)
%               .coarse_best_hz  coarse DMRS sweep peak

dbg.cfo_cp_hz      = 0;
dbg.cfo_dmrs_hz    = 0;
dbg.cfo_source     = 'none';
dbg.cp_rho         = 0;
dbg.coarse_best_hz = 0;

mode = lower(cfg.cfo.mode);

% ---- trivial modes -------------------------------------------------------
if strcmp(mode, 'none')
    cfoHz = 0;
    return;
end
if strcmp(mode, 'manual')
    cfoHz = cfg.cfo.manualHz;
    dbg.cfo_source = 'manual';
    if cfg.debug.verbose
        fprintf('  [CFO] manual: %.1f Hz\n', cfoHz);
    end
    return;
end

% ---- CP autocorrelation --------------------------------------------------
detFs  = cfg.detFs;
sf_det = round(detFs / 1000);
nfft   = round(detFs / 15e3);   % NFFT at this Fs (15 kHz subcarrier spacing)
halfW  = cfg.search.halfWidthSamples;

s0 = halfW + 1;
e0 = s0 + sf_det - 1;
if e0 > numel(rxWin)
    warning('estimateMsg3Cfo: rxWin too short for CP estimation; returning 0 Hz');
    cfoHz = 0;
    return;
end
rx0 = rxWin(s0:e0);

Rcp = 0;  Ecp = 0;  Etail = 0;
symPos = 1;
for symIdx = 0:13
    cpLen = getLteUlCpLength(ue_m3, symIdx);
    if symPos + nfft + cpLen - 1 > numel(rx0)
        break;
    end
    idxCp   = symPos : symPos + cpLen - 1;
    idxTail = idxCp + nfft;
    xcp  = rx0(idxCp);
    xtl  = rx0(idxTail);
    Rcp   = Rcp  + sum(conj(xcp) .* xtl);
    Ecp   = Ecp  + sum(abs(xcp).^2);
    Etail = Etail + sum(abs(xtl).^2);
    symPos = symPos + cpLen + nfft;
end

cp_rho    = abs(Rcp) / max(sqrt(max(Ecp,eps) * max(Etail,eps)), eps);
dbg.cp_rho = cp_rho;
cp_trusted = isfinite(cp_rho) && (cp_rho >= cfg.cfo.cpMinRho);

cfo_cp_hz = 0;
if cp_trusted
    cfo_cp_hz = angle(Rcp) / (2*pi*(nfft/detFs));
    if ~isfinite(cfo_cp_hz), cfo_cp_hz = 0; cp_trusted = false; end
end
dbg.cfo_cp_hz = cfo_cp_hz;

if cfg.debug.verbose
    fprintf('  [CFO] CP: %.1f Hz  rho=%.3f  trusted=%d\n', cfo_cp_hz, cp_rho, cp_trusted);
end

if strcmp(mode, 'cp_only')
    cfoHz = cfo_cp_hz;
    dbg.cfo_source = 'cp_only';
    return;
end

% ---- DMRS sweep (mode = 'dmrs_first') ------------------------------------
try
    dmrsIdx = ltePUSCHDRSIndices(ue_m3, chs_m3);
    dmrsRef = ltePUSCHDRS(ue_m3, chs_m3);
catch ME
    warning('estimateMsg3Cfo: DMRS generation failed (%s); using CP estimate', ME.message);
    cfoHz = cfo_cp_hz;
    dbg.cfo_source = 'cp_only';
    return;
end

t_vec = (0:sf_det-1).' / detFs;

% Sparse delta probe: centre + edges + local stride + global stride
probeHalf  = min(512, halfW);
probeStep  = max(1, floor(halfW / 16));
deltaAll   = -halfW : halfW;
localD     = deltaAll(abs(deltaAll) <= probeHalf);
localD     = localD(1:probeStep:end);
globalStep = max(1, floor(numel(deltaAll) / 8));
globalD    = deltaAll(1:globalStep:end);
deltaProbe = unique([0, deltaAll(1), deltaAll(end), localD, globalD], 'stable');

% Coarse sweep centred on CP estimate
coarseSet      = cfo_cp_hz + (-cfg.cfo.coarseSpanHz : cfg.cfo.coarseStepHz : cfg.cfo.coarseSpanHz);
coarseBest     = -inf;
coarseBestHz   = cfo_cp_hz;
coarseBestDelta = 0;   % best timing offset found during coarse sweep

for cfo_try = coarseSet
    for dt = deltaProbe
        s1 = halfW + 1 + dt;
        e1 = s1 + sf_det - 1;
        if s1 < 1 || e1 > numel(rxWin), continue; end
        rx_sub = rxWin(s1:e1);
        rx_sub = rx_sub(:) .* exp(-1j*2*pi*cfo_try*t_vec);
        try
            rg  = lteSCFDMADemodulate(ue_m3, rx_sub);
            cv  = dmrsCorrMetric(dmrsRef, rg(dmrsIdx), 'noncoherent');
        catch
            continue;
        end
        if cv > coarseBest
            coarseBest     = cv;
            coarseBestHz   = cfo_try;
            coarseBestDelta = dt;
        end
    end
end
dbg.coarse_best_hz = coarseBestHz;

% Fine sweep around coarse peak, evaluated at the best coarse timing offset.
% Using delta=0 (window centre) would degrade the estimate when Msg3 timing
% is offset from the nominal centre — coarseBestDelta corrects this.
fineSet    = coarseBestHz + (-cfg.cfo.fineSpanHz : cfg.cfo.fineStepHz : cfg.cfo.fineSpanHz);
fineBest   = -inf;
fineBestHz = coarseBestHz;

for cfo_try = fineSet
    s1 = halfW + 1 + coarseBestDelta;
    e1 = s1 + sf_det - 1;
    if s1 < 1 || e1 > numel(rxWin), continue; end
    rx_sub = rxWin(s1:e1);
    rx_sub = rx_sub(:) .* exp(-1j*2*pi*cfo_try*t_vec);
    try
        rg  = lteSCFDMADemodulate(ue_m3, rx_sub);
        cv  = dmrsCorrMetric(dmrsRef, rg(dmrsIdx), 'noncoherent');
    catch
        continue;
    end
    if cv > fineBest
        fineBest   = cv;
        fineBestHz = cfo_try;
    end
end

dbg.cfo_dmrs_hz = fineBestHz;
dbg.cfo_source  = 'dmrs_fine';
cfoHz           = fineBestHz;

if cfg.debug.verbose
    fprintf('  [CFO] Coarse: %.1f Hz -> Fine: %.1f Hz  (source=%s)\n', ...
        coarseBestHz, fineBestHz, dbg.cfo_source);
end
end
