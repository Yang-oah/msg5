function h = bits2hex(b)
% Convert bit vector to uppercase hex string.
% Pads with leading zeros to a multiple of 4 bits before conversion.
b = b(:).';
p = mod(4 - mod(length(b), 4), 4);
b = [zeros(1, p), b];
nNibbles = length(b) / 4;
vals = bi2de(reshape(b, 4, nNibbles).', 'left-msb');
h = reshape(dec2hex(vals, 1).', 1, []);
end
