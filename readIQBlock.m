function x = readIQBlock(filename, startSample, numSamples)
% Read interleaved float32 IQ samples from binary file.
fid = fopen(filename, 'rb');
if fid < 0
    error('Unable to open file: %s', filename);
end
c = onCleanup(@() fclose(fid));

fseek(fid, startSample * 8, 'bof');
raw = fread(fid, [2, numSamples], 'float32=>double');
if size(raw, 2) < numSamples
    raw(:, end+1:numSamples) = 0;
end
x = complex(raw(1, :), raw(2, :)).';
end
