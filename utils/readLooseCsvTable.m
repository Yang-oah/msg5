function T = readLooseCsvTable(csvPath)
%READLOOSECSVTABLE Read loosely formatted CSV files as string table.
% Handles the project's MAC CSV files that are not RFC-compliant
% (e.g. bare apostrophes around timestamps, optional trailing commas).

    if ~isfile(csvPath)
        error('CSV file not found: %s', csvPath);
    end

    raw = splitlines(string(fileread(csvPath)));
    raw = raw(strlength(strtrim(raw)) > 0);
    if isempty(raw)
        T = table();
        return;
    end

    headers = split(raw(1), ",");
    headers = strip(headers);
    while ~isempty(headers) && strlength(headers(end)) == 0
        headers(end) = [];
    end
    if isempty(headers)
        T = table();
        return;
    end

    headers = matlab.lang.makeUniqueStrings(matlab.lang.makeValidName(cellstr(headers), 'ReplacementStyle', 'delete'));
    nCols = numel(headers);
    nRows = max(0, numel(raw) - 1);
    cols = repmat({strings(nRows,1)}, 1, nCols);

    for r = 1:nRows
        toks = split(raw(r+1), ",");
        toks = toks(:);
        while ~isempty(toks) && numel(toks) > nCols && strlength(toks(end)) == 0
            toks(end) = [];
        end
        if numel(toks) < nCols
            toks(end+1:nCols, 1) = "";
        elseif numel(toks) > nCols
            toks = toks(1:nCols);
        end
        toks = arrayfun(@normalizeToken, toks);
        for c = 1:nCols
            cols{c}(r) = toks(c);
        end
    end

    T = table(cols{:}, 'VariableNames', headers);
end

function tok = normalizeToken(tok)
    tok = strip(tok);
    tok = strip(tok, '"');
    tok = strip(tok, "'");
    tok = strip(tok);
end
