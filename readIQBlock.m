function x = readIQBlock(filename, startSample, numSamples)
% Read interleaved float32 IQ samples from a binary file.
%
%   x = readIQBlock(filename, startSample, numSamples)
%
%   startSample  - 0-based index of the first complex sample to read
%   numSamples   - number of complex samples to read
%   x            - numSamples x 1 complex double column vector
%
% File format: interleaved float32, [I0 Q0 I1 Q1 ...], 8 bytes per sample.
% Errors if the file contains fewer samples than requested.

fid = fopen(filename, 'rb');
if fid < 0
    error('readIQBlock: cannot open file: %s', filename);
end
c = onCleanup(@() fclose(fid));

fseek(fid, startSample * 8, 'bof');
raw = fread(fid, [2, numSamples], 'float32=>double');
if size(raw, 2) < numSamples
    error('readIQBlock: requested %d samples at offset %d but file only contains %d at that offset.', ...
        numSamples, startSample, size(raw, 2));
end
x = complex(raw(1, :), raw(2, :)).';
end
