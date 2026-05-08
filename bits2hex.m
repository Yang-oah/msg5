function h = bits2hex(b)
% Convert bit vector to uppercase hex string.
b = b(:).';
p = mod(4 - mod(length(b), 4), 4);
b = [zeros(1, p), b];
c = '0123456789ABCDEF';
h = '';
for i = 1:4:length(b)
    h = [h, c(b(i) * 8 + b(i+1) * 4 + b(i+2) * 2 + b(i+3) + 1)]; %#ok<AGROW>
end
end
