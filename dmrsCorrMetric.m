function cv = dmrsCorrMetric(dmrsRef, rxD, mode)
%DMRSCORRMETRIC Robust DMRS correlation score.
% mode:
%   coherent     -> coherent accumulation over all DMRS REs
%   noncoherent  -> slot-wise noncoherent accumulation (split into two halves)
%   hybrid       -> max(coherent, noncoherent)

if nargin < 3 || isempty(mode)
    mode = 'hybrid';
end

if isempty(dmrsRef) || isempty(rxD) || numel(dmrsRef) ~= numel(rxD)
    cv = 0;
    return;
end

Eref = sum(abs(dmrsRef).^2);
ExRx = sum(abs(rxD).^2);
if Eref < eps || ExRx < eps
    cv = 0;
    return;
end

cv_coh = abs(sum(conj(dmrsRef) .* rxD))^2 / max(Eref * ExRx, eps);

switch lower(mode)
    case 'coherent'
        cv = cv_coh;
        return;
end

n = numel(dmrsRef);
if mod(n, 2) ~= 0
    cv_noncoh = cv_coh;
else
    h = n / 2;
    ref1 = dmrsRef(1:h);
    ref2 = dmrsRef(h+1:end);
    rx1  = rxD(1:h);
    rx2  = rxD(h+1:end);

    E1 = sum(abs(ref1).^2);
    E2 = sum(abs(ref2).^2);
    X1 = sum(abs(rx1).^2);
    X2 = sum(abs(rx2).^2);

    c1 = 0;
    c2 = 0;
    if E1 > eps && X1 > eps
        c1 = abs(sum(conj(ref1) .* rx1))^2 / max(E1 * X1, eps);
    end
    if E2 > eps && X2 > eps
        c2 = abs(sum(conj(ref2) .* rx2))^2 / max(E2 * X2, eps);
    end
    cv_noncoh = 0.5 * (c1 + c2);
end

switch lower(mode)
    case 'noncoherent'
        cv = cv_noncoh;
    otherwise
        cv = max(cv_coh, cv_noncoh);
end

end
