function [bestCfg, topTbl] = quickPrachParamSearch(xDet, ue_p, preamble_idx, seqCand, cshiftCand, freqCand, detStart0, detFs)
% Quick PRACH parameter sweep around an expected timing region.
nComb = numel(seqCand) * numel(cshiftCand) * numel(freqCand);
seqCol = zeros(nComb, 1);
cshiftCol = zeros(nComb, 1);
freqCol = zeros(nComb, 1);
scoreCol = -inf(nComb, 1);
timeCol = zeros(nComb, 1);
idx = 0;

for seq = seqCand
    for cs = cshiftCand
        for fo = freqCand
            idx = idx + 1;
            seqCol(idx) = seq;
            cshiftCol(idx) = cs;
            freqCol(idx) = fo;

            chs = struct('Format', 0, ...
                'SeqIdx', seq, ...
                'PreambleIdx', preamble_idx, ...
                'CyclicShiftIdx', cs, ...
                'HighSpeed', 0, ...
                'FreqOffset', fo);

            try
                ref = ltePRACH(ue_p, chs);
                L = length(ref);
                if numel(xDet) <= L + 4
                    continue;
                end

                mf = conj(flipud(ref(:)));
                y = fftfilt(mf, xDet);
                valid = L:length(y);
                Eref = sum(abs(ref).^2);
                Ex = fftfilt(ones(L, 1), abs(xDet).^2);
                sc = abs(y(valid)).^2 ./ max(Eref .* Ex(valid), eps);
                [pk, pkIdx] = max(sc);
                scoreCol(idx) = pk;

                startLocal0 = (valid(pkIdx) - L);
                timeCol(idx) = (detStart0 + startLocal0) / detFs;
            catch
                % Keep this combination as -inf score.
            end
        end
    end
end

ok = isfinite(scoreCol);
if ~any(ok)
    bestCfg = struct('SeqIdx', 0, 'CyclicShiftIdx', 1, 'FreqOffset', 2, 'Score', 0);
    topTbl = table(0, 1, 2, 0, detStart0/detFs, 'VariableNames', ...
        {'SeqIdx', 'CyclicShiftIdx', 'FreqOffset', 'Score', 'TimeSec'});
    return;
end

T = table(seqCol(ok), cshiftCol(ok), freqCol(ok), scoreCol(ok), timeCol(ok), ...
    'VariableNames', {'SeqIdx', 'CyclicShiftIdx', 'FreqOffset', 'Score', 'TimeSec'});
T = sortrows(T, 'Score', 'descend');
topTbl = T;

bestCfg = struct('SeqIdx', T.SeqIdx(1), ...
    'CyclicShiftIdx', T.CyclicShiftIdx(1), ...
    'FreqOffset', T.FreqOffset(1), ...
    'Score', T.Score(1));
end
