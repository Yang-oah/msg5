function [rbStart, rbCount] = decodeRivToRbAlloc(riv, nULRB)
% decodeRivToRbAlloc  Decode a RAR UL grant RIV field to (rbStart, rbCount).
%
%   [rbStart, rbCount] = decodeRivToRbAlloc(riv, nULRB)
%
%   Implements 3GPP TS 36.213 Section 8.1 type-2 localised VRB allocation.
%   Encoding rule:
%       if (L - 1) <= floor(N/2):
%           RIV = N*(L-1) + rbStart
%       else:
%           RIV = N*(N-L+1) + (N-1-rbStart)
%   where N = nULRB, L = rbCount.
%
%   Inputs
%     riv    - integer RIV value (0 to N*(N+1)/2 - 1)
%     nULRB  - number of UL resource blocks (e.g. 50 for 10 MHz FDD)
%
%   Outputs
%     rbStart - starting resource block index (0-based)
%     rbCount - number of consecutive resource blocks

N = nULRB;
for L = 1:N
    % Non-inverted mapping: RIV = N*(L-1) + rbStart
    if (L-1) <= floor(N/2)
        s = riv - N*(L-1);
        if s >= 0 && s <= N-L
            rbStart = s;
            rbCount = L;
            return;
        end
    else
        % Inverted mapping: RIV = N*(N-L+1) + (N-1-rbStart)
        s = riv - N*(N-L+1);
        if s >= 0 && s <= N-L
            rbStart = N - 1 - s;
            rbCount = L;
            return;
        end
    end
end

error('decodeRivToRbAlloc: RIV=%d is not valid for NULRB=%d', riv, nULRB);
end
