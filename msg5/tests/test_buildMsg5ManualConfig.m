function test_buildMsg5ManualConfig()
addpath(fullfile(fileparts(mfilename('fullpath')), '..'));        % msg5/
addpath(fullfile(fileparts(mfilename('fullpath')), '..', 'lib')); % vendored msg3 core
cfg = buildMsg5ManualConfig();
ok = true;
% Msg5-specific additions exist
ok = ok && isfield(cfg.msg1,'frame') && isfield(cfg.msg1,'subframe');
ok = ok && isfield(cfg.msg5,'frame') && isfield(cfg.msg5,'subframe');
ok = ok && isfield(cfg.msg5,'rbStart') && isfield(cfg.msg5,'rbCount');
ok = ok && isfield(cfg.msg5,'mcs') && isfield(cfg.msg5,'riv');
% Msg5 default overrides applied
ok = ok && (cfg.decode.maxTbs >= 2048);
ok = ok && (cfg.search.halfWidthSamples >= 4800);
% Base Msg3 shape preserved (sample of required fields)
ok = ok && isfield(cfg,'binFile') && isfield(cfg,'NULRB') && isfield(cfg.rar,'taCmd');
if ok, fprintf('PASS test_buildMsg5ManualConfig\n');
else   error('FAIL test_buildMsg5ManualConfig'); end
end
