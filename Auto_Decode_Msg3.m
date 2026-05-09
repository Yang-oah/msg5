% =========================================================================
%  Msg3 精确解码 v7 — 全面修正版
%  注意:
%    - 批处理入口是 Run_Full_Auto_Msg1_Msg3.m
%    - 本脚本是二级执行脚本，通常由主入口自动调用
%
%  数据来源 (CSV 第 9 行):
%    - 录音起始: 15:10:59.648459
%    - Msg1 日志时间: 15:11:07.147  -->  相对位置 ~7.4985 秒
%    - Preamble Index: 46
%    - RNTI (TC-RNTI): C3F7bias 
% =========================================================================

if exist('AUTO_CFG', 'var') && isstruct(AUTO_CFG)
    clearvars -except AUTO_CFG;
    close all;
else
    clear; clc; close all;
end

this_script = mfilename('fullpath');
if ~isempty(this_script)
    addpath(fileparts(this_script));
end

%% ========================= 1. 核心配置 =========================
binFile = 'e:\0326\3\3-0326-oai-uL-2565M-20db-1-1_20260326_151059_648459.bin';

rawFs = 30.72e6;  detFs = 15.36e6;  decim = 2;

% ------------------- 靶向参数 -------------------
approx_prach_sec_csv = 2.4553;      % Preamble 38 的日志相对时间

host_to_iq_time_bias_sec = 0; % 针对38的偏差
approx_prach_sec_iq = NaN;    % 可直接指定IQ时间域Msg1锚点(秒)

approx_prach_sec = approx_prach_sec_csv + host_to_iq_time_bias_sec;
preamble_idx  = 38;                % Preamble 38
tc_rnti       = hex2dec('0c90');   % RNTI 0c90

% 针对 CSV目标事件: Msg3
msg3_frame    = 145;
msg3_sf       = 2;
msg3_delay_ms = 11;

%msg3_delay_bias_ms = 0.222;      % 由delta=+1873推回: 约+0.122ms, 合并后约11.222ms
msg3_delay_bias_ms = 0;     

% 来自日志: Msg3 resource_block_start=2
msg3_rb_start = 2;
msg3_rb_count = 1;
msg3_nulrb = 50;
msg3_duplex_mode = 'FDD';
timing_offset_cmd = 48;           % RAR: Timing Advance Command (11bit). 36.213: NTA = TA * 16 (单位Ts)
msg3_strict_mode  = false;
msg3_lcid_hard_gate_enable = false;  % 默认关闭: LCID仅做诊断，不作为CRC通过后的拒绝条件
msg3_expected_lcid = 0;              % 仅在msg3_lcid_hard_gate_enable=true时生效
msg3_max_reasonable_tbs = 256;

% 自动模式: 通过 AUTO_CFG 覆盖核心输入，避免手改脚本常量
auto_mode_enabled = false;
auto_show_plots = true;
manual_like_mode = false;
has_fixed_iq_anchor = false;
if exist('AUTO_CFG', 'var') && isstruct(AUTO_CFG)
    auto_mode_enabled = true;

    if isfield(AUTO_CFG, 'binFile')
        v = string(AUTO_CFG.binFile);
        if strlength(v) > 0
            binFile = char(v);
        end
    end
    if isfield(AUTO_CFG, 'approx_prach_sec_csv')
        v = double(AUTO_CFG.approx_prach_sec_csv);
        if isfinite(v)
            approx_prach_sec_csv = v;
        end
    end
    if isfield(AUTO_CFG, 'approx_prach_sec_iq')
        v = double(AUTO_CFG.approx_prach_sec_iq);
        if isfinite(v)
            approx_prach_sec_iq = v;
        end
    end
    if isfield(AUTO_CFG, 'host_to_iq_time_bias_sec')
        v = double(AUTO_CFG.host_to_iq_time_bias_sec);
        if isfinite(v)
            host_to_iq_time_bias_sec = v;
        end
    end
    if isfield(AUTO_CFG, 'preamble_idx')
        v = double(AUTO_CFG.preamble_idx);
        if isfinite(v)
            preamble_idx = round(v);
        end
    end
    if isfield(AUTO_CFG, 'tc_rnti_hex')
        tc_rnti = parseAutoHexRnti(AUTO_CFG.tc_rnti_hex, tc_rnti);
    elseif isfield(AUTO_CFG, 'tc_rnti')
        v = double(AUTO_CFG.tc_rnti);
        if isfinite(v)
            tc_rnti = round(v);
        end
    end
    if isfield(AUTO_CFG, 'msg3_frame')
        v = double(AUTO_CFG.msg3_frame);
        if isfinite(v)
            msg3_frame = round(v);
        end
    end
    if isfield(AUTO_CFG, 'msg3_sf')
        v = double(AUTO_CFG.msg3_sf);
        if isfinite(v)
            msg3_sf = round(v);
        end
    end
    if isfield(AUTO_CFG, 'msg3_delay_ms')
        v = double(AUTO_CFG.msg3_delay_ms);
        if isfinite(v)
            msg3_delay_ms = round(v);
        end
    end
    if isfield(AUTO_CFG, 'msg3_delay_bias_ms')
        v = double(AUTO_CFG.msg3_delay_bias_ms);
        if isfinite(v)
            msg3_delay_bias_ms = v;
        end
    end
    if isfield(AUTO_CFG, 'msg3_rb_start')
        v = double(AUTO_CFG.msg3_rb_start);
        if isfinite(v)
            msg3_rb_start = round(v);
        end
    end
    if isfield(AUTO_CFG, 'msg3_rb_count')
        v = double(AUTO_CFG.msg3_rb_count);
        if isfinite(v) && v >= 1
            msg3_rb_count = round(v);
        end
    end
    if isfield(AUTO_CFG, 'msg3_rawFs')
        v = double(AUTO_CFG.msg3_rawFs);
        if isfinite(v) && v > 0
            rawFs = v;
        end
    end
    if isfield(AUTO_CFG, 'msg3_detFs')
        v = double(AUTO_CFG.msg3_detFs);
        if isfinite(v) && v > 0
            detFs = v;
        end
    end
    if isfield(AUTO_CFG, 'msg3_decim')
        v = double(AUTO_CFG.msg3_decim);
        if isfinite(v) && v >= 1
            decim = round(v);
        end
    end
    if isfield(AUTO_CFG, 'msg3_nulrb')
        v = double(AUTO_CFG.msg3_nulrb);
        if isfinite(v) && v >= 1
            msg3_nulrb = round(v);
        end
    end
    if isfield(AUTO_CFG, 'msg3_duplex_mode')
        v = string(AUTO_CFG.msg3_duplex_mode);
        if strlength(v) > 0
            msg3_duplex_mode = char(v);
        end
    end
    if isfield(AUTO_CFG, 'timing_offset_cmd')
        v = double(AUTO_CFG.timing_offset_cmd);
        if isfinite(v)
            timing_offset_cmd = round(v);
        end
    end
    if isfield(AUTO_CFG, 'auto_show_plots')
        auto_show_plots = logical(AUTO_CFG.auto_show_plots);
    else
        auto_show_plots = false;
    end
    if isfield(AUTO_CFG, 'manual_like_mode')
        manual_like_mode = logical(AUTO_CFG.manual_like_mode);
    end

    fprintf('[AUTO] 使用AUTO_CFG自动注入参数: preamble=%d, tc_rnti=0x%04X, msg3=(%d,%d), rb=[%d,+%d), NULRB=%d, Fs=[%.3f/%.3f]MHz, decim=%d, approx_prach=%.6fs\n', ...
        preamble_idx, tc_rnti, msg3_frame, msg3_sf, msg3_rb_start, msg3_rb_count, msg3_nulrb, rawFs/1e6, detFs/1e6, decim, approx_prach_sec_csv);
end

sf_raw = rawFs / 1000;
sf_det = detFs / 1000;
fprintf('[CFG] Shared radio: rawFs=%.3fMHz detFs=%.3fMHz decim=%d NULRB=%d Duplex=%s\n', ...
    rawFs/1e6, detFs/1e6, decim, msg3_nulrb, string(msg3_duplex_mode));

approx_prach_sec_csv_input = approx_prach_sec_csv;
if manual_like_mode && ~isfinite(approx_prach_sec_iq)
    approx_prach_sec_iq = approx_prach_sec_csv;
end
if isfinite(approx_prach_sec_iq)
    approx_prach_sec = approx_prach_sec_iq;
    has_fixed_iq_anchor = true;
else
    approx_prach_sec = approx_prach_sec_csv + host_to_iq_time_bias_sec;
end
msg1_anchor_seed_sec = approx_prach_sec;

% 尝试是否为“shortened subframe”(可能有SRS占用最后一个SC-FDMA符号)
% LTE Toolbox: 通过 ue.Shortened = 0/1 控制
msg3_shortened_candidates = [0 1];
msg3_decode_topk  = 24;
msg3_decode_topk_max = 128;
msg3_peaks_per_cfg = 3;           % 每个DMRS配置保留前N个时域峰，避免“次峰是真值”被丢弃
msg3_peak_guard_samples = 96;     % 多峰之间最小间隔，避免重复记录同一峰附近抖动
msg3_hint_enable  = true;
msg3_hint_ncellid = 0;            % 日志可见 Nid_cell=0, 用于候选排序加权
msg3_hint_rb_start = msg3_rb_start;
msg3_hint_cs      = 0;
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_hint_ncellid')
    v = double(AUTO_CFG.msg3_hint_ncellid);
    if isfinite(v)
        msg3_hint_ncellid = round(v);
    end
end
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_hint_cs')
    v = double(AUTO_CFG.msg3_hint_cs);
    if isfinite(v)
        msg3_hint_cs = round(v);
    end
end
msg3_hint_seq_group = 0;          % groupAssignmentPUSCH (ΔSS)
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_hint_seq_group')
    v = double(AUTO_CFG.msg3_hint_seq_group);
    if isfinite(v)
        msg3_hint_seq_group = round(v);
    end
end

msg3_hint_cshift_base = 0;        % n_DMRS_1 (base cyclic shift) — LTE spec default is 0
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_hint_cshift_base')
    v = double(AUTO_CFG.msg3_hint_cshift_base);
    if isfinite(v)
        msg3_hint_cshift_base = round(v);
    end
end
msg3_hint_rv_first = 0;
msg3_hint_tbs_first = 144;         % OAI tbsize=18 bytes -> 144 bits
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_hint_tbs_first')
    v = double(AUTO_CFG.msg3_hint_tbs_first);
    if isfinite(v) && v >= 8
        msg3_hint_tbs_first = round(v);
    end
end
msg3_tbs_fallback_enable = true;   % 必须开启，避免144位不是Preamble 38的实际长度
msg3_tbs_fallback_span_bits = 64;  % 扩大宽容度至 ±64 bit
msg3_accept_only_hint_tbs = false; % 默认放宽: 除非显式要求，否则不要只接受hint TBS
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_accept_only_hint_tbs')
    msg3_accept_only_hint_tbs = logical(AUTO_CFG.msg3_accept_only_hint_tbs);
end
msg3_turbo_dec_its = 12;           % Turbo迭代次数，弱信号下适当增大
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_turbo_dec_its')
    v = double(AUTO_CFG.msg3_turbo_dec_its);
    if isfinite(v) && v >= 1
        msg3_turbo_dec_its = round(v);
    end
end

% 解码前CPE校正: DMRS相关高但CRC失败时，常见根因是残余公共相位误差
msg3_cpe_comp_enable = true;
msg3_cpe_comp_mode = 'linear';     % off | common | linear
msg3_cpe_diag_print_limit = 6;
msg3_rxeq_amp_diag_enable = true;   % 诊断: ltePUSCHDecode前打印rxEq幅度，排查LLR塌缩
msg3_rxeq_amp_diag_limit = 40;      % 全流程最多打印条数，避免刷屏
msg3_rv_fallback_enable = true;    % 首选RV=0，失败时可兜底0..3
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_rv_fallback_enable')
    msg3_rv_fallback_enable = logical(AUTO_CFG.msg3_rv_fallback_enable);
end
if msg3_rv_fallback_enable
    msg3_decode_rv_candidates = unique([msg3_hint_rv_first, 0:3], 'stable');
else
    msg3_decode_rv_candidates = msg3_hint_rv_first;
end


% [调试] CRC失败内容预览: 打印“未过CRC但已解出的bit流”前缀(仅用于诊断，不代表真实PDU)
msg3_crc_fail_dump_enable = true;
msg3_crc_fail_dump_limit = 20;         % 全流程最多打印多少条
msg3_crc_fail_dump_bits = 96;          % 每条打印前N比特(自动转HEX)
msg3_crc_fail_dump_min_corr = 0.60;    % 仅打印相关度不低于该值的候选
max_reject_print  = 40;
msg3_search_half  = 2400;          % 覆盖约+0.1ms误差(约+1536样点)并留裕量
msg3_search_bias_det = 0;          % 以名义时刻为中心，不额外前移/后移
msg3_rxdet_resample_guard = 800;   % 额外读入/重采样保护边界(samples@15.36MHz)，避免resample边缘瞬态污染靠边delta
msg3_is_rar_grant = true;          % RAR授权Msg3: hopping可能实现差异，保留双模

if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_search_half')
    v = double(AUTO_CFG.msg3_search_half);
    if isfinite(v) && v >= 0
        msg3_search_half = round(v);
    end
end
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_search_bias_det')
    v = double(AUTO_CFG.msg3_search_bias_det);
    if isfinite(v)
        msg3_search_bias_det = round(v);
    end
end
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_rxdet_resample_guard')
    v = double(AUTO_CFG.msg3_rxdet_resample_guard);
    if isfinite(v) && v >= 0
        msg3_rxdet_resample_guard = round(v);
    end
end

if msg3_is_rar_grant
    % RAR授权下不同实现对Hopping处理存在差异，默认并行尝试 Off/Group 避免错配
    % LTE Toolbox: ue.Hopping = 'Off' | 'Group' | 'Sequence'
    msg3_hopping_candidates = {'Group', 'Off'};
    % OAI日志: frequency_hopping_enabled_flag=0 (Msg3不做物理频跳)
    msg3_phy_hop_candidates = {'off'};
    msg3_base_cshift_candidates = [msg3_hint_cshift_base 0];
else
    msg3_hopping_candidates = {'Group'};
    msg3_phy_hop_candidates = {'off'};
    msg3_base_cshift_candidates = 0:7;
end
msg3_hopping_default = msg3_hopping_candidates{1};
msg3_phy_hop_default = msg3_phy_hop_candidates{1};
dmrs_corr_mode = 'hybrid';  % coherent | noncoherent | hybrid

% Msg1锚点校准策略：默认严格使用Msg1锁定锚点，避免被其他UE上行业务误牵引
msg1_offset_scan_enable = false;              % 默认关闭；仅在Msg1不可靠时再手动开启
msg1_mf_lock_skip_offset_th = 0.35;          % MF锁定分数超过该阈值则强制跳过偏移校准
msg1_offset_scan_coarse_ms = -80:10:80;      % 开启时使用小范围粗扫，避免跨业务跳转
msg1_offset_scan_fine_ms   = -20:2:20;       % 开启时细扫
msg1_offset_scan_half = 400;                  % 校准阶段delta搜索半宽
msg1_offset_guard_enable = true;              % 强锚点保护: 防止误把Msg1锚点拉到邻近业务
msg1_offset_max_abs_ms_when_mf = 25;          % MF锚点下允许的最大校准偏移
msg1_offset_min_gain_ratio = 1.20;            % 若偏移后提升不足该倍数，则拒绝偏移
msg1_dual_anchor_enable = true;               % 双锚点评估: 同时评估 bias=-4.3833 与 bias=0
msg1_dual_anchor_bias_candidates = [host_to_iq_time_bias_sec, 0];
msg1_dual_anchor_score_tie_margin = 0.02;     % 分数接近时优先 bias 更接近0 的锚点
if has_fixed_iq_anchor
    msg1_dual_anchor_enable = false;
    msg1_dual_anchor_bias_candidates = 0;
end

% 首轮CRC失败后的自动救援: 固定delta/RB/CS，仅扩展NCellID重算DMRS并再解码
msg3_rescue_enable = true;                  % 对高corr但CRC失败的case默认开启救援
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_rescue_enable')
    msg3_rescue_enable = logical(AUTO_CFG.msg3_rescue_enable);
end
msg3_rescue_ncellid_candidates = unique([0:63, msg3_hint_ncellid]);
msg3_rescue_top_hyp = 12;                     % 从首轮Top-K中选前N个结构候选做救援
msg3_rescue_top_ncellid = 6;                  % 每个结构候选保留DMRS最强的N个NCellID
msg3_rescue_min_dmrs_corr = 0.10;             % 首轮DMRS太低时不触发救援

% 定向CFO补救: 锁定Msg3目标结构(RB=2,CS=0,NCellID=0)，联扫频偏+小范围delta
msg3_cfo_rescue_enable = true;
if auto_mode_enabled && isfield(AUTO_CFG, 'msg3_cfo_rescue_enable')
    msg3_cfo_rescue_enable = logical(AUTO_CFG.msg3_cfo_rescue_enable);
end
msg3_cfo_hz_coarse = -8000:250:8000;
msg3_cfo_hz_fine = -300:50:300;
msg3_cfo_delta_half = 300;
msg3_cfo_delta_refine_half = 80;
msg3_cfo_expand_if_edge = true;
msg3_cfo_edge_margin_hz = 80;
msg3_cfo_hz_expand_span = 1800;
msg3_cfo_hz_expand_step = 100;
msg3_cfo_cshift_candidates = msg3_hint_cshift_base;
msg3_cfo_ta_scale_candidates = 1;
msg3_cfo_decode_neighborhood_enable = true;   % CFO补救解码阶段: 在最优点附近再试一圈，避免“DMRS最优!=CRC最优”
msg3_cfo_decode_delta_offsets = -24:8:24;     % 相对fine_best_delta的局部样点偏移
msg3_cfo_decode_hz_offsets = -150:50:150;     % 相对fine_best_cfo的局部频偏偏移(Hz)
msg3_cfo_decode_topn = 8;                     % 按DMRS分数保留前N个候选进行Turbo解码
msg3_cfo_decode_min_corr_ratio = 0.92;        % 仅保留 corr >= top1*corr_ratio 的邻域候选
msg3_cfo_decode_min_corr_abs = 0.55;          % 邻域候选绝对相关下限(防止低分候选拖慢解码)
msg3_cfo_decode_max_shortened = 2;            % CFO补救阶段最多尝试的Short候选数量
msg3_cfo_decode_max_rv = 2;                   % CFO补救阶段最多尝试的RV候选数量
msg3_cfo_decode_max_tbs = 4;                  % CFO补救阶段最多尝试的TBS候选数量(按离hint远近排序)
msg3_cfo_decode_max_turbo_calls = 1800;       % CFO补救阶段Turbo调用预算(防止CPU长时间“卡住”)
msg3_cfo_decode_max_seconds = 180;            % CFO补救阶段最大耗时预算(s)

% 新增: 预解调前CFO三段式估计 (CP粗估 + DMRS粗细扫)
msg3_cfo_pre_enable = true;
msg3_cfo_cp_nfft = 1024;
msg3_cfo_pre_delta_probe_half = 320;
msg3_cfo_pre_delta_probe_step = 20;
% v7+: CFO预估鲁棒性
% - CP粗估在“纯噪声/空时隙”上会给出随机相位 => 随机CFO；用相关强度门限判定是否可信
% - 大范围盲搜时，真实delta可能远离0（比如+1800样点），因此delta_probe必须覆盖全窗的稀疏采样点
msg3_cfo_cp_min_rho = 0.10;                 % CP相关系数阈值(越大越严格)，低于则不信任CP粗估
msg3_cfo_pre_min_trust_dmrs = 0.08;         % CFO预估最终DMRS分数低于该值则认为“估计不可信”并回退0Hz
msg3_cfo_pre_delta_probe_global_step = 160; % 覆盖全delta窗的稀疏步长(samples @ 15.36MHz)
msg3_cfo_pre_coarse_span_hz = 2000;
msg3_cfo_pre_coarse_step_hz = 100;
msg3_cfo_pre_fine_span_hz = 150;
msg3_cfo_pre_fine_step_hz = 10;
msg3_cfo_seed_enable = true;
msg3_cfo_seed_candidates = [-2200, 0];
msg3_cfo_global_fallback_enable = true;
msg3_cfo_global_span_hz = 5000;
msg3_cfo_global_step_hz = 100;
msg3_cfo_global_fine_span_hz = 200;
msg3_cfo_global_fine_step_hz = 10;

% 新增: DMRS盲搜后CFO二次精调
msg3_cfo_refine2_enable = true;
msg3_cfo_refine2_span_hz = 500;
msg3_cfo_refine2_step_hz = 5;
msg3_cfo_refine2_span_max_hz = 3000;
msg3_cfo_refine2_guard_hz = 200;
msg3_cfo_refine2_edge_iter_enable = true;     % 局部扫贴边时先迭代重心再扫，避免直接判定“跑偏/截断”
msg3_cfo_refine2_edge_iter_max = 1;           % 迭代次数(1通常足够；仍贴边再走全局兜底)

% 新增: CFO二次精调全局兜底 — 防止局部窗口截断/跑偏
msg3_cfo_refine2_global_enable = true;
msg3_cfo_refine2_global_trigger_abs_hz = 3000;  % 局部最优|CFO|超过该值或贴边，则触发全局兜底
msg3_cfo_refine2_global_fine_span_hz = 1500;    % 全局粗扫后，在该span内用5Hz细扫
msg3_cfo_refine2_global_delta_step = 8;         % 全局粗扫时delta局部扫描步进(samples)
msg3_cfo_refine2_global_min_improve = 0.00;     % 全局结果只要更优即替换，避免更优候选被阈值挡掉
msg3_cfo_refine2_warn_diff_hz = 200;            % refine2前后CFO差值告警阈值

% Msg3 RAR授权固定参数模式: 锁定RB/CS，避免被同小区其他PUSCH用户干扰
msg3_rar_lock_enable = true;
if msg3_rar_lock_enable
    msg3_rb_start_candidates = msg3_hint_rb_start;
    % RAR-lock 模式下 rb_count 已知，仅搜索该值，不展开为 1~6
    msg3_rb_count_candidates = msg3_rb_count;
    msg3_cs_candidates = msg3_hint_cs;
    % 保留一个极小的fallback，便于验证 cyclic shift 映射是否一致
    msg3_base_cshift_candidates = unique([msg3_hint_cshift_base, 0], 'stable');
else
    msg3_rb_start_candidates = unique(max(0, min(msg3_nulrb - 1, msg3_rb_start + (-3:4))));
    msg3_rb_count_candidates = unique([msg3_rb_count, 1, 2, 3, 4]);
    msg3_cs_candidates = 0:7;
end


% NCellID 搜索策略: 优先使用 AUTO_CFG 注入的 msg3_hint_ncellid
if auto_mode_enabled && isfinite(msg3_hint_ncellid) && msg3_hint_ncellid > 0
    ncellid_candidates = msg3_hint_ncellid;
else
    ncellid_candidates = 0:63;
end

% ★ v7: PRACH 参数候选范围 — 优先使用 AUTO_CFG 注入的已知值
prach_seqidx_known     = NaN;
prach_highspeed_known  = NaN;
prach_cshiftidx_known  = NaN;
prach_freqoffset_known = NaN;
if auto_mode_enabled
    if isfield(AUTO_CFG, 'prach_seqidx') && isfinite(double(AUTO_CFG.prach_seqidx))
        prach_seqidx_known = round(double(AUTO_CFG.prach_seqidx));
    end
    if isfield(AUTO_CFG, 'prach_highspeed') && isfinite(double(AUTO_CFG.prach_highspeed))
        prach_highspeed_known = round(double(AUTO_CFG.prach_highspeed));
    end
    if isfield(AUTO_CFG, 'prach_cshiftidx') && isfinite(double(AUTO_CFG.prach_cshiftidx))
        prach_cshiftidx_known = round(double(AUTO_CFG.prach_cshiftidx));
    end
    if isfield(AUTO_CFG, 'prach_freqoffset') && isfinite(double(AUTO_CFG.prach_freqoffset))
        prach_freqoffset_known = round(double(AUTO_CFG.prach_freqoffset));
    end
end
if isfinite(prach_seqidx_known)
    prach_seqidx_candidates = prach_seqidx_known;
else
    prach_seqidx_candidates = 0:15;
end
if isfinite(prach_cshiftidx_known)
    prach_cshiftidx_candidates = prach_cshiftidx_known;
else
    prach_cshiftidx_candidates = unique([0:7, 1, 2]);   % fallback includes common zeroCorrelationZoneConfig values
end
if isfinite(prach_freqoffset_known)
    prach_freqoffset_candidates = prach_freqoffset_known;
else
    prach_freqoffset_candidates = 0:8;
end

fprintf('============================================================\n');
fprintf('  LTE Msg3 定向狙击解码 (v7 全面修正版)\n');
fprintf('  目标: Preamble %d, RNTI 0x%04X\n', preamble_idx, tc_rnti);
fprintf('  Msg3: NFrame=%d, NSubframe=%d, Delay=%dms\n', msg3_frame, msg3_sf, msg3_delay_ms);
fprintf('  Msg3附加时延偏置: %+0.3f ms\n', msg3_delay_bias_ms);
fprintf('  Msg1时间: MACCSV=%.6fs, 选中IQ=%.6fs (bias=%+.4fs)\n', ...
    approx_prach_sec_csv_input, approx_prach_sec, host_to_iq_time_bias_sec);
fprintf('  Msg1搜索基准: %.6fs\n', msg1_anchor_seed_sec);
fprintf('  兼容模式: manual_like=%d\n', manual_like_mode);
fprintf('  固定IQ锚点: %d\n', has_fixed_iq_anchor);
fprintf('  NCellID搜索范围: [%d:%d] (候选数=%d)\n', ncellid_candidates(1), ncellid_candidates(end), numel(ncellid_candidates));
fprintf('  Msg3 DMRS跳频默认: Hopping=%s\n', msg3_hopping_default);
fprintf('  Msg3 DMRS跳频候选: Hopping=%d\n', numel(msg3_hopping_candidates));
fprintf('  Msg3物理跳频候选: %d (default=%s)\n', numel(msg3_phy_hop_candidates), msg3_phy_hop_default);
fprintf('  Msg3 DMRS打分: %s\n', dmrs_corr_mode);
fprintf('  Msg3时域搜索窗: delta in [-%d, +%d] samples\n', msg3_search_half, msg3_search_half);
fprintf('  Msg3参数锁定: RAR=%d (RB候选=%d, CS候选=%d)\n', ...
    msg3_rar_lock_enable, numel(msg3_rb_start_candidates)*numel(msg3_rb_count_candidates), numel(msg3_cs_candidates));
fprintf('  Msg3基础循环移位候选: %d\n', numel(msg3_base_cshift_candidates));
fprintf('  Msg3 CFO补救: %d (coarse=%d点, fine=%d点, delta半宽=%d)\n', ...
    msg3_cfo_rescue_enable, numel(msg3_cfo_hz_coarse), numel(msg3_cfo_hz_fine), msg3_cfo_delta_half);
fprintf('  Msg3 CFO补救扩展维度: CShift候选=%d, TA倍率候选=%d\n', ...
    numel(msg3_cfo_cshift_candidates), numel(msg3_cfo_ta_scale_candidates));
fprintf('  Msg3 CFO补救解码预算: TopN=%d, corr>=max(%.2f, top1*%.2f), Short<=%d, RV<=%d, TBS<=%d, Turbo<=%d, Time<=%ds\n', ...
    msg3_cfo_decode_topn, msg3_cfo_decode_min_corr_abs, msg3_cfo_decode_min_corr_ratio, ...
    msg3_cfo_decode_max_shortened, msg3_cfo_decode_max_rv, msg3_cfo_decode_max_tbs, ...
    msg3_cfo_decode_max_turbo_calls, msg3_cfo_decode_max_seconds);
fprintf('  Msg3 CFO预估: CP=%d (probe半宽=%d, coarse=±%d/%dHz, fine=±%d/%dHz)\n', ...
    msg3_cfo_pre_enable, msg3_cfo_pre_delta_probe_half, msg3_cfo_pre_coarse_span_hz, msg3_cfo_pre_coarse_step_hz, ...
    msg3_cfo_pre_fine_span_hz, msg3_cfo_pre_fine_step_hz);
fprintf('  Msg3 CFO二次精调: %d (±%dHz / %dHz)\n', ...
    msg3_cfo_refine2_enable, msg3_cfo_refine2_span_hz, msg3_cfo_refine2_step_hz);
if msg3_cfo_rescue_enable
    fprintf('  Msg3 CFO扩展: edge=%d (margin=%dHz, span=±%dHz, step=%dHz)\n', ...
        msg3_cfo_expand_if_edge, msg3_cfo_edge_margin_hz, msg3_cfo_hz_expand_span, msg3_cfo_hz_expand_step);
end
fprintf('  Msg3 LCID硬门限: enable=%d, expected=%d (0=仅诊断,不拦截)\n', ...
    msg3_lcid_hard_gate_enable, msg3_expected_lcid);
fprintf('  Msg1双锚点评估: enable=%d, bias候选=[%s], tie_margin=%.3f\n', ...
    msg1_dual_anchor_enable, strtrim(sprintf('%+.4f ', msg1_dual_anchor_bias_candidates)), msg1_dual_anchor_score_tie_margin);
fprintf('============================================================\n\n');

%% ========================= [CFG DUMP] 本次解码生效参数一览 =========================
fprintf('--- [CFG] 本次解码生效参数 ---\n');
hs_disp = prach_highspeed_known;
if ~isfinite(hs_disp), hs_disp = 0; end
fprintf('  Msg1  : anchor=%.6fs  preamble=%d  PRACH=[SeqIdx=%d CShiftIdx=%d FreqOff=%d HighSpeed=%d]\n', ...
    approx_prach_sec, preamble_idx, ...
    prach_seqidx_candidates(1), prach_cshiftidx_candidates(1), prach_freqoffset_candidates(1), ...
    hs_disp);
fprintf('  Msg3  : frame=%d sf=%d  RB=[%d,+%d)  delay=%.3fms  TA_cmd=%d\n', ...
    msg3_frame, msg3_sf, msg3_rb_start, msg3_rb_count, msg3_delay_ms + msg3_delay_bias_ms, timing_offset_cmd);
fprintf('  Hints : NCellID=%d  TBS=%d  CS=%d  CShift=%d  SeqGroup=%d  RNTI=0x%04X\n', ...
    msg3_hint_ncellid, msg3_hint_tbs_first, msg3_hint_cs, msg3_hint_cshift_base, msg3_hint_seq_group, tc_rnti);
fprintf('  Search: NCellID_cands=[%s]  RB_count_cands=[%s]  delta=±%d\n', ...
    num2str(ncellid_candidates(:).'), num2str(msg3_rb_count_candidates(:).'), msg3_search_half);
fprintf('---\n\n');

%% ========================= 2. float32 IQ 格式自检 =========================
fprintf('--- [v7新增] float32 格式自检 ---\n');
try
    f = dir(binFile);
    if isempty(f)
        error('文件不存在: %s', binFile);
    end
    nBytes = f.bytes;
    fprintf('  文件大小: %.2f MB\n', nBytes / (1024*1024));
    if mod(nBytes, 8) ~= 0
        warning('文件字节数不是8的整数倍(%d)，与float32 I/Q交织不一致。', nBytes);
    end

    % 不能只看文件开头，开头可能是静音或零填充；改为多时刻抽样
    probeSec = unique([0, max(0, approx_prach_sec-0.05), approx_prach_sec, approx_prach_sec+0.05]);
    probeLen = max(2048, round(0.25e-3 * rawFs)); % 至少2048个复样点
    pkList = zeros(size(probeSec));
    rmsList = zeros(size(probeSec));

    for ii = 1:numel(probeSec)
        s0 = round(probeSec(ii) * rawFs);
        xChk = readIQBlock(binFile, s0, probeLen);
        pkList(ii) = max(abs(xChk));
        rmsList(ii) = sqrt(mean(abs(xChk).^2));
    end

    pkMax = max(pkList);
    rmsMax = max(rmsList);
    if all(isfinite(pkList)) && pkMax < 100 && rmsMax > 1e-8
        fprintf('  ✔ float32/IQ交织自检通过: peak=%.4e, rms=%.4e\n', pkMax, rmsMax);
    else
        fprintf('  ⚠ 警告: 自检异常(可能格式或路径不符) — peak=%.4e, rms=%.4e\n', pkMax, rmsMax);
        fprintf('    建议: 1)确认binFile路径 2)确认I/Q为float32交织 3)检查采集文件是否大量静音\n');
    end
catch e
    fprintf('  ⚠ 格式自检出错: %s\n', e.message);
end
fprintf('\n');

%% ========================= 3. 精确提取 Msg1 (匹配滤波) =========================
fprintf('--- 阶段1: 精确锁定 Msg1 (Preamble %d) ---\n', preamble_idx);

if msg1_dual_anchor_enable
    anchor_bias_candidates = unique(msg1_dual_anchor_bias_candidates(:).', 'stable');
else
    anchor_bias_candidates = 0;
end

best_anchor = [];
for ai = 1:numel(anchor_bias_candidates)
    bias_try = anchor_bias_candidates(ai);
    approx_try = msg1_anchor_seed_sec + bias_try;
    cand = runMsg1MfCandidateSearch( ...
        binFile, rawFs, detFs, decim, sf_det, preamble_idx, ...
        prach_seqidx_candidates, prach_cshiftidx_candidates, prach_freqoffset_candidates, ...
        approx_try, msg1_anchor_seed_sec, bias_try, msg3_nulrb, prach_highspeed_known);

    fprintf('  [锚点评估#%d] bias=%+0.4fs, approx=%.6fs, MF=%.4f, anchor=%.6fs, src=%s\n', ...
        ai, bias_try, cand.approx_prach_sec, cand.best_score, cand.msg1_anchor_det0/detFs, cand.msg1_anchor_src);

    if isempty(best_anchor)
        best_anchor = cand;
        continue;
    end

    if cand.best_score > best_anchor.best_score + msg1_dual_anchor_score_tie_margin
        best_anchor = cand;
    elseif abs(cand.best_score - best_anchor.best_score) <= msg1_dual_anchor_score_tie_margin
        if abs(cand.bias_sec) < abs(best_anchor.bias_sec)
            best_anchor = cand;
        end
    end
end

approx_prach_sec      = best_anchor.approx_prach_sec;
approx_prach_raw      = best_anchor.approx_prach_raw;
mf_raw_start          = best_anchor.mf_raw_start;
mf_raw_len            = best_anchor.mf_raw_len;
xDet_mf               = best_anchor.xDet_mf;
ue_p                  = best_anchor.ue_p;
prach_cfg_best        = best_anchor.prach_cfg_best;
prach_diag_top        = best_anchor.prach_diag_top;
chs_p                 = best_anchor.chs_p;
score                 = best_anchor.score;
approx_local_det      = best_anchor.approx_local_det;
gate_l                = best_anchor.gate_l;
gate_r                = best_anchor.gate_r;
global_best_score     = best_anchor.global_best_score;
global_best_local_idx = best_anchor.global_best_local_idx;
global_time_sec       = best_anchor.global_time_sec;
best_local_idx        = best_anchor.best_local_idx;
best_score            = best_anchor.best_score;
msg1_start_det0       = best_anchor.msg1_start_det0;
best_time_sec         = best_anchor.best_time_sec;
best_time_ms_in_window = best_anchor.best_time_ms_in_window;
time_err_ms_vs_expected = best_anchor.time_err_ms_vs_expected;
csv_msg1_det0         = best_anchor.csv_msg1_det0;
msg1_anchor_det0      = best_anchor.msg1_anchor_det0;
msg1_anchor_src       = best_anchor.msg1_anchor_src;

fprintf('  [锚点选择] 采用 bias=%+0.4fs -> approx=%.6fs, MF=%.4f, anchor=%.6fs\n', ...
    best_anchor.bias_sec, approx_prach_sec, best_score, msg1_anchor_det0/detFs);
fprintf('  ★ PRACH参数诊断最佳: SeqIdx=%d, CyclicShiftIdx=%d, FreqOffset=%d, 局部峰值=%.4f\n', ...
    chs_p.SeqIdx, chs_p.CyclicShiftIdx, chs_p.FreqOffset, prach_cfg_best.Score);
fprintf('  ★ PRACH参数Top3:\n');
disp(prach_diag_top(1:min(3, height(prach_diag_top)), :));

fprintf('  ★ 全局MF峰值(诊断): %.4f @ %.6f 秒\n', global_best_score, global_time_sec);
fprintf('  ★ 目标窗MF峰值(判决): %.4f (应 > 0.4)\n', best_score);
if best_score >= 0.1
    fprintf('  ★ Msg1 确切起始时间: %.6f 秒 (15.36Mhz 样点: %d)\n\n', ...
        best_time_sec, msg1_start_det0);
else
    fprintf('  ★ 低置信度噪声峰时间: %.6f 秒 (15.36Mhz 样点: %d)\n', ...
        best_time_sec, msg1_start_det0);
    fprintf('  ★ 与CSV预期 %.6f 秒偏差: %+8.3f ms\n\n', ...
        approx_prach_sec, time_err_ms_vs_expected);
end
fprintf('  ★ Msg1锚点来源: %s, 锚点时间: %.6f 秒\n\n', msg1_anchor_src, msg1_anchor_det0/detFs);

if has_fixed_iq_anchor
    msg1_anchor_det0 = round(approx_prach_sec_iq * detFs);
    msg1_anchor_src = 'AUTO_CFG_IQ锚点';
    fprintf('  ★ 覆盖Msg1锚点: 使用AUTO_CFG提供的IQ锚点 %.6f 秒 (det=%d)\n\n', ...
        approx_prach_sec_iq, msg1_anchor_det0);
end

% [v7新增] 打印Msg3预计接收时刻
ta_advance_raw_diag = timing_offset_cmd * 16;
ta_advance_det_diag = round(ta_advance_raw_diag / decim);
msg3_nominal_det    = msg1_anchor_det0 + round((msg3_delay_ms + msg3_delay_bias_ms) * sf_det);
msg3_start_det_est  = msg3_nominal_det - ta_advance_det_diag;
fprintf('  ★ [v7] Msg3预计位置: %.6f 秒 (样点 %d, TA补偿后 %d)\n\n', ...
    msg3_nominal_det/detFs, msg3_nominal_det, msg3_start_det_est);

if auto_show_plots
    figure('Name', 'Msg1 Preamble Detection', 'Color', 'w', 'Position', [100, 500, 800, 400]);
    plot((0:length(score)-1)/sf_det, score, 'LineWidth', 1.2, 'Color', [0 0.4470 0.7410]);
    hold on;
    plot((best_local_idx-1)/sf_det, best_score, 'ro', 'MarkerSize', 10, 'LineWidth', 2);
    plot((global_best_local_idx-1)/sf_det, global_best_score, 'ks', 'MarkerSize', 8, 'LineWidth', 1.8);
    xline((approx_local_det-1)/sf_det, 'g--', 'CSV预期点', 'LineWidth', 1.2);
    xline((gate_l-1)/sf_det, 'm:', '目标窗边界', 'LineWidth', 1.0);
    xline((gate_r-1)/sf_det, 'm:', 'LineWidth', 1.0);
    title(sprintf('Msg1 Preamble %d 匹配滤波 (最高得分: %.4f)', preamble_idx, best_score), 'FontSize', 14);
    xlabel('搜索窗口时间 (ms)', 'FontSize', 12);
    ylabel('归一化相关度', 'FontSize', 12);
    legend('MF分数曲线', '目标窗峰(用于判决)', '全局峰(仅诊断)', 'CSV预期点', 'Location', 'best');
    grid on;
    drawnow;
end

%% ========================= 附加：肉眼找 Msg3 时频图 =========================
if auto_show_plots
    fprintf('\n--- 正在生成 Msg1 之后的时频瀑布图，请用肉眼寻找 Msg3 能量块 ---\n');
end

% 观测窗从 (Msg1 + msg3_delay_ms - 1ms) 开始，覆盖 4ms，兼容7ms/11ms等配置
view_pre_ms  = max(0, msg3_delay_ms - 1);
view_start_det = max(0, msg1_anchor_det0 + round(view_pre_ms * sf_det));
view_len_det   = round(4 * sf_det);

rx_view = readIQBlock(binFile, view_start_det * decim, view_len_det * decim);
rx_view = resample(rx_view, 1, decim);

nfft_sp   = 1024;
win_sp    = hann(512, 'periodic');
noverlap_sp = 400;
[~, f_sp, t_sp, p_sp] = spectrogram(rx_view, win_sp, noverlap_sp, nfft_sp, detFs, 'centered');
p_db = 10 * log10(p_sp + eps);

% 标注线: 名义 msg3_delay_ms 对应窗内 1ms
nominal_delay_in_view  = (msg3_delay_ms + msg3_delay_bias_ms) - view_pre_ms;
ta_advance_det_view    = round((timing_offset_cmd * 16) / decim);
ta_advance_ms_view     = ta_advance_det_view / sf_det;
ta_corrected_in_view   = nominal_delay_in_view - ta_advance_ms_view;
if auto_show_plots
    figure('Name', 'Msg3 Search Spectrogram', 'Color', 'w', 'Position', [100, 100, 920, 620]);
    imagesc(t_sp * 1e3, f_sp / 1e6, p_db);
    axis xy;
    colormap(jet);
    cb = colorbar;
    ylabel(cb, 'Power (dB)');
    cl = prctile(p_db(:), [5 99]);
    if cl(2) - cl(1) < 5
        cl = [min(p_db(:)) max(p_db(:))];
    end
    caxis(cl);
    xlabel(sprintf('相对 Msg1+%dms 的时间 (ms)', view_pre_ms), 'FontSize', 12);
    ylabel('频率 (MHz)', 'FontSize', 12);
    title(sprintf('Msg1 后 %d~%dms 时频瀑布图 (Msg3 预计在 ~1ms 处)', view_pre_ms, view_pre_ms + 4), 'FontSize', 14);
    grid on;
    hold on;
    xline(nominal_delay_in_view, 'w--', sprintf('理论%gms', msg3_delay_ms), 'LineWidth', 1.8, 'LabelVerticalAlignment', 'middle');
    xline(ta_corrected_in_view, 'c-.', sprintf('TA修正点 %.3f ms', ta_corrected_in_view), ...
        'LineWidth', 1.8, 'LabelVerticalAlignment', 'bottom');
    drawnow;
end

if best_score < 0.1
    warning(['Preamble %d 得分过低(%.4f)，MF锁定不可靠。' ...
             '已自动回退使用CSV时间锚点继续执行Msg3盲搜。'], ...
             preamble_idx, best_score);
end

%% ========================= 4. Msg3 时域微调与移位盲搜 =========================
fprintf('--- 阶段2: Msg3 接收与 DMRS 盲搜 ---\n');

% [v7修正] NFrame=169, NSubframe=9
ue_m3 = struct( ...
    'NCellID',        0, ...
    'NULRB',          msg3_nulrb, ...
    'CyclicPrefixUL', 'Normal', ...
    'Hopping',        msg3_hopping_default, ...
    'SeqGroup',       msg3_hint_seq_group, ...
    'CyclicShift',    msg3_hint_cshift_base, ...
    'DuplexMode',     msg3_duplex_mode, ...
    'NTxAnts',        1, ...
    'NFrame',         msg3_frame, ...    % 目标无线帧
    'NSubframe',      msg3_sf, ...       % 目标子帧
    'RNTI',           tc_rnti);

chs_m3 = struct( ...
    'Modulation',     'QPSK', ...
    'PRBSet',         buildMsg3PrbSet(msg3_rb_start, msg3_rb_count, ue_m3.NULRB, msg3_phy_hop_default), ...
    'NLayers',        1, ...
    'RV',             0, ...
    'CyclicShift',    msg3_hint_cshift_base, ...
    'DynCyclicShift', msg3_hint_cs);
chs_m3.NTurboDecIts = msg3_turbo_dec_its;

ta_advance_raw = timing_offset_cmd * 16;
ta_advance_det = round(ta_advance_raw / decim);

% 可选: 用“日志真值PUSCH参数”做锚点偏移自校准
% 默认策略是“Msg1强锁定即不偏移”，阶段2仅通过delta做样点级微调
run_msg1_offset_scan = msg1_offset_scan_enable;
if strcmp(msg1_anchor_src, 'MF锁定') && best_score >= msg1_mf_lock_skip_offset_th
    run_msg1_offset_scan = false;
    fprintf('  [校准] 跳过Msg1锚点偏移: MF锁定分数=%.4f >= %.2f，严格使用Msg1锚点。\n', ...
        best_score, msg1_mf_lock_skip_offset_th);
end

if run_msg1_offset_scan
    fprintf('  [校准] 正在扫描 Msg1锚点偏移(粗扫+细扫)...\n');
    try
        ue_scan = ue_m3;
        ue_scan.NCellID = msg3_hint_ncellid;
        chs_scan = chs_m3;
        chs_scan.PRBSet = buildMsg3PrbSet(msg3_hint_rb_start, msg3_rb_count, ue_scan.NULRB, msg3_phy_hop_default);
        chs_scan.CyclicShift = msg3_hint_cshift_base;
        chs_scan.DynCyclicShift = msg3_hint_cs;
        dmrsIdx_scan = ltePUSCHDRSIndices(ue_scan, chs_scan);
        dmrsRef_scan = ltePUSCHDRS(ue_scan, chs_scan);
        Eref_scan = sum(abs(dmrsRef_scan).^2);

        coarse_best = -inf;
        coarse_off  = 0;
        for off_ms = msg1_offset_scan_coarse_ms
            anchor_try = msg1_anchor_det0 + round(off_ms * sf_det);
            est_nom_try = anchor_try + round((msg3_delay_ms + msg3_delay_bias_ms) * sf_det);
            est_start_try = est_nom_try - ta_advance_det + msg3_search_bias_det;

            rx_scan = resample(readIQBlock(binFile, ...
                (est_start_try - msg1_offset_scan_half) * decim, ...
                (sf_det + 2 * msg1_offset_scan_half) * decim), 1, decim);

            maxd_scan = min(msg1_offset_scan_half, length(rx_scan) - sf_det - msg1_offset_scan_half);
            if maxd_scan < -msg1_offset_scan_half
                continue;
            end

            local_best = -inf;
            for d = -msg1_offset_scan_half : 20 : maxd_scan
                s1 = msg1_offset_scan_half + 1 + d;
                e1 = s1 + sf_det - 1;
                if s1 < 1 || e1 > length(rx_scan), continue; end
                try
                    rg = lteSCFDMADemodulate(ue_scan, rx_scan(s1:e1));
                catch
                    continue;
                end
                rxD = rg(dmrsIdx_scan);
                cv = dmrsCorrMetric(dmrsRef_scan, rxD, dmrs_corr_mode);
                if cv <= 0, continue; end
                if cv > local_best
                    local_best = cv;
                end
            end

            if local_best > coarse_best
                coarse_best = local_best;
                coarse_off = off_ms;
            end
        end

        fine_best = -inf;
        best_off  = coarse_off;
        fine_list = coarse_off + msg1_offset_scan_fine_ms;
        for off_ms = fine_list
            anchor_try = msg1_anchor_det0 + round(off_ms * sf_det);
            est_nom_try = anchor_try + round((msg3_delay_ms + msg3_delay_bias_ms) * sf_det);
            est_start_try = est_nom_try - ta_advance_det + msg3_search_bias_det;

            rx_scan = resample(readIQBlock(binFile, ...
                (est_start_try - msg1_offset_scan_half) * decim, ...
                (sf_det + 2 * msg1_offset_scan_half) * decim), 1, decim);

            maxd_scan = min(msg1_offset_scan_half, length(rx_scan) - sf_det - msg1_offset_scan_half);
            if maxd_scan < -msg1_offset_scan_half
                continue;
            end

            local_best = -inf;
            for d = -msg1_offset_scan_half : 8 : maxd_scan
                s1 = msg1_offset_scan_half + 1 + d;
                e1 = s1 + sf_det - 1;
                if s1 < 1 || e1 > length(rx_scan), continue; end
                try
                    rg = lteSCFDMADemodulate(ue_scan, rx_scan(s1:e1));
                catch
                    continue;
                end
                rxD = rg(dmrsIdx_scan);
                cv = dmrsCorrMetric(dmrsRef_scan, rxD, dmrs_corr_mode);
                if cv <= 0, continue; end
                if cv > local_best
                    local_best = cv;
                end
            end

            if local_best > fine_best
                fine_best = local_best;
                best_off = off_ms;
            end
        end

        % 额外评估“零偏移”分数，避免被邻近非目标业务误牵引
        zero_off = 0;
        anchor_zero = msg1_anchor_det0 + round(zero_off * sf_det);
        est_nom_zero = anchor_zero + round((msg3_delay_ms + msg3_delay_bias_ms) * sf_det);
        est_start_zero = est_nom_zero - ta_advance_det + msg3_search_bias_det;
        rx_zero = resample(readIQBlock(binFile, ...
            (est_start_zero - msg1_offset_scan_half) * decim, ...
            (sf_det + 2 * msg1_offset_scan_half) * decim), 1, decim);
        maxd_zero = min(msg1_offset_scan_half, length(rx_zero) - sf_det - msg1_offset_scan_half);
        zero_best = -inf;
        if maxd_zero >= -msg1_offset_scan_half
            for d = -msg1_offset_scan_half : 8 : maxd_zero
                s1 = msg1_offset_scan_half + 1 + d;
                e1 = s1 + sf_det - 1;
                if s1 < 1 || e1 > length(rx_zero), continue; end
                try
                    rg = lteSCFDMADemodulate(ue_scan, rx_zero(s1:e1));
                catch
                    continue;
                end
                rxD = rg(dmrsIdx_scan);
                cv = dmrsCorrMetric(dmrsRef_scan, rxD, dmrs_corr_mode);
                if cv <= 0, continue; end
                if cv > zero_best
                    zero_best = cv;
                end
            end
        end

        accept_offset = true;
        reject_reason = '';
        gain_ratio = fine_best / max(zero_best, eps);
        if msg1_offset_guard_enable && strcmp(msg1_anchor_src, 'MF锁定')
            if abs(best_off) > msg1_offset_max_abs_ms_when_mf
                accept_offset = false;
                reject_reason = sprintf('MF强锚点下偏移过大(%+gms)', best_off);
            elseif isfinite(zero_best) && zero_best > 0 && gain_ratio < msg1_offset_min_gain_ratio
                accept_offset = false;
                reject_reason = sprintf('相对零偏移提升不足(%.3f/%.3f=%.2fx)', fine_best, zero_best, gain_ratio);
            end
        end

        if accept_offset
            msg1_anchor_det0 = msg1_anchor_det0 + round(best_off * sf_det);
            fprintf('  [校准] Msg1锚点偏移= %+g ms, 细扫最佳相关=%.4f, 零偏移=%.4f\n', ...
                best_off, fine_best, zero_best);
        else
            fprintf('  [校准] 保持原锚点(0ms)，拒绝偏移 %+g ms: %s\n', best_off, reject_reason);
            fprintf('         细扫最佳相关=%.4f, 零偏移=%.4f\n', fine_best, zero_best);
        end
    catch ME
        warning('Msg1偏移自校准失败，继续使用当前锚点。原因: %s', ME.message);
    end
elseif msg1_offset_scan_enable
    fprintf('  [校准] 已按策略保持Msg1原锚点(0ms偏移)。\n');
end

msg3_est_det_nominal = msg1_anchor_det0 + round((msg3_delay_ms + msg3_delay_bias_ms) * sf_det);
msg3_est_det_start   = msg3_est_det_nominal - ta_advance_det + msg3_search_bias_det;

fprintf('  TA补偿: timing_offset=%d -> 提前 %d(det) / %d(raw) 样点\n', ...
    timing_offset_cmd, ta_advance_det, ta_advance_raw);
fprintf('  Msg3名义起点(%.3fms): %d, TA补偿后起点: %d, 额外偏置: %+d\n', ...
    (msg3_delay_ms + msg3_delay_bias_ms), msg3_est_det_nominal, msg3_est_det_start, msg3_search_bias_det);

search_half = msg3_search_half;
if msg3_rxdet_resample_guard > 0
    guard_det = msg3_rxdet_resample_guard;
    start_det_full = msg3_est_det_start - search_half - guard_det;
    if start_det_full < 0
        guard_det = max(0, guard_det + start_det_full);
        start_det_full = msg3_est_det_start - search_half - guard_det;
    end
    len_det_full = sf_det + 2 * (search_half + guard_det);
    rxDet_m3_full = resample(readIQBlock(binFile, start_det_full * decim, len_det_full * decim), 1, decim);
    want_len = sf_det + 2 * search_half;
    s_trim = guard_det + 1;
    e_trim = s_trim + want_len - 1;
    if e_trim <= numel(rxDet_m3_full)
        rxDet_m3 = rxDet_m3_full(s_trim:e_trim);
    else
        rxDet_m3 = resample(readIQBlock(binFile, max(0, (msg3_est_det_start - search_half)) * decim, (sf_det + 2*search_half) * decim), 1, decim);
    end
else
    rxDet_m3 = resample(readIQBlock(binFile, max(0, (msg3_est_det_start - search_half)) * decim, (sf_det + 2*search_half) * decim), 1, decim);
end

best_corr    = -1;
best_delta   = 0;
best_cs      = 0;
best_cshift_base = ue_m3.CyclicShift;
best_rb_count = msg3_rb_count;
best_ncellid  = ue_m3.NCellID;
best_rxGrid   = [];
best_curve    = zeros(1, 2*search_half + 1);
best_chs_m3   = chs_m3;
best_ue_m3    = ue_m3;

max_delta_by_len = min(search_half, length(rxDet_m3) - sf_det - search_half);
if max_delta_by_len < -search_half
    error('Msg3窗口长度不足: length(rxDet_m3)=%d', length(rxDet_m3));
end
delta_vec = -search_half : max_delta_by_len;
n_delta   = numel(delta_vec);
rb_candidates      = msg3_rb_count_candidates(:).';
rb_start_candidates = msg3_rb_start_candidates(:).';
best_rb_start = msg3_rb_start;
best_phy_hop = msg3_phy_hop_default;
if max_delta_by_len < search_half
    fprintf('  [提示] delta右边界收缩: 原上限 %+d -> %+d\n', search_half, max_delta_by_len);
end

% [新增] 预解调前CFO估计: CP粗估 + DMRS粗细扫
cfo_final_hz = 0;
cfo_cp_hz = 0;
t_cfo_vec = (0:sf_det-1).' / detFs;
if msg3_cfo_pre_enable
    try
        ue_cfo_pre = ue_m3;
        ue_cfo_pre.NCellID = msg3_hint_ncellid;
        ue_cfo_pre.SeqGroup = msg3_hint_seq_group;
        ue_cfo_pre.CyclicShift = msg3_hint_cshift_base;
        chs_cfo_pre = chs_m3;
        chs_cfo_pre.PRBSet = buildMsg3PrbSet(msg3_hint_rb_start, msg3_rb_count, ue_cfo_pre.NULRB, msg3_phy_hop_default);
        chs_cfo_pre.CyclicShift = msg3_hint_cshift_base;
        chs_cfo_pre.DynCyclicShift = msg3_hint_cs;
        dmrsIdx_pre = ltePUSCHDRSIndices(ue_cfo_pre, chs_cfo_pre);
        dmrsRef_pre = ltePUSCHDRS(ue_cfo_pre, chs_cfo_pre);

        delta0 = min(max(0, delta_vec(1)), delta_vec(end));
        s0 = search_half + 1 + delta0;
        e0 = s0 + sf_det - 1;
        rx0 = rxDet_m3(s0:e0);

        cpLens = [80 repmat(72,1,6) 80 repmat(72,1,6)];
        symLens = cpLens + msg3_cfo_cp_nfft;
        symStart = cumsum([1, symLens(1:end-1)]);
        Rcp = 0;
        Ecp = 0;
        Etail = 0;
        for ii = 1:numel(cpLens)
            cp = cpLens(ii);
            idxCp = symStart(ii) + (0:cp-1);
            idxTail = idxCp + msg3_cfo_cp_nfft;
            if idxTail(end) > numel(rx0)
                continue;
            end
            xcp = rx0(idxCp);
            xtl = rx0(idxTail);
            Rcp = Rcp + sum(conj(xcp) .* xtl);
            Ecp = Ecp + sum(abs(xcp).^2);
            Etail = Etail + sum(abs(xtl).^2);
        end
        % CP相关相位: angle(Rcp)=2*pi*f0*Nfft/Fs, 因此f0估计使用正号。
        rho_cp = abs(Rcp) / max(sqrt(max(Ecp, eps) * max(Etail, eps)), eps);
        cfo_cp_hz = angle(Rcp) / (2*pi*(msg3_cfo_cp_nfft/detFs));
        if ~isfinite(cfo_cp_hz)
            cfo_cp_hz = 0;
        end

        % 若CP相关强度过低(典型: 纯噪声/空子帧/时域未对齐)，CP相位近似随机 => 不使用该粗估
        cp_trust = isfinite(rho_cp) && (rho_cp >= msg3_cfo_cp_min_rho);
        if ~cp_trust
            fprintf('  [CFO预估] CP粗估不可信: rho=%.3f < %.2f, 忽略CP起点(强制0Hz起点)\n', rho_cp, msg3_cfo_cp_min_rho);
            cfo_cp_hz = 0;
        end

        dprobe_half = min(msg3_cfo_pre_delta_probe_half, max(abs(delta_vec)));
        delta_probe_local = delta_vec(abs(delta_vec) <= dprobe_half);
        if isempty(delta_probe_local)
            delta_probe_local = delta_vec;
        end
        delta_probe_local = delta_probe_local(1:max(1,msg3_cfo_pre_delta_probe_step):end);

        % 覆盖全窗的稀疏探测点，避免真实delta远离0时“只在噪声上估CFO”
        step_g = max(1, msg3_cfo_pre_delta_probe_global_step);
        delta_probe_global = delta_vec(1:step_g:end);
        delta_probe = unique([0, delta_vec(1), delta_vec(end), delta_probe_local, delta_probe_global], 'stable');

        coarse_set = (cfo_cp_hz - msg3_cfo_pre_coarse_span_hz) : msg3_cfo_pre_coarse_step_hz : (cfo_cp_hz + msg3_cfo_pre_coarse_span_hz);
        coarse_best = -inf;
        coarse_best_cfo = cfo_cp_hz;
        for cfo_hz = coarse_set
            local_best = -inf;
            for delta_try = delta_probe
                s1 = search_half + 1 + delta_try;
                e1 = s1 + sf_det - 1;
                if s1 < 1 || e1 > length(rxDet_m3)
                    continue;
                end
                rx_sub = rxDet_m3(s1:e1);
                rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_hz * t_cfo_vec);
                try
                    rg = lteSCFDMADemodulate(ue_cfo_pre, rx_sub);
                catch
                    continue;
                end
                rxD = rg(dmrsIdx_pre);
                cv = dmrsCorrMetric(dmrsRef_pre, rxD, dmrs_corr_mode);
                if cv > local_best
                    local_best = cv;
                end
            end
            if local_best > coarse_best
                coarse_best = local_best;
                coarse_best_cfo = cfo_hz;
            end
        end

        fine_set = (coarse_best_cfo - msg3_cfo_pre_fine_span_hz) : msg3_cfo_pre_fine_step_hz : (coarse_best_cfo + msg3_cfo_pre_fine_span_hz);
        fine_best = coarse_best;
        fine_best_cfo = coarse_best_cfo;
        for cfo_hz = fine_set
            local_best = -inf;
            for delta_try = delta_probe
                s1 = search_half + 1 + delta_try;
                e1 = s1 + sf_det - 1;
                if s1 < 1 || e1 > length(rxDet_m3)
                    continue;
                end
                rx_sub = rxDet_m3(s1:e1);
                rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_hz * t_cfo_vec);
                try
                    rg = lteSCFDMADemodulate(ue_cfo_pre, rx_sub);
                catch
                    continue;
                end
                rxD = rg(dmrsIdx_pre);
                cv = dmrsCorrMetric(dmrsRef_pre, rxD, dmrs_corr_mode);
                if cv > local_best
                    local_best = cv;
                end
            end
            if local_best > fine_best
                fine_best = local_best;
                fine_best_cfo = cfo_hz;
            end
        end

        % 在“0Hz/估计值/历史强先验(-2200Hz)”之间做保底比拼，避免估计偶发跑偏
        cfo_bootstrap_set = [0, fine_best_cfo];
        if msg3_cfo_seed_enable
            cfo_bootstrap_set = [cfo_bootstrap_set, msg3_cfo_seed_candidates(:).'];
        end
        cfo_bootstrap_set = unique(cfo_bootstrap_set, 'stable');

        boot_best = -inf;
        boot_best_cfo = fine_best_cfo;
        for cfo_hz = cfo_bootstrap_set
            local_best = -inf;
            for delta_try = delta_probe
                s1 = search_half + 1 + delta_try;
                e1 = s1 + sf_det - 1;
                if s1 < 1 || e1 > length(rxDet_m3)
                    continue;
                end
                rx_sub = rxDet_m3(s1:e1);
                rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_hz * t_cfo_vec);
                try
                    rg = lteSCFDMADemodulate(ue_cfo_pre, rx_sub);
                catch
                    continue;
                end
                rxD = rg(dmrsIdx_pre);
                cv = dmrsCorrMetric(dmrsRef_pre, rxD, dmrs_corr_mode);
                if cv > local_best
                    local_best = cv;
                end
            end
            if local_best > boot_best
                boot_best = local_best;
                boot_best_cfo = cfo_hz;
            end
        end

        cfo_final_hz = boot_best_cfo;
        cfo_final_corr = boot_best;

        % 全范围fallback: 当局部估计不可靠时，覆盖全频段避免“窗口跑偏”
        if msg3_cfo_global_fallback_enable
            global_set = (-msg3_cfo_global_span_hz) : msg3_cfo_global_step_hz : msg3_cfo_global_span_hz;
            global_best = -inf;
            global_best_cfo = cfo_final_hz;
            for cfo_hz = global_set
                local_best = -inf;
                for delta_try = delta_probe
                    s1 = search_half + 1 + delta_try;
                    e1 = s1 + sf_det - 1;
                    if s1 < 1 || e1 > length(rxDet_m3)
                        continue;
                    end
                    rx_sub = rxDet_m3(s1:e1);
                    rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_hz * t_cfo_vec);
                    try
                        rg = lteSCFDMADemodulate(ue_cfo_pre, rx_sub);
                    catch
                        continue;
                    end
                    rxD = rg(dmrsIdx_pre);
                    cv = dmrsCorrMetric(dmrsRef_pre, rxD, dmrs_corr_mode);
                    if cv > local_best
                        local_best = cv;
                    end
                end
                if local_best > global_best
                    global_best = local_best;
                    global_best_cfo = cfo_hz;
                end
            end

            global_fine_set = (global_best_cfo - msg3_cfo_global_fine_span_hz) : msg3_cfo_global_fine_step_hz : (global_best_cfo + msg3_cfo_global_fine_span_hz);
            global_fine_best = global_best;
            global_fine_cfo = global_best_cfo;
            for cfo_hz = global_fine_set
                local_best = -inf;
                for delta_try = delta_probe
                    s1 = search_half + 1 + delta_try;
                    e1 = s1 + sf_det - 1;
                    if s1 < 1 || e1 > length(rxDet_m3)
                        continue;
                    end
                    rx_sub = rxDet_m3(s1:e1);
                    rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_hz * t_cfo_vec);
                    try
                        rg = lteSCFDMADemodulate(ue_cfo_pre, rx_sub);
                    catch
                        continue;
                    end
                    rxD = rg(dmrsIdx_pre);
                    cv = dmrsCorrMetric(dmrsRef_pre, rxD, dmrs_corr_mode);
                    if cv > local_best
                        local_best = cv;
                    end
                end
                if local_best > global_fine_best
                    global_fine_best = local_best;
                    global_fine_cfo = cfo_hz;
                end
            end

            if global_fine_best > cfo_final_corr
                cfo_final_hz = global_fine_cfo;
                cfo_final_corr = global_fine_best;
            end
        end

        % 若最终DMRS分数仍很低，说明delta_probe很可能没覆盖到真实信号(或SNR极差)，
        % 此时任何“随机CFO”都可能把后续DMRS盲搜带偏；回退0Hz更安全。
        if ~isfinite(cfo_final_corr) || cfo_final_corr < msg3_cfo_pre_min_trust_dmrs
            fprintf('  [CFO预估] 结果不可信: DMRS=%.4f < %.2f, 回退0Hz避免噪声骗CFO\n', ...
                cfo_final_corr, msg3_cfo_pre_min_trust_dmrs);
            cfo_final_hz = 0;
        end

        fprintf('  [CFO预估] CP粗估=%+0.1f Hz (rho=%.3f), 粗细扫=%+0.1f Hz (DMRS=%.4f), 保底选择=%+0.1f Hz (DMRS=%.4f), 全频fallback=%+0.1f Hz (DMRS=%.4f)\n', ...
            cfo_cp_hz, rho_cp, fine_best_cfo, fine_best, boot_best_cfo, boot_best, cfo_final_hz, cfo_final_corr);
    catch ME
        warning('[CFO预估] 失败，回退到0Hz。原因: %s', ME.message);
        cfo_final_hz = 0;
    end
end

fprintf('  预解调 %d 个时域偏移点...\n', n_delta);
rxGrid_cache = cell(n_delta, 1);
valid_delta  = false(n_delta, 1);
for k = 1:n_delta
    delta = delta_vec(k);
    s1 = search_half + 1 + delta;
    e1 = s1 + sf_det - 1;
    if s1 < 1 || e1 > length(rxDet_m3)
        continue;
    end
    try
        rx_sub = rxDet_m3(s1:e1);
        if abs(cfo_final_hz) > 1e-9
            rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_final_hz * t_cfo_vec);
        end
        rxGrid_cache{k} = lteSCFDMADemodulate(ue_m3, rx_sub);
        valid_delta(k)  = true;
    catch
    end
    if mod(k, 200) == 0 || k == n_delta
        fprintf('    预解调进度: %d/%d\n', k, n_delta);
    end
end

if ~any(valid_delta)
    error('Msg3 预解调失败：所有delta点都无法完成SC-FDMA解调。');
end

n_start = numel(rb_start_candidates);
n_rb    = numel(rb_candidates);
n_phy   = numel(msg3_phy_hop_candidates);
dmrsIdx_cache  = cell(n_start, n_rb, n_phy);
rxD_cache      = cell(n_start, n_rb, n_phy, n_delta);
exrx_cache     = zeros(n_start, n_rb, n_phy, n_delta);
valid_rb_cfg   = false(n_start, n_rb, n_phy);

for is = 1:n_start
    rb_start_try = rb_start_candidates(is);
    for irb = 1:n_rb
        rb_count = rb_candidates(irb);
        for iphy = 1:n_phy
            phy_hop_try = msg3_phy_hop_candidates{iphy};
            prb_set = buildMsg3PrbSet(rb_start_try, rb_count, ue_m3.NULRB, phy_hop_try);
            if isempty(prb_set)
                continue;
            end

            chs_tmp = chs_m3;
            chs_tmp.PRBSet = prb_set;
            try
                dmrsIdx_cache{is, irb, iphy} = ltePUSCHDRSIndices(ue_m3, chs_tmp);
            catch
                continue;
            end
            valid_rb_cfg(is, irb, iphy) = true;

            for k = 1:n_delta
                if ~valid_delta(k), continue; end
                rxD = rxGrid_cache{k}(dmrsIdx_cache{is, irb, iphy});
                rxD_cache{is, irb, iphy, k}  = rxD;
                exrx_cache(is, irb, iphy, k) = sum(abs(rxD).^2);
            end
        end
    end
end

cs_candidates = msg3_cs_candidates(:).';
base_cshift_candidates = msg3_base_cshift_candidates(:).';
hopping_candidates = msg3_hopping_candidates;
nsf_candidates = 0:9;   % sweep all subframes — correct NSubframe affects DMRS cyclic-shift hopping (n_PN)
total_cfg = numel(ncellid_candidates) * nnz(valid_rb_cfg) * numel(cs_candidates) * numel(base_cshift_candidates) * ...
            numel(hopping_candidates) * numel(nsf_candidates);
if total_cfg == 0
    error('没有可用的RB配置可供盲搜，请检查候选参数。');
end
cfg_idx = 0;
t_cfg   = tic;
hyp = struct('corr',{}, 'adj',{}, 'k',{}, 'delta',{}, 'cs',{}, ...
             'cshift_base',{}, 'rb_start',{}, 'rb_count',{}, 'ncellid',{}, ...
             'hopping',{}, 'phy_hop',{}, 'is',{}, 'irb',{}, 'iphy',{}, 'nsf',{});

for hop_i = 1:numel(hopping_candidates)
    hopping_try = hopping_candidates{hop_i};
    ue_m3.Hopping = hopping_try;

    for ncellid = ncellid_candidates
        ue_m3.NCellID = ncellid;
        for is = 1:n_start
            rb_start_try = rb_start_candidates(is);
            for irb = 1:n_rb
                rb_count    = rb_candidates(irb);
                for iphy = 1:n_phy
                    if ~valid_rb_cfg(is, irb, iphy), continue; end
                    phy_hop_try = msg3_phy_hop_candidates{iphy};
                    chs_m3.PRBSet = buildMsg3PrbSet(rb_start_try, rb_count, ue_m3.NULRB, phy_hop_try);

                    for cshift_base = base_cshift_candidates
                        ue_m3.CyclicShift = cshift_base;
                        chs_m3.CyclicShift = cshift_base;
                        for cs = cs_candidates
                            chs_m3.DynCyclicShift = cs;
                            for nsf = nsf_candidates
                            cfg_idx = cfg_idx + 1;
                            ue_m3.NSubframe = nsf;
                            dmrsRef  = ltePUSCHDRS(ue_m3, chs_m3);
                            current_curve = zeros(1, n_delta);

                            for k = 1:n_delta
                                if ~valid_delta(k), continue; end
                                ExRx = exrx_cache(is, irb, iphy, k);
                                if ExRx < eps, continue; end
                                rxD  = rxD_cache{is, irb, iphy, k};
                                cv   = dmrsCorrMetric(dmrsRef, rxD, dmrs_corr_mode);
                                current_curve(k) = cv;
                                if cv > best_corr
                                    best_corr     = cv;
                                    best_delta    = delta_vec(k);
                                    best_cs       = cs;
                                    best_cshift_base = cshift_base;
                                    best_rb_start = rb_start_try;
                                    best_rb_count = rb_count;
                                    best_phy_hop  = phy_hop_try;
                                    best_ncellid  = ncellid;
                                    best_rxGrid   = rxGrid_cache{k};
                                    best_chs_m3   = chs_m3;
                                    best_ue_m3    = ue_m3;
                                end
                            end

                            [sorted_corr, sorted_idx] = sort(current_curve, 'descend');
                            kept_idx = [];
                            for kp = 1:numel(sorted_idx)
                                if numel(kept_idx) >= msg3_peaks_per_cfg
                                    break;
                                end
                                kk = sorted_idx(kp);
                                cc = sorted_corr(kp);
                                if cc <= 0
                                    break;
                                end
                                if ~isempty(kept_idx) && any(abs(delta_vec(kk) - delta_vec(kept_idx)) < msg3_peak_guard_samples)
                                    continue;
                                end
                                kept_idx(end+1) = kk; %#ok<SAGROW>

                                cfg_adj = cc;
                                if msg3_hint_enable
                                    if ncellid == msg3_hint_ncellid,      cfg_adj = cfg_adj + 0.03; end
                                    if rb_start_try == msg3_hint_rb_start, cfg_adj = cfg_adj + 0.03; end
                                    if cs == msg3_hint_cs,                 cfg_adj = cfg_adj + 0.02; end
                                    if cshift_base == msg3_hint_cshift_base, cfg_adj = cfg_adj + 0.01; end
                                end
                                if msg3_is_rar_grant && strcmpi(phy_hop_try, 'type2')
                                    cfg_adj = cfg_adj + 0.02;
                                end
                                hyp(end+1) = struct( ...
                                    'corr',     cc, ...
                                    'adj',      cfg_adj, ...
                                    'k',        kk, ...
                                    'delta',    delta_vec(kk), ...
                                    'cs',       cs, ...
                                    'cshift_base', cshift_base, ...
                                    'rb_start', rb_start_try, ...
                                    'rb_count', rb_count, ...
                                    'ncellid',  ncellid, ...
                                    'hopping',  hopping_try, ...
                                    'phy_hop',  phy_hop_try, ...
                                    'is',       is, ...
                                    'irb',      irb, ...
                                    'iphy',     iphy, ...
                                    'nsf',      nsf);
                            end

                            if mod(cfg_idx, max(1, round(total_cfg/10))) == 0 || cfg_idx == total_cfg
                                elapsed = toc(t_cfg);
                                eta = elapsed / cfg_idx * (total_cfg - cfg_idx);
                                fprintf('  DMRS盲搜进度: %d/%d (%.1f%%), 用时 %.1fs, 预计剩余 %.1fs\n', ...
                                    cfg_idx, total_cfg, 100*cfg_idx/total_cfg, elapsed, eta);
                            end
                            end   % nsf
                        end
                    end
                end
            end
        end
    end
end

if isempty(hyp)
    error('DMRS盲搜未生成任何可用候选。');
end

[~, ord_h]   = sort([hyp.adj], 'descend');
hyp          = hyp(ord_h);

% 强制将“日志真值结构候选”前置，避免Top-K截断掉关键候选
force_mask = ([hyp.ncellid] == msg3_hint_ncellid) & ...
             ([hyp.rb_start] == msg3_hint_rb_start) & ...
             ([hyp.cs] == msg3_hint_cs);
if any(force_mask)
    hyp_force = hyp(force_mask);
    [~, of] = sort([hyp_force.corr], 'descend');
    hyp = [hyp_force(of), hyp(~force_mask)];
end

msg3_decode_topk_eff = min(msg3_decode_topk_max, max(msg3_decode_topk, numel(ncellid_candidates)));
n_hyp_decode = min(msg3_decode_topk_eff, numel(hyp));
hyp_decode   = hyp(1:n_hyp_decode);

% 用Top-K中的最大相关候选作为“最佳相关”参考，避免强制前置候选拉低判决
[best_corr, lead_rel] = max([hyp_decode.corr]);
lead          = hyp_decode(lead_rel);
best_delta    = lead.delta;
best_cs       = lead.cs;
best_cshift_base = lead.cshift_base;
best_rb_start = lead.rb_start;
best_rb_count = lead.rb_count;
best_phy_hop  = lead.phy_hop;
best_ncellid  = lead.ncellid;
best_rxGrid   = rxGrid_cache{lead.k};

best_ue_m3 = ue_m3;
best_ue_m3.NCellID = best_ncellid;
best_ue_m3.Hopping = lead.hopping;
best_ue_m3.SeqGroup = msg3_hint_seq_group;
best_ue_m3.CyclicShift = best_cshift_base;
best_ue_m3.NSubframe = lead.nsf;   % use swept NSubframe — affects DMRS cyclic-shift hopping (n_PN)
best_chs_m3 = chs_m3;
best_chs_m3.PRBSet = buildMsg3PrbSet(best_rb_start, best_rb_count, best_ue_m3.NULRB, best_phy_hop);
best_chs_m3.DynCyclicShift = best_cs;
best_chs_m3.CyclicShift = best_cshift_base;
cfo_refine2_pre_hz = cfo_final_hz;

% [新增] DMRS盲搜后CFO二次超精细扫: 固定最佳结构与delta，再在±500Hz做5Hz步进
if msg3_cfo_refine2_enable && ~isempty(hyp_decode)
    try
        ue_ref2 = best_ue_m3;
        chs_ref2 = best_chs_m3;
        dmrsIdx_ref2 = ltePUSCHDRSIndices(ue_ref2, chs_ref2);
        dmrsRef_ref2 = ltePUSCHDRS(ue_ref2, chs_ref2);

        s_fix = search_half + 1 + best_delta;
        e_fix = s_fix + sf_det - 1;
        if s_fix >= 1 && e_fix <= length(rxDet_m3)
            refine2_span_eff = msg3_cfo_refine2_span_hz;
            if msg3_cfo_pre_enable
                refine2_span_eff = max(refine2_span_eff, abs(cfo_final_hz - cfo_cp_hz) + msg3_cfo_refine2_guard_hz);
            end
            refine2_span_eff = min(refine2_span_eff, msg3_cfo_refine2_span_max_hz);

            cfo_scan2 = (cfo_final_hz - refine2_span_eff) : msg3_cfo_refine2_step_hz : (cfo_final_hz + refine2_span_eff);
            cfo2_best = cfo_final_hz;
            cfo2_best_corr = -inf;

            for cfo_hz = cfo_scan2
                rx_sub = rxDet_m3(s_fix:e_fix);
                rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_hz * t_cfo_vec);
                try
                    rg = lteSCFDMADemodulate(ue_ref2, rx_sub);
                catch
                    continue;
                end
                rxD = rg(dmrsIdx_ref2);
                cv = dmrsCorrMetric(dmrsRef_ref2, rxD, dmrs_corr_mode);
                if cv > cfo2_best_corr
                    cfo2_best_corr = cv;
                    cfo2_best = cfo_hz;
                end
            end

            % 局部扫贴边通常意味着窗口截断而非真正收敛
            hit_edge_local = false;
            if ~isempty(cfo_scan2) && isfinite(cfo2_best)
                if abs(cfo2_best - cfo_scan2(1)) <= (msg3_cfo_refine2_step_hz + eps) || ...
                   abs(cfo2_best - cfo_scan2(end)) <= (msg3_cfo_refine2_step_hz + eps)
                    hit_edge_local = true;
                end
            end

            % [改进] 若局部扫贴边，先把中心移动到贴边点再扫一轮(避免不必要的全局兜底)
            if msg3_cfo_refine2_edge_iter_enable && hit_edge_local && msg3_cfo_refine2_edge_iter_max > 0
                for it = 1:msg3_cfo_refine2_edge_iter_max
                    cfo_center_it = cfo2_best;
                    fprintf('  [CFO二次精调] edge-iter#%d/%d: recenter=%+0.1fHz, span=±%dHz ...\n', ...
                        it, msg3_cfo_refine2_edge_iter_max, cfo_center_it, refine2_span_eff);
                    cfo_scan2_it = (cfo_center_it - refine2_span_eff) : msg3_cfo_refine2_step_hz : (cfo_center_it + refine2_span_eff);
                    if isempty(cfo_scan2_it)
                        break;
                    end

                    cfo2_best_it = cfo_center_it;
                    cfo2_best_corr_it = -inf;
                    for cfo_hz = cfo_scan2_it
                        rx_sub = rxDet_m3(s_fix:e_fix);
                        rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_hz * t_cfo_vec);
                        try
                            rg = lteSCFDMADemodulate(ue_ref2, rx_sub);
                        catch
                            continue;
                        end
                        rxD = rg(dmrsIdx_ref2);
                        cv = dmrsCorrMetric(dmrsRef_ref2, rxD, dmrs_corr_mode);
                        if cv > cfo2_best_corr_it
                            cfo2_best_corr_it = cv;
                            cfo2_best_it = cfo_hz;
                        end
                    end

                    if isfinite(cfo2_best_corr_it) && cfo2_best_corr_it > cfo2_best_corr
                        cfo2_best_corr = cfo2_best_corr_it;
                        cfo2_best = cfo2_best_it;
                    end

                    hit_edge_local = false;
                    if abs(cfo2_best - cfo_scan2_it(1)) <= (msg3_cfo_refine2_step_hz + eps) || ...
                       abs(cfo2_best - cfo_scan2_it(end)) <= (msg3_cfo_refine2_step_hz + eps)
                        hit_edge_local = true;
                    end

                    fprintf('  [CFO二次精调] edge-iter结果: best=%.4f @ CFO=%+0.1fHz (edge=%d)\n', ...
                        cfo2_best_corr, cfo2_best, hit_edge_local);

                    if ~hit_edge_local
                        break;
                    end
                end
            end

            % [新增] 全局兜底: 当局部扫贴边/跑偏时，在更大范围内重新找CFO
            if msg3_cfo_refine2_global_enable && (hit_edge_local || abs(cfo2_best) >= msg3_cfo_refine2_global_trigger_abs_hz)
                fprintf('  [CFO二次精调] 局部扫疑似截断/跑偏: local_best=%.4f @ CFO=%+0.1fHz (edge=%d)，触发全局兜底扫描...\n', ...
                    cfo2_best_corr, cfo2_best, hit_edge_local);

                % 在 best_delta 附近做小范围 delta 扫描，避免“CFO对但delta没踩中”导致全局扫误判
                delta_probe_g = best_delta + (-msg3_cfo_delta_refine_half : msg3_cfo_refine2_global_delta_step : msg3_cfo_delta_refine_half);
                delta_probe_g = delta_probe_g(delta_probe_g >= delta_vec(1) & delta_probe_g <= delta_vec(end));
                if isempty(delta_probe_g)
                    delta_probe_g = best_delta;
                end

                global_best_corr = -inf;
                global_best_cfo  = 0;
                global_best_delta = best_delta;

                for cfo_hz = msg3_cfo_hz_coarse
                    local_best_corr = -inf;
                    local_best_delta = best_delta;
                    for delta_try = delta_probe_g
                        s2 = search_half + 1 + delta_try;
                        e2 = s2 + sf_det - 1;
                        if s2 < 1 || e2 > length(rxDet_m3)
                            continue;
                        end
                        rx_sub = rxDet_m3(s2:e2);
                        rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_hz * t_cfo_vec);
                        try
                            rg = lteSCFDMADemodulate(ue_ref2, rx_sub);
                        catch
                            continue;
                        end
                        rxD = rg(dmrsIdx_ref2);
                        cv = dmrsCorrMetric(dmrsRef_ref2, rxD, dmrs_corr_mode);
                        if cv > local_best_corr
                            local_best_corr = cv;
                            local_best_delta = delta_try;
                        end
                    end

                    if local_best_corr > global_best_corr
                        global_best_corr = local_best_corr;
                        global_best_cfo  = cfo_hz;
                        global_best_delta = local_best_delta;
                    end
                end

                % 全局粗扫后，在最佳附近做5Hz细扫(使用粗扫得到的delta)
                fine_span_g = msg3_cfo_refine2_global_fine_span_hz;
                fine_set_g = (global_best_cfo - fine_span_g) : msg3_cfo_refine2_step_hz : (global_best_cfo + fine_span_g);
                global_fine_best = global_best_corr;
                global_fine_cfo  = global_best_cfo;

                s2 = search_half + 1 + global_best_delta;
                e2 = s2 + sf_det - 1;
                if s2 >= 1 && e2 <= length(rxDet_m3)
                    for cfo_hz = fine_set_g
                        rx_sub = rxDet_m3(s2:e2);
                        rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_hz * t_cfo_vec);
                        try
                            rg = lteSCFDMADemodulate(ue_ref2, rx_sub);
                        catch
                            continue;
                        end
                        rxD = rg(dmrsIdx_ref2);
                        cv = dmrsCorrMetric(dmrsRef_ref2, rxD, dmrs_corr_mode);
                        if cv > global_fine_best
                            global_fine_best = cv;
                            global_fine_cfo  = cfo_hz;
                        end
                    end
                end

                fprintf('  [CFO二次精调] 全局兜底结果: best=%.4f @ CFO=%+0.1fHz (delta=%+d)\n', ...
                    global_fine_best, global_fine_cfo, global_best_delta);

                if isfinite(global_fine_best) && (global_fine_best > cfo2_best_corr + msg3_cfo_refine2_global_min_improve)
                    cfo2_best_corr = global_fine_best;
                    cfo2_best = global_fine_cfo;
                end
            end

            if isfinite(cfo2_best_corr) && cfo2_best_corr > best_corr
                fprintf('  [CFO二次精调] span=±%dHz, corr %.4f -> %.4f, CFO %+0.1f -> %+0.1f Hz，重建预解调缓存...\n', ...
                    refine2_span_eff, best_corr, cfo2_best_corr, cfo_final_hz, cfo2_best);
                cfo_final_hz = cfo2_best;

                rxGrid_cache = cell(n_delta, 1);
                valid_delta  = false(n_delta, 1);
                for k = 1:n_delta
                    delta = delta_vec(k);
                    s1 = search_half + 1 + delta;
                    e1 = s1 + sf_det - 1;
                    if s1 < 1 || e1 > length(rxDet_m3)
                        continue;
                    end
                    try
                        rx_sub = rxDet_m3(s1:e1);
                        rx_sub = rx_sub(:) .* exp(-1j * 2 * pi * cfo_final_hz * t_cfo_vec);
                        rxGrid_cache{k} = lteSCFDMADemodulate(ue_m3, rx_sub);
                        valid_delta(k)  = true;
                    catch
                    end
                end

                if ~any(valid_delta)
                    error('CFO二次精调后，所有delta点解调均失败。');
                end

                for is = 1:n_start
                    for irb = 1:n_rb
                        for iphy = 1:n_phy
                            if ~valid_rb_cfg(is, irb, iphy), continue; end
                            for k = 1:n_delta
                                if ~valid_delta(k), continue; end
                                rxD = rxGrid_cache{k}(dmrsIdx_cache{is, irb, iphy});
                                rxD_cache{is, irb, iphy, k}  = rxD;
                                exrx_cache(is, irb, iphy, k) = sum(abs(rxD).^2);
                            end
                        end
                    end
                end

                for hi = 1:numel(hyp)
                    h = hyp(hi);
                    if h.is < 1 || h.is > n_start || h.irb < 1 || h.irb > n_rb || ...
                       h.iphy < 1 || h.iphy > n_phy || ~valid_rb_cfg(h.is, h.irb, h.iphy)
                        hyp(hi).corr = -inf;
                        hyp(hi).adj = -inf;
                        continue;
                    end

                    ue_tmp = ue_m3;
                    ue_tmp.NCellID = h.ncellid;
                    ue_tmp.Hopping = h.hopping;
                    ue_tmp.SeqGroup = msg3_hint_seq_group;
                    ue_tmp.CyclicShift = h.cshift_base;
                    ue_tmp.NSubframe = h.nsf;   % restore swept NSubframe for this hypothesis
                    chs_tmp = chs_m3;
                    chs_tmp.PRBSet = buildMsg3PrbSet(h.rb_start, h.rb_count, ue_tmp.NULRB, h.phy_hop);
                    chs_tmp.CyclicShift = h.cshift_base;
                    chs_tmp.DynCyclicShift = h.cs;
                    dmrs_tmp = ltePUSCHDRS(ue_tmp, chs_tmp);

                    curve_tmp = zeros(1, n_delta);
                    k_lo = max(1, h.k - msg3_peak_guard_samples);
                    k_hi = min(n_delta, h.k + msg3_peak_guard_samples);
                    for k = k_lo:k_hi
                        if ~valid_delta(k), continue; end
                        ExRx = exrx_cache(h.is, h.irb, h.iphy, k);
                        if ExRx < eps, continue; end
                        rxD  = rxD_cache{h.is, h.irb, h.iphy, k};
                        curve_tmp(k) = dmrsCorrMetric(dmrs_tmp, rxD, dmrs_corr_mode);
                    end

                    [corr_new, k_new] = max(curve_tmp);
                    if corr_new <= 0
                        for k = 1:n_delta
                            if ~valid_delta(k), continue; end
                            ExRx = exrx_cache(h.is, h.irb, h.iphy, k);
                            if ExRx < eps, continue; end
                            rxD  = rxD_cache{h.is, h.irb, h.iphy, k};
                            curve_tmp(k) = dmrsCorrMetric(dmrs_tmp, rxD, dmrs_corr_mode);
                        end
                        [corr_new, k_new] = max(curve_tmp);
                    end
                    hyp(hi).corr = corr_new;
                    hyp(hi).k = k_new;
                    hyp(hi).delta = delta_vec(k_new);

                    adj_new = corr_new;
                    if msg3_hint_enable
                        if h.ncellid == msg3_hint_ncellid,      adj_new = adj_new + 0.03; end
                        if h.rb_start == msg3_hint_rb_start,     adj_new = adj_new + 0.03; end
                        if h.cs == msg3_hint_cs,                 adj_new = adj_new + 0.02; end
                        if h.cshift_base == msg3_hint_cshift_base, adj_new = adj_new + 0.01; end
                    end
                    if msg3_is_rar_grant && isfield(h, 'phy_hop') && strcmpi(h.phy_hop, 'type2')
                        adj_new = adj_new + 0.02;
                    end
                    hyp(hi).adj = adj_new;
                end

                hyp = hyp([hyp.corr] > 0);
                if isempty(hyp)
                    error('CFO二次精调后无有效DMRS候选。');
                end

                [~, ord_h] = sort([hyp.adj], 'descend');
                hyp = hyp(ord_h);

                force_mask = ([hyp.ncellid] == msg3_hint_ncellid) & ...
                             ([hyp.rb_start] == msg3_hint_rb_start) & ...
                             ([hyp.cs] == msg3_hint_cs);
                if any(force_mask)
                    hyp_force = hyp(force_mask);
                    [~, of] = sort([hyp_force.corr], 'descend');
                    hyp = [hyp_force(of), hyp(~force_mask)];
                end

                msg3_decode_topk_eff = min(msg3_decode_topk_max, max(msg3_decode_topk, numel(ncellid_candidates)));
                n_hyp_decode = min(msg3_decode_topk_eff, numel(hyp));
                hyp_decode   = hyp(1:n_hyp_decode);
                [best_corr, lead_rel] = max([hyp_decode.corr]);
                lead          = hyp_decode(lead_rel);
                best_delta    = lead.delta;
                best_cs       = lead.cs;
                best_cshift_base = lead.cshift_base;
                best_rb_start = lead.rb_start;
                best_rb_count = lead.rb_count;
                best_phy_hop  = lead.phy_hop;
                best_ncellid  = lead.ncellid;
                best_rxGrid   = rxGrid_cache{lead.k};

                best_ue_m3 = ue_m3;
                best_ue_m3.NCellID = best_ncellid;
                best_ue_m3.Hopping = lead.hopping;
                best_ue_m3.SeqGroup = msg3_hint_seq_group;
                best_ue_m3.CyclicShift = best_cshift_base;
                best_ue_m3.NSubframe = lead.nsf;   % use swept NSubframe
                best_chs_m3 = chs_m3;
                best_chs_m3.PRBSet = buildMsg3PrbSet(best_rb_start, best_rb_count, best_ue_m3.NULRB, best_phy_hop);
                best_chs_m3.DynCyclicShift = best_cs;
                best_chs_m3.CyclicShift = best_cshift_base;
            else
                fprintf('  [CFO二次精调] 无增益: span=±%dHz, 当前best_corr=%.4f, 精调峰值=%.4f\n', ...
                    refine2_span_eff, best_corr, cfo2_best_corr);
            end
        else
            fprintf('  [CFO二次精调] 跳过: best_delta=%+d 超出有效窗口。\n', best_delta);
        end
    catch ME
        warning('[CFO二次精调] 执行失败，继续使用当前结果。原因: %s', ME.message);
    end
end

cfo_refine2_post_hz = cfo_final_hz;
fprintf('  [CFO链路诊断] CFO预估=%+0.1f Hz, refine2后=%+0.1f Hz, 差值=%+0.1f Hz\n', ...
    cfo_refine2_pre_hz, cfo_refine2_post_hz, cfo_refine2_post_hz - cfo_refine2_pre_hz);
if abs(cfo_refine2_post_hz - cfo_refine2_pre_hz) > msg3_cfo_refine2_warn_diff_hz
    warning('CFO refine2前后差值=%+0.1f Hz (> %d Hz)，请重点核查该CFO是否提升了CRC命中。', ...
        cfo_refine2_post_hz - cfo_refine2_pre_hz, msg3_cfo_refine2_warn_diff_hz);
end

best_curve  = zeros(1, n_delta);
dmrsRef_best = ltePUSCHDRS(best_ue_m3, best_chs_m3);
for k = 1:n_delta
    if ~valid_delta(k), continue; end
    ExRx = exrx_cache(lead.is, lead.irb, lead.iphy, k);
    if ExRx < eps, continue; end
    rxD  = rxD_cache{lead.is, lead.irb, lead.iphy, k};
    best_curve(k) = dmrsCorrMetric(dmrsRef_best, rxD, dmrs_corr_mode);
end

best_curve_at_best = NaN;
k_best_curve = find(delta_vec == best_delta, 1, 'first');
if ~isempty(k_best_curve)
    best_curve_at_best = best_curve(k_best_curve);
end
[best_curve_peak, k_peak_curve] = max(best_curve);
best_curve_peak_delta = delta_vec(k_peak_curve);

if isfinite(best_curve_at_best)
    fprintf('  [DMRS曲线诊断] curve@best_delta=%.4f, rank_best=%.4f, curve_peak=%.4f@delta=%+d\n', ...
        best_curve_at_best, best_corr, best_curve_peak, best_curve_peak_delta);
    if abs(best_curve_at_best - best_corr) > 1e-3
        warning('DMRS曲线与候选排序不一致: curve@best_delta=%.4f, rank_best=%.4f (差值=%.4f)', ...
            best_curve_at_best, best_corr, abs(best_curve_at_best - best_corr));
    end
end

fprintf('  Top-%d DMRS候选 (按加权分数排序):\n', min(5, n_hyp_decode));
for ii = 1:min(5, n_hyp_decode)
    h = hyp_decode(ii);
    fprintf('    #%d corr=%.4f adj=%.4f delta=%+d NCellID=%d RB=[%d:%d] CS=%d CShift=%d NSF=%d Hopping=%s PhyHop=%s\n', ...
        ii, h.corr, h.adj, h.delta, h.ncellid, h.rb_start, h.rb_start + h.rb_count - 1, h.cs, h.cshift_base, h.nsf, h.hopping, h.phy_hop);
end

hint_mask_decode = ([hyp_decode.ncellid] == msg3_hint_ncellid) & ...
                   ([hyp_decode.rb_start] == msg3_hint_rb_start) & ...
                   ([hyp_decode.rb_count] == msg3_rb_count) & ...
                   ([hyp_decode.cs] == msg3_hint_cs);
if any(hint_mask_decode)
    hh = hyp_decode(find(hint_mask_decode, 1, 'first'));
    if hh.delta >= (delta_vec(end) - 8) || hh.delta <= (delta_vec(1) + 8)
        warning('日志真值候选delta=%+d 已贴近搜索边界 [%+d,%+d]，仍可能存在时域截断。', ...
            hh.delta, delta_vec(1), delta_vec(end));
    end
end

if auto_show_plots
    figure('Name', 'Msg3 DMRS Sync', 'Color', 'w', 'Position', [150, 450, 800, 400]);
    plot(delta_vec, best_curve, 'LineWidth', 1.5, 'Color', [0.8500 0.3250 0.0980]);
    hold on;
    if isfinite(best_curve_at_best)
        plot(best_delta, best_curve_at_best, 'k*', 'MarkerSize', 10, 'LineWidth', 2);
        if abs(best_curve_at_best - best_corr) > 1e-3
            plot(best_delta, best_corr, 'ro', 'MarkerSize', 8, 'LineWidth', 1.5);
        end
    else
        plot(best_delta, best_corr, 'k*', 'MarkerSize', 10, 'LineWidth', 2);
    end
    title(sprintf('Msg3 DMRS 时域精确定时 (CS=%d, Peak: %.4f)', best_cs, best_corr), 'FontSize', 14);
    xlabel('时域偏移 (Samples @ 15.36MHz)', 'FontSize', 12);
    ylabel('相关系数', 'FontSize', 12);
    grid on;
    drawnow;
end

fprintf('  ★ Msg3 DMRS 最佳相关度: %.4f\n', best_corr);
fprintf('  ★ Msg3 最佳时域偏移: %+d samples\n', best_delta);
fprintf('  ★ Msg3 最佳移位(CS): %d\n', best_cs);
fprintf('  ★ Msg3 最佳基础循环移位: %d\n', best_cshift_base);
fprintf('  ★ Msg3 最佳RB起点 : %d\n', best_rb_start);
fprintf('  ★ Msg3 最佳RB数量 : %d (PRBSet=%s)\n', ...
    best_rb_count, formatPrbSetForPrint(best_chs_m3.PRBSet));
fprintf('  ★ Msg3 物理跳频模式: %s\n', best_phy_hop);
fprintf('  ★ Msg3 最佳NCellID: %d\n\n', best_ncellid);

if msg3_is_rar_grant
    [eOff0, eOff1, eHop0, eHop1] = compareMsg3PhyHopEnergy(best_rxGrid, best_rb_start, best_rb_count, ue_m3.NULRB);
    fprintf('  [跳频诊断] Off: S0=%.3e S1=%.3e | Type2: S0=%.3e S1=%.3e\n', eOff0, eOff1, eHop0, eHop1);
    if isfinite(eHop1) && isfinite(eOff1) && eHop1 > 2.0 * max(eOff1, eps)
        fprintf('  [跳频诊断] Slot1在Type2映射显著更强，支持物理跳频(Type2)。\n');
    elseif isfinite(eHop1) && isfinite(eOff1)
        fprintf('  [跳频诊断] Slot1未观察到显著Type2增益，物理跳频证据不足。\n');
    end
end

if abs(best_delta) >= (search_half - 10)
    warning('最佳delta=%+d 已贴近搜索边界(±%d)，建议继续增大msg3_search_half或微调msg3_search_bias_det。', ...
        best_delta, search_half);
end

if best_corr >= 0.30
    fprintf('  评估: 高置信度DMRS命中，进入解码。\n\n');
elseif best_corr >= 0.12
    warning('DMRS 相关度 %.4f 处于中等区间，继续尝试解码并以CRC结果为准。', best_corr);
else
    warning('DMRS 相关度 %.4f 偏低，但仍继续执行Top-K解码验证。', best_corr);
end

%% ========================= 5. 信道估计与 Turbo 解码 =========================
fprintf('--- 阶段3: 信道估计与 Turbo 解码 ---\n');

ue_m3  = best_ue_m3;
chs_m3 = best_chs_m3;

% ★ [v7修复] TBS候选构建 — 强制行向量 + 冗余过滤，彻底杜绝>256渗漏
tbs_candidates = [16, 24, 32, 40, 48, 56, 72, 88, 104, 120, 136, 144, 152, 168, 176, 208, 224, 256];
try
    tbs_lte = arrayfun(@(itbs) lteTBS(best_rb_count, itbs), 0:26);
    tbs_lte = tbs_lte(:)';                          % 强制行向量
    tbs_candidates = unique([tbs_candidates(:)', tbs_lte]);
catch
end

% RNTI固定为真值，但RV保留小范围兜底，覆盖实现差异/重传场景
rv_candidates  = msg3_decode_rv_candidates;
tbs_candidates = unique([msg3_hint_tbs_first, tbs_candidates(:)'], 'stable');

if msg3_accept_only_hint_tbs
    tbs_candidates = msg3_hint_tbs_first;
else
    % 过滤: 只保留 (0, msg3_max_reasonable_tbs] 内的合法值
    tbs_candidates = tbs_candidates(tbs_candidates > 0 & tbs_candidates <= msg3_max_reasonable_tbs);
    if isempty(tbs_candidates)
        tbs_candidates = msg3_hint_tbs_first;
    end

    if msg3_tbs_fallback_enable
        tbs_candidates = unique([msg3_hint_tbs_first, tbs_candidates(:)'], 'stable');
        tbs_candidates = tbs_candidates(abs(tbs_candidates - msg3_hint_tbs_first) <= msg3_tbs_fallback_span_bits);
        if isempty(tbs_candidates)
            tbs_candidates = msg3_hint_tbs_first;
        end
    else
        % 本场景按日志真值锁定TBS，不做遍历
        tbs_candidates = msg3_hint_tbs_first;
    end
end
fprintf('  TBS候选数量: %d, 范围: %d~%d bits\n', ...
    numel(tbs_candidates), min(tbs_candidates), max(tbs_candidates));
fprintf('  RV候选数量: %d, 列表: [%s], Turbo迭代: %d\n', ...
    numel(rv_candidates), strtrim(sprintf('%d ', rv_candidates)), msg3_turbo_dec_its);
fprintf('  说明: RV仅取0..3；日志中的harq_process_number(如4)是HARQ进程号，不是RV。\n');

decode_ok        = false;
best_decode_delta  = best_delta;
best_decode_rv     = -1;
best_decode_tbs    = -1;
best_decode_noise  = NaN;
best_decode_shortened = 0;
rxEq_best_decode   = [];
rejected_crc_count = 0;
reject_print_count = 0;
best_decode_ncellid  = best_ncellid;
best_decode_rb_start = best_rb_start;
best_decode_rb_count = best_rb_count;
best_decode_phy_hop  = best_phy_hop;
best_decode_cs       = best_cs;
best_decode_cshift_base = best_cshift_base;
best_decode_cfo_hz   = NaN;
best_decode_ta_scale = 1;
qpsk_evm_rms = NaN;
qpsk_quality_label = '未知';
crc_fail_dump_count = 0;
rescue_attempted     = false;
rescue_candidate_count = 0;

% 记录CFO补救的最佳点(用于最终总结，避免“看起来没用补救结果”的误解)
cfo_rescue_attempted = false;
cfo_rescue_best_corr = NaN;
cfo_rescue_best_cfo  = NaN;
cfo_rescue_best_delta = NaN;
cfo_rescue_best_cshift = NaN;
cfo_rescue_best_ta_scale = NaN;
cpe_diag_print_count = 0;
rxeq_amp_diag_count = 0;

fprintf('  将对 Top-%d DMRS 假设执行严格解码验证...\n', numel(hyp_decode));

for h_idx = 1:numel(hyp_decode)
    h        = hyp_decode(h_idx);
    delta_try = h.delta;
    k_try    = h.k;
    if k_try < 1 || k_try > n_delta || ~valid_delta(k_try)
        continue;
    end

    ue_try   = ue_m3;
    ue_try.NCellID = h.ncellid;
    ue_try.Hopping = h.hopping;
    ue_try.SeqGroup = msg3_hint_seq_group;
    ue_try.CyclicShift = h.cshift_base;
    ue_try.NSubframe = h.nsf;
    chs_try  = chs_m3;
    chs_try.PRBSet = buildMsg3PrbSet(h.rb_start, h.rb_count, ue_try.NULRB, h.phy_hop);
    chs_try.CyclicShift = h.cshift_base;
    chs_try.DynCyclicShift = h.cs;

    % =============== v8 终极 CFO 修复术 =================
    % 抛弃可能会导致残留频偏的预解调缓存，从最底层基于当前窗口精准去频偏
    s_exact = search_half + 1 + h.delta;
    e_exact = s_exact + sf_det - 1;
    if s_exact >= 1 && e_exact <= length(rxDet_m3)
        rx_raw_perfect = rxDet_m3(s_exact : e_exact);
        try
            foff_exact = lteFrequencyOffset(ue_try, rx_raw_perfect);
            rx_raw_perfect = lteFrequencyCorrect(ue_try, rx_raw_perfect, foff_exact);
            fprintf('    [终极CFO矫正] 官方算法检测并移除了 %+0.1f Hz 频偏\n', foff_exact);
        catch
            fprintf('    [终极CFO矫正] lteFrequencyOffset 失败，保持原样\n');
        end
        rxGrid_try = lteSCFDMADemodulate(ue_try, rx_raw_perfect);
    else
        rxGrid_try = rxGrid_cache{k_try}; % 兜底防越界
    end
    % ===================================================

    for shortened = msg3_shortened_candidates
        ue_try.Shortened = shortened;

        [H, noiseEst] = lteULChannelEstimate(ue_try, chs_try, rxGrid_try);
        if noiseEst <= 0 || ~isfinite(noiseEst)
            noiseEst = max(1e-12, 1e-4 * mean(abs(rxGrid_try(:)).^2));
        end

        puschInd = ltePUSCHIndices(ue_try, chs_try);
        rxEq = lteEqualizeMMSE(rxGrid_try(puschInd), H(puschInd), noiseEst);
        if msg3_cpe_comp_enable
            [rxEq, cpe_applied, cpe_span_deg] = applyDmrsCpeCorrection( ...
                ue_try, chs_try, rxGrid_try, H, noiseEst, rxEq, puschInd, msg3_cpe_comp_mode);
            if cpe_applied && cpe_diag_print_count < msg3_cpe_diag_print_limit
                fprintf('    [CPE] 主候选#%d Short=%d mode=%s, 相位展宽=%.1f deg\n', ...
                    h_idx, shortened, msg3_cpe_comp_mode, cpe_span_deg);
                cpe_diag_print_count = cpe_diag_print_count + 1;
            end
        end

        fprintf('  尝试候选#%d: corr=%.4f, delta=%+d (%.3fus), NCellID=%d, RB=[%d:%d], CS=%d, CShift=%d, PhyHop=%s, Short=%d, noiseEst=%.3e\n', ...
            h_idx, h.corr, delta_try, delta_try * 1e6 / detFs, h.ncellid, h.rb_start, h.rb_start + h.rb_count - 1, h.cs, h.cshift_base, h.phy_hop, shortened, noiseEst);

        rxeq_amp_diag_count = printRxEqAmpDiag( ...
            msg3_rxeq_amp_diag_enable, rxeq_amp_diag_count, msg3_rxeq_amp_diag_limit, ...
            sprintf('主候选#%d Short=%d', h_idx, shortened), rxEq, h.corr, noiseEst);

        for rv = rv_candidates
            chs_try.RV = rv;
            cw = ltePUSCHDecode(ue_try, chs_try, rxEq);

            for tbs = tbs_candidates
                % ★ [v7] 冗余守卫：防止任何异常TBS渗漏进入解码
                if tbs <= 0 || tbs > msg3_max_reasonable_tbs
                    continue;
                end

                try
                    [bits, crcErr] = lteULSCHDecode(ue_try, chs_try, tbs, cw);
                catch
                    continue;
                end

                if crcErr ~= 0
                    if msg3_crc_fail_dump_enable && ...
                       (crc_fail_dump_count < msg3_crc_fail_dump_limit) && ...
                       (h.corr >= msg3_crc_fail_dump_min_corr)
                        n_preview = min(msg3_crc_fail_dump_bits, numel(bits));
                        bits_preview = bits(1:n_preview);
                        lcid_dbg = NaN;
                        if numel(bits) >= 8
                            lcid_bits_dbg = double(bits(4:8));
                            lcid_dbg = sum(lcid_bits_dbg(:).' .* [16 8 4 2 1]);
                        end
                        fprintf('  [CRC失败内容] 主候选#%d delta=%+d RV=%d TBS=%d, preview(%db)=%s, ones=%.3f, LCID_guess=%g\n', ...
                            h_idx, delta_try, rv, tbs, n_preview, bits2hex(bits_preview), mean(double(bits_preview)), lcid_dbg);
                        crc_fail_dump_count = crc_fail_dump_count + 1;
                        if crc_fail_dump_count == msg3_crc_fail_dump_limit
                            fprintf('  [CRC失败内容] 已达到打印上限(%d)，后续省略。\n', msg3_crc_fail_dump_limit);
                        end
                    end
                    continue;
                end

                lcid_ok  = true;
                lcid_val = NaN;
                if length(bits) >= 8
                    lcid_bits = double(bits(4:8));
                    lcid_val  = sum(lcid_bits(:).' .* [16 8 4 2 1]);
                    lcid_ok   = (lcid_val == msg3_expected_lcid);
                end

                all_zero_pdu = all(bits == 0);
                tbs_ok       = (tbs <= msg3_max_reasonable_tbs);
                plausible_ok = true;
                reject_reasons = {};

                % 全0 PDU 必须无条件拒绝: CRC-24A是线性码，全0序列永远通过CRC校验
                % 但真实Msg3(RRC Connection Request)绝不会全0。
                if all_zero_pdu
                    plausible_ok = false;
                    reject_reasons{end+1} = 'PDU全0(CRC线性码假命中)'; %#ok<SAGROW>
                end

                if msg3_strict_mode
                    if msg3_accept_only_hint_tbs && (tbs ~= msg3_hint_tbs_first)
                        plausible_ok = false;
                        reject_reasons{end+1} = sprintf('TBS=%d 非hint(%d)', tbs, msg3_hint_tbs_first); %#ok<SAGROW>
                    end
                    if msg3_lcid_hard_gate_enable && ~lcid_ok
                        plausible_ok = false;
                        reject_reasons{end+1} = sprintf('LCID=%g 非expected(%d)', lcid_val, msg3_expected_lcid); %#ok<SAGROW>
                    end
                    if ~tbs_ok
                        plausible_ok = false;
                        reject_reasons{end+1} = sprintf('TBS=%d 过大', tbs); %#ok<SAGROW>
                    end
                end

                if ~plausible_ok
                    rejected_crc_count = rejected_crc_count + 1;
                    if reject_print_count < max_reject_print
                        fprintf('  [拒绝伪命中] 候选#%d CRC通过但不合理: delta=%+d RV=%d TBS=%d, 原因: %s\n', ...
                            h_idx, delta_try, rv, tbs, strjoin(reject_reasons, ', '));
                        reject_print_count = reject_print_count + 1;
                    elseif reject_print_count == max_reject_print
                        fprintf('  [拒绝伪命中] 后续同类日志已省略。\n');
                        reject_print_count = reject_print_count + 1;
                    end
                    continue;
                end

                fprintf('\n╔══════════════════════════════════════════════╗\n');
                fprintf('║  ✅  CRC 校验通过 — Msg3 解码大获成功！      ║\n');
                fprintf('╚══════════════════════════════════════════════╝\n');
                fprintf('  命中参数         : 候选#%d, delta=%+d, RV=%d, TBS=%d bits\n', h_idx, delta_try, rv, tbs);
                fprintf('  命中配置         : NCellID=%d, RB=[%d:%d], CS=%d\n', ...
                    h.ncellid, h.rb_start, h.rb_start + h.rb_count - 1, h.cs);
                fprintf('  MAC PDU (HEX)   : %s\n', bits2hex(bits));
                if (~msg3_lcid_hard_gate_enable) && isfinite(lcid_val) && (~lcid_ok)
                    fprintf('  [提示] LCID=%g 非expected(%d)，当前配置按CRC通过接收，不以LCID拦截。\n', ...
                        lcid_val, msg3_expected_lcid);
                end

                if length(bits) >= 8
                    lcid_bits2 = double(bits(4:8));
                    LCID = sum(lcid_bits2(:).' .* [16 8 4 2 1]);
                    if LCID == 0
                        fprintf('  逻辑信道        : LCID=0 (CCCH / RRC Connection Request)\n');
                    else
                        fprintf('  逻辑信道        : LCID=%d\n', LCID);
                    end
                end

                decode_ok = true;
                best_decode_delta    = delta_try;
                best_decode_rv       = rv;
                best_decode_tbs      = tbs;
                best_decode_noise    = noiseEst;
                best_decode_shortened = shortened;
                best_decode_ncellid  = h.ncellid;
                best_decode_rb_start = h.rb_start;
                best_decode_rb_count = h.rb_count;
                best_decode_phy_hop  = h.phy_hop;
                best_decode_cs       = h.cs;
                best_decode_cshift_base = h.cshift_base;
                rxEq_best_decode     = rxEq;
                ue_m3  = ue_try;
                chs_m3 = chs_try;
                break;
            end
            if decode_ok, break; end
        end

        if ~decode_ok && isempty(rxEq_best_decode)
            rxEq_best_decode = rxEq;
            best_decode_noise = noiseEst;
        end
        if decode_ok, break; end
    end
    if decode_ok, break; end
end

if ~decode_ok && msg3_rescue_enable && numel(ncellid_candidates) == 1 && best_corr >= msg3_rescue_min_dmrs_corr
    rescue_attempted = true;
    ncellid_rescue = setdiff(msg3_rescue_ncellid_candidates, ncellid_candidates);
    if ~isempty(ncellid_rescue)
        fprintf('  [救援] 首轮CRC失败，触发扩展NCellID救援 (%d个NCellID)...\n', numel(ncellid_rescue));

        rescue_hyp = struct('corr',{}, 'k',{}, 'delta',{}, 'cs',{}, 'cshift_base',{}, ...
                    'rb_start',{}, 'rb_count',{}, 'ncellid',{}, 'hopping',{}, 'phy_hop',{}, 'is',{}, 'irb',{}, 'iphy',{}, 'nsf',{});
        n_seed = min(msg3_rescue_top_hyp, numel(hyp_decode));

        for hs = 1:n_seed
            h0 = hyp_decode(hs);
            if h0.k < 1 || h0.k > n_delta || ~valid_delta(h0.k)
                continue;
            end
            ExRx_seed = exrx_cache(h0.is, h0.irb, h0.iphy, h0.k);
            if ExRx_seed < eps
                continue;
            end
            rxD_seed = rxD_cache{h0.is, h0.irb, h0.iphy, h0.k};

            ue_seed = ue_m3;
            ue_seed.Hopping = h0.hopping;
            ue_seed.SeqGroup = msg3_hint_seq_group;
            ue_seed.CyclicShift = h0.cshift_base;
            ue_seed.NSubframe = h0.nsf;
            chs_seed = chs_m3;
            chs_seed.PRBSet = buildMsg3PrbSet(h0.rb_start, h0.rb_count, ue_seed.NULRB, h0.phy_hop);
            chs_seed.CyclicShift = h0.cshift_base;
            chs_seed.DynCyclicShift = h0.cs;

            score_seed = zeros(1, numel(ncellid_rescue));
            for ni = 1:numel(ncellid_rescue)
                ue_seed.NCellID = ncellid_rescue(ni);
                dmrs_seed = ltePUSCHDRS(ue_seed, chs_seed);
                score_seed(ni) = dmrsCorrMetric(dmrs_seed, rxD_seed, dmrs_corr_mode);
            end

            [~, ord_seed] = sort(score_seed, 'descend');
            keep_n = min(msg3_rescue_top_ncellid, numel(ord_seed));
            for kk = 1:keep_n
                idx_n = ord_seed(kk);
                if score_seed(idx_n) <= 0
                    continue;
                end
                rescue_hyp(end+1) = struct( ...
                    'corr',     score_seed(idx_n), ...
                    'k',        h0.k, ...
                    'delta',    h0.delta, ...
                    'cs',       h0.cs, ...
                    'cshift_base', h0.cshift_base, ...
                    'rb_start', h0.rb_start, ...
                    'rb_count', h0.rb_count, ...
                    'ncellid',  ncellid_rescue(idx_n), ...
                    'hopping',  h0.hopping, ...
                    'phy_hop',  h0.phy_hop, ...
                    'is',       h0.is, ...
                    'irb',      h0.irb, ...
                    'iphy',     h0.iphy, ...
                    'nsf',      h0.nsf);
            end
        end

        if ~isempty(rescue_hyp)
            [~, ord_rh] = sort([rescue_hyp.corr], 'descend');
            rescue_hyp = rescue_hyp(ord_rh);
            rescue_candidate_count = min(msg3_decode_topk, numel(rescue_hyp));
            fprintf('  [救援] 生成 %d 个扩展候选，执行再解码...\n', rescue_candidate_count);

            for rh_idx = 1:rescue_candidate_count
                h = rescue_hyp(rh_idx);
                delta_try = h.delta;
                k_try = h.k;
                if k_try < 1 || k_try > n_delta || ~valid_delta(k_try)
                    continue;
                end

                ue_try = ue_m3;
                ue_try.NCellID = h.ncellid;
                ue_try.Hopping = h.hopping;
                ue_try.SeqGroup = msg3_hint_seq_group;
                ue_try.CyclicShift = h.cshift_base;
                ue_try.NSubframe = h.nsf;
                chs_try = chs_m3;
                chs_try.PRBSet = buildMsg3PrbSet(h.rb_start, h.rb_count, ue_try.NULRB, h.phy_hop);
                chs_try.CyclicShift = h.cshift_base;
                chs_try.DynCyclicShift = h.cs;

                rxGrid_try = rxGrid_cache{k_try};

                for shortened = msg3_shortened_candidates
                ue_try.Shortened = shortened;

                [H, noiseEst] = lteULChannelEstimate(ue_try, chs_try, rxGrid_try);
                if noiseEst <= 0 || ~isfinite(noiseEst)
                    noiseEst = max(1e-12, 1e-4 * mean(abs(rxGrid_try(:)).^2));
                end

                puschInd = ltePUSCHIndices(ue_try, chs_try);
                rxEq = lteEqualizeMMSE(rxGrid_try(puschInd), H(puschInd), noiseEst);
                if msg3_cpe_comp_enable
                    [rxEq, cpe_applied, cpe_span_deg] = applyDmrsCpeCorrection( ...
                        ue_try, chs_try, rxGrid_try, H, noiseEst, rxEq, puschInd, msg3_cpe_comp_mode);
                    if cpe_applied && cpe_diag_print_count < msg3_cpe_diag_print_limit
                        fprintf('    [CPE] 救援候选#%d mode=%s, 相位展宽=%.1f deg\n', ...
                            rh_idx, msg3_cpe_comp_mode, cpe_span_deg);
                        cpe_diag_print_count = cpe_diag_print_count + 1;
                    end
                end

                fprintf('  [救援] 候选#%d: corr=%.4f, delta=%+d, NCellID=%d, RB=[%d:%d], CS=%d, CShift=%d, PhyHop=%s\n', ...
                    rh_idx, h.corr, delta_try, h.ncellid, h.rb_start, h.rb_start + h.rb_count - 1, h.cs, h.cshift_base, h.phy_hop);

                rxeq_amp_diag_count = printRxEqAmpDiag( ...
                    msg3_rxeq_amp_diag_enable, rxeq_amp_diag_count, msg3_rxeq_amp_diag_limit, ...
                    sprintf('救援候选#%d', rh_idx), rxEq, h.corr, noiseEst);

                for rv = rv_candidates
                    chs_try.RV = rv;
                    cw = ltePUSCHDecode(ue_try, chs_try, rxEq);

                    for tbs = tbs_candidates
                        if tbs <= 0 || tbs > msg3_max_reasonable_tbs
                            continue;
                        end
                        try
                            [bits, crcErr] = lteULSCHDecode(ue_try, chs_try, tbs, cw);
                        catch
                            continue;
                        end

                        if crcErr ~= 0
                            if msg3_crc_fail_dump_enable && ...
                               (crc_fail_dump_count < msg3_crc_fail_dump_limit) && ...
                               (h.corr >= msg3_crc_fail_dump_min_corr)
                                n_preview = min(msg3_crc_fail_dump_bits, numel(bits));
                                bits_preview = bits(1:n_preview);
                                lcid_dbg = NaN;
                                if numel(bits) >= 8
                                    lcid_bits_dbg = double(bits(4:8));
                                    lcid_dbg = sum(lcid_bits_dbg(:).' .* [16 8 4 2 1]);
                                end
                                fprintf('  [CRC失败内容] 救援候选#%d delta=%+d RV=%d TBS=%d, preview(%db)=%s, ones=%.3f, LCID_guess=%g\n', ...
                                    rh_idx, delta_try, rv, tbs, n_preview, bits2hex(bits_preview), mean(double(bits_preview)), lcid_dbg);
                                crc_fail_dump_count = crc_fail_dump_count + 1;
                                if crc_fail_dump_count == msg3_crc_fail_dump_limit
                                    fprintf('  [CRC失败内容] 已达到打印上限(%d)，后续省略。\n', msg3_crc_fail_dump_limit);
                                end
                            end
                            continue;
                        end

                        lcid_ok  = true;
                        lcid_val = NaN;
                        if length(bits) >= 8
                            lcid_bits = double(bits(4:8));
                            lcid_val  = sum(lcid_bits(:).' .* [16 8 4 2 1]);
                            lcid_ok   = (lcid_val == msg3_expected_lcid);
                        end

                        all_zero_pdu = all(bits == 0);
                        tbs_ok       = (tbs <= msg3_max_reasonable_tbs);
                        plausible_ok = true;
                        if all_zero_pdu, plausible_ok = false; end  % 全0假命中，无条件拒绝
                        if msg3_strict_mode
                            if msg3_accept_only_hint_tbs && (tbs ~= msg3_hint_tbs_first), plausible_ok = false; end
                            if msg3_lcid_hard_gate_enable && ~lcid_ok, plausible_ok = false; end
                            if ~tbs_ok, plausible_ok = false; end
                        end
                        if ~plausible_ok
                            continue;
                        end

                        fprintf('\n╔══════════════════════════════════════════════╗\n');
                        fprintf('║  ✅  CRC 校验通过 — Msg3 解码大获成功！      ║\n');
                        fprintf('╚══════════════════════════════════════════════╝\n');
                        fprintf('  命中参数         : [救援候选#%d] delta=%+d, RV=%d, TBS=%d bits\n', rh_idx, delta_try, rv, tbs);
                        fprintf('  命中配置         : NCellID=%d, RB=[%d:%d], CS=%d\n', ...
                            h.ncellid, h.rb_start, h.rb_start + h.rb_count - 1, h.cs);
                        fprintf('  MAC PDU (HEX)   : %s\n', bits2hex(bits));

                        decode_ok = true;
                        best_decode_delta    = delta_try;
                        best_decode_rv       = rv;
                        best_decode_tbs      = tbs;
                        best_decode_shortened = shortened;
                        best_decode_noise    = noiseEst;
                        best_decode_ncellid  = h.ncellid;
                        best_decode_rb_start = h.rb_start;
                        best_decode_rb_count = h.rb_count;
                        best_decode_phy_hop  = h.phy_hop;
                        best_decode_cs       = h.cs;
                        best_decode_cshift_base = h.cshift_base;
                        rxEq_best_decode     = rxEq;
                        ue_m3  = ue_try;
                        chs_m3 = chs_try;
                        break;
                    end
                    if decode_ok, break; end
                end
                if decode_ok, break; end
                end  % for shortened
                if decode_ok, break; end
            end
        else
            fprintf('  [救援] 未生成可用扩展候选，跳过。\n');
        end
    end
end


if ~decode_ok && msg3_cfo_rescue_enable
    fprintf('  [CFO补救] 首轮CRC失败，启动定向频偏补救 (NCellID=%d, RB=[%d:%d], CS=%d)...\n', ...
        best_ncellid, best_rb_start, best_rb_start + best_rb_count - 1, best_cs);

    cfo_rescue_attempted = true;

    ue_cfo = ue_m3;
    ue_cfo.NCellID = best_ncellid;
    ue_cfo.SeqGroup = msg3_hint_seq_group;
    ue_cfo.NSubframe = best_ue_m3.NSubframe;   % carry best swept NSubframe into CFO rescue
    chs_cfo = chs_m3;
    chs_cfo.PRBSet = buildMsg3PrbSet(best_rb_start, best_rb_count, ue_cfo.NULRB, best_phy_hop);
    chs_cfo.DynCyclicShift = best_cs;
    chs_cfo.CyclicShift = best_cshift_base;

    cfo_cshift_set = unique([msg3_cfo_cshift_candidates(:).', best_cshift_base], 'stable');
    ta_scale_set = unique(msg3_cfo_ta_scale_candidates(:).', 'stable');
    if isempty(cfo_cshift_set), cfo_cshift_set = msg3_hint_cshift_base; end
    if isempty(ta_scale_set), ta_scale_set = 1; end
    if ~ismember(1, ta_scale_set)
        ta_scale_set = [1, ta_scale_set];
    end

    if any(hint_mask_decode)
        hh = hyp_decode(find(hint_mask_decode, 1, 'first'));
        delta_center_base = hh.delta;
    else
        delta_center_base = best_delta;
    end

    coarse_best_corr = -inf;
    coarse_best_cfo = 0;
    coarse_best_delta = delta_center_base;
    coarse_best_rg = [];
    coarse_best_cshift = msg3_hint_cshift_base;
    coarse_best_ta_scale = 1;

    for ta_scale = ta_scale_set
        ta_adv_det_try = round((timing_offset_cmd * 16 * ta_scale) / decim);
        delta_center_try = delta_center_base + (ta_advance_det - ta_adv_det_try);
        d_lo = max(delta_vec(1), delta_center_try - msg3_cfo_delta_half);
        d_hi = min(delta_vec(end), delta_center_try + msg3_cfo_delta_half);
        delta_local = delta_vec(delta_vec >= d_lo & delta_vec <= d_hi);
        if isempty(delta_local)
            delta_local = delta_vec;
        end

        for cshift_try = cfo_cshift_set
            ue_cfo.CyclicShift = cshift_try;
            chs_cfo.CyclicShift = cshift_try;
            dmrsIdx_cfo = ltePUSCHDRSIndices(ue_cfo, chs_cfo);
            dmrsRef_cfo = ltePUSCHDRS(ue_cfo, chs_cfo);

            for cfo_hz = msg3_cfo_hz_coarse
                for delta_try = delta_local
                    s1 = search_half + 1 + delta_try;
                    e1 = s1 + sf_det - 1;
                    if s1 < 1 || e1 > length(rxDet_m3)
                        continue;
                    end
                    rx_sf = rxDet_m3(s1:e1);
                    rx_sf = applyCFOCompensation(rx_sf, cfo_hz, detFs);
                    try
                        rg_try = lteSCFDMADemodulate(ue_cfo, rx_sf);
                    catch
                        continue;
                    end
                    rxD = rg_try(dmrsIdx_cfo);
                    cv = dmrsCorrMetric(dmrsRef_cfo, rxD, dmrs_corr_mode);
                    if cv > coarse_best_corr
                        coarse_best_corr = cv;
                        coarse_best_cfo = cfo_hz;
                        coarse_best_delta = delta_try;
                        coarse_best_rg = rg_try;
                        coarse_best_cshift = cshift_try;
                        coarse_best_ta_scale = ta_scale;
                    end
                end
            end
        end
    end

    if ~isempty(coarse_best_rg)
        fine_best_corr = coarse_best_corr;
        fine_best_cfo = coarse_best_cfo;
        fine_best_delta = coarse_best_delta;
        fine_best_rg = coarse_best_rg;
        fine_best_cshift = coarse_best_cshift;
        fine_best_ta_scale = coarse_best_ta_scale;

        ue_cfo.CyclicShift = coarse_best_cshift;
        chs_cfo.CyclicShift = coarse_best_cshift;
        dmrsIdx_cfo = ltePUSCHDRSIndices(ue_cfo, chs_cfo);
        dmrsRef_cfo = ltePUSCHDRS(ue_cfo, chs_cfo);

        fine_cfo_set = unique(coarse_best_cfo + msg3_cfo_hz_fine);
        d2_lo = max(delta_vec(1), coarse_best_delta - msg3_cfo_delta_refine_half);
        d2_hi = min(delta_vec(end), coarse_best_delta + msg3_cfo_delta_refine_half);
        delta_local2 = delta_vec(delta_vec >= d2_lo & delta_vec <= d2_hi);
        if isempty(delta_local2)
            delta_local2 = delta_vec;
        end

        for cfo_hz = fine_cfo_set
            for delta_try = delta_local2
                s1 = search_half + 1 + delta_try;
                e1 = s1 + sf_det - 1;
                if s1 < 1 || e1 > length(rxDet_m3)
                    continue;
                end
                rx_sf = rxDet_m3(s1:e1);
                rx_sf = applyCFOCompensation(rx_sf, cfo_hz, detFs);
                try
                    rg_try = lteSCFDMADemodulate(ue_cfo, rx_sf);
                catch
                    continue;
                end
                rxD = rg_try(dmrsIdx_cfo);
                cv = dmrsCorrMetric(dmrsRef_cfo, rxD, dmrs_corr_mode);
                if cv > fine_best_corr
                    fine_best_corr = cv;
                    fine_best_cfo = cfo_hz;
                    fine_best_delta = delta_try;
                    fine_best_rg = rg_try;
                    fine_best_cshift = coarse_best_cshift;
                    fine_best_ta_scale = coarse_best_ta_scale;
                end
            end
        end

        if msg3_cfo_expand_if_edge && ...
           (fine_best_cfo <= min(fine_cfo_set) + msg3_cfo_edge_margin_hz || ...
            fine_best_cfo >= max(fine_cfo_set) - msg3_cfo_edge_margin_hz)
            fprintf('  [CFO补救] 最优CFO贴近边界(%+dHz)，触发扩展频偏扫描...\n', fine_best_cfo);
            expand_set = unique(fine_best_cfo + (-msg3_cfo_hz_expand_span : msg3_cfo_hz_expand_step : msg3_cfo_hz_expand_span));
            for cfo_hz = expand_set
                for delta_try = delta_local2
                    s1 = search_half + 1 + delta_try;
                    e1 = s1 + sf_det - 1;
                    if s1 < 1 || e1 > length(rxDet_m3)
                        continue;
                    end
                    rx_sf = rxDet_m3(s1:e1);
                    rx_sf = applyCFOCompensation(rx_sf, cfo_hz, detFs);
                    try
                        rg_try = lteSCFDMADemodulate(ue_cfo, rx_sf);
                    catch
                        continue;
                    end
                    rxD = rg_try(dmrsIdx_cfo);
                    cv = dmrsCorrMetric(dmrsRef_cfo, rxD, dmrs_corr_mode);
                    if cv > fine_best_corr
                        fine_best_corr = cv;
                        fine_best_cfo = cfo_hz;
                        fine_best_delta = delta_try;
                        fine_best_rg = rg_try;
                        fine_best_cshift = coarse_best_cshift;
                        fine_best_ta_scale = coarse_best_ta_scale;
                    end
                end
            end
        end

        fprintf('  [CFO补救] 最优: corr=%.4f, CFO=%+d Hz, delta=%+d, CShift=%d, TA倍率=x%d\n', ...
            fine_best_corr, fine_best_cfo, fine_best_delta, fine_best_cshift, fine_best_ta_scale);

        cfo_rescue_best_corr = fine_best_corr;
        cfo_rescue_best_cfo  = fine_best_cfo;
        cfo_rescue_best_delta = fine_best_delta;
        cfo_rescue_best_cshift = fine_best_cshift;
        cfo_rescue_best_ta_scale = fine_best_ta_scale;

        ue_cfo.CyclicShift = fine_best_cshift;
        chs_cfo.CyclicShift = fine_best_cshift;
        dmrsIdx_cfo = ltePUSCHDRSIndices(ue_cfo, chs_cfo);
        dmrsRef_cfo = ltePUSCHDRS(ue_cfo, chs_cfo);

        cfo_decode_cand = struct('corr', {}, 'cfo', {}, 'delta', {}, 'rg', {});
        cfo_decode_cand(end+1) = struct('corr', fine_best_corr, 'cfo', fine_best_cfo, 'delta', fine_best_delta, 'rg', fine_best_rg);

        if msg3_cfo_decode_neighborhood_enable
            d_set = unique(fine_best_delta + msg3_cfo_decode_delta_offsets);
            d_set = d_set(d_set >= delta_vec(1) & d_set <= delta_vec(end));
            if isempty(d_set)
                d_set = fine_best_delta;
            end

            f_set = unique(fine_best_cfo + msg3_cfo_decode_hz_offsets);
            if isempty(f_set)
                f_set = fine_best_cfo;
            end

            for cfo_hz = f_set
                for delta_try = d_set
                    if cfo_hz == fine_best_cfo && delta_try == fine_best_delta
                        continue;
                    end
                    s1 = search_half + 1 + delta_try;
                    e1 = s1 + sf_det - 1;
                    if s1 < 1 || e1 > length(rxDet_m3)
                        continue;
                    end
                    rx_sf = rxDet_m3(s1:e1);
                    rx_sf = applyCFOCompensation(rx_sf, cfo_hz, detFs);
                    try
                        rg_try = lteSCFDMADemodulate(ue_cfo, rx_sf);
                    catch
                        continue;
                    end
                    rxD = rg_try(dmrsIdx_cfo);
                    cv = dmrsCorrMetric(dmrsRef_cfo, rxD, dmrs_corr_mode);
                    if cv <= 0
                        continue;
                    end
                    cfo_decode_cand(end+1) = struct('corr', cv, 'cfo', cfo_hz, 'delta', delta_try, 'rg', rg_try); %#ok<SAGROW>
                end
            end
        end

        [~, ord_cd] = sort([cfo_decode_cand.corr], 'descend');
        cfo_decode_cand = cfo_decode_cand(ord_cd);

        n_cfo_raw = numel(cfo_decode_cand);
        corr_top1 = cfo_decode_cand(1).corr;
        corr_gate = max(msg3_cfo_decode_min_corr_abs, msg3_cfo_decode_min_corr_ratio * corr_top1);
        keep_mask = [cfo_decode_cand.corr] >= corr_gate;
        if ~any(keep_mask)
            keep_mask = false(1, n_cfo_raw);
            keep_mask(1) = true;
        end
        cfo_decode_cand = cfo_decode_cand(keep_mask);

        rv_candidates_decode = unique([msg3_hint_rv_first, rv_candidates(:).'], 'stable');
        n_rv_decode = min(numel(rv_candidates_decode), msg3_cfo_decode_max_rv);
        rv_candidates_decode = rv_candidates_decode(1:n_rv_decode);

        tbs_candidates_decode = unique([msg3_hint_tbs_first, tbs_candidates(:).'], 'stable');
        [~, ord_tbs] = sort(abs(tbs_candidates_decode - msg3_hint_tbs_first), 'ascend');
        tbs_candidates_decode = tbs_candidates_decode(ord_tbs);
        n_tbs_decode = min(numel(tbs_candidates_decode), msg3_cfo_decode_max_tbs);
        tbs_candidates_decode = tbs_candidates_decode(1:n_tbs_decode);

        shortened_decode = msg3_shortened_candidates(:).';
        n_short_decode = min(numel(shortened_decode), msg3_cfo_decode_max_shortened);
        shortened_decode = shortened_decode(1:n_short_decode);

        combos_per_cand = max(1, numel(shortened_decode) * numel(rv_candidates_decode) * numel(tbs_candidates_decode));
        n_cfo_decode = min(msg3_cfo_decode_topn, numel(cfo_decode_cand));
        n_cfo_budget = max(1, floor(msg3_cfo_decode_max_turbo_calls / combos_per_cand));
        n_cfo_decode = min(n_cfo_decode, n_cfo_budget);
        est_turbo_calls = n_cfo_decode * combos_per_cand;

        fprintf('  [CFO补救] 邻域候选剪枝: 原始=%d, corr门限=%.4f, 保留=%d\n', ...
            n_cfo_raw, corr_gate, numel(cfo_decode_cand));
        fprintf('  [CFO补救] 开始用Top-%d候选尝试Turbo解码 (Short=%d, RV=%d, TBS=%d, 预计Turbo=%d, 预算=%d/%ds)...\n', ...
            n_cfo_decode, numel(shortened_decode), numel(rv_candidates_decode), numel(tbs_candidates_decode), ...
            est_turbo_calls, msg3_cfo_decode_max_turbo_calls, msg3_cfo_decode_max_seconds);

        cfo_decode_turbo_calls = 0;
        cfo_decode_timer = tic;
        cfo_decode_stop = false;

        for ci = 1:n_cfo_decode
            cand = cfo_decode_cand(ci);
            rg_cand = cand.rg;
            cfo_cand = cand.cfo;
            delta_cand = cand.delta;
            corr_cand = cand.corr;

            for shortened = shortened_decode
                ue_cfo.Shortened = shortened;

                [H, noiseEst] = lteULChannelEstimate(ue_cfo, chs_cfo, rg_cand);
                if noiseEst <= 0 || ~isfinite(noiseEst)
                    noiseEst = max(1e-12, 1e-4 * mean(abs(rg_cand(:)).^2));
                end

                puschInd = ltePUSCHIndices(ue_cfo, chs_cfo);
                rxEq = lteEqualizeMMSE(rg_cand(puschInd), H(puschInd), noiseEst);
                if msg3_cpe_comp_enable
                    [rxEq, cpe_applied, cpe_span_deg] = applyDmrsCpeCorrection( ...
                        ue_cfo, chs_cfo, rg_cand, H, noiseEst, rxEq, puschInd, msg3_cpe_comp_mode);
                    if cpe_applied && cpe_diag_print_count < msg3_cpe_diag_print_limit
                        fprintf('    [CPE] CFO补救候选#%d mode=%s, 相位展宽=%.1f deg\n', ...
                            ci, msg3_cpe_comp_mode, cpe_span_deg);
                        cpe_diag_print_count = cpe_diag_print_count + 1;
                    end
                end

                rxeq_amp_diag_count = printRxEqAmpDiag( ...
                    msg3_rxeq_amp_diag_enable, rxeq_amp_diag_count, msg3_rxeq_amp_diag_limit, ...
                    sprintf('CFO补救候选#%d Short=%d', ci, shortened), rxEq, corr_cand, noiseEst);

                for rv = rv_candidates_decode
                    chs_cfo.RV = rv;
                    cw = ltePUSCHDecode(ue_cfo, chs_cfo, rxEq);
                    for tbs = tbs_candidates_decode
                        if tbs <= 0 || tbs > msg3_max_reasonable_tbs
                            continue;
                        end
                        if cfo_decode_turbo_calls >= msg3_cfo_decode_max_turbo_calls || toc(cfo_decode_timer) >= msg3_cfo_decode_max_seconds
                            cfo_decode_stop = true;
                            break;
                        end
                        cfo_decode_turbo_calls = cfo_decode_turbo_calls + 1;
                        try
                            [bits, crcErr] = lteULSCHDecode(ue_cfo, chs_cfo, tbs, cw);
                        catch
                            continue;
                        end
                        if crcErr ~= 0
                            if msg3_crc_fail_dump_enable && ...
                               (crc_fail_dump_count < msg3_crc_fail_dump_limit) && ...
                               (corr_cand >= msg3_crc_fail_dump_min_corr)
                                n_preview = min(msg3_crc_fail_dump_bits, numel(bits));
                                bits_preview = bits(1:n_preview);
                                lcid_dbg = NaN;
                                if numel(bits) >= 8
                                    lcid_bits_dbg = double(bits(4:8));
                                    lcid_dbg = sum(lcid_bits_dbg(:).' .* [16 8 4 2 1]);
                                end
                                fprintf('  [CRC失败内容] CFO补救 delta=%+d CFO=%+d RV=%d TBS=%d, preview(%db)=%s, ones=%.3f, LCID_guess=%g\n', ...
                                    delta_cand, cfo_cand, rv, tbs, n_preview, bits2hex(bits_preview), mean(double(bits_preview)), lcid_dbg);
                                crc_fail_dump_count = crc_fail_dump_count + 1;
                                if crc_fail_dump_count == msg3_crc_fail_dump_limit
                                    fprintf('  [CRC失败内容] 已达到打印上限(%d)，后续省略。\n', msg3_crc_fail_dump_limit);
                                end
                            end
                            continue;
                        end

                        lcid_ok  = true;
                        lcid_val = NaN;
                        if length(bits) >= 8
                            lcid_bits = double(bits(4:8));
                            lcid_val  = sum(lcid_bits(:).' .* [16 8 4 2 1]);
                            lcid_ok   = (lcid_val == msg3_expected_lcid);
                        end
                        all_zero_pdu = all(bits == 0);
                        tbs_ok = (tbs <= msg3_max_reasonable_tbs);
                        plausible_ok = true;
                        if all_zero_pdu, plausible_ok = false; end  % 全0假命中，无条件拒绝
                        if msg3_strict_mode
                            if ~lcid_ok,    plausible_ok = false; end
                            if ~tbs_ok,     plausible_ok = false; end
                        end
                        if ~plausible_ok
                            continue;
                        end

                        fprintf('\n╔══════════════════════════════════════════════╗\n');
                        fprintf('║  ✅  CRC 校验通过 — Msg3 解码大获成功！      ║\n');
                        fprintf('╚══════════════════════════════════════════════╝\n');
                        fprintf('  命中参数         : [CFO补救] delta=%+d, CFO=%+d Hz, RV=%d, TBS=%d bits, Short=%d, TA倍率=x%d\n', ...
                            delta_cand, cfo_cand, rv, tbs, shortened, fine_best_ta_scale);
                        fprintf('  命中配置         : NCellID=%d, PRBSet=%s, CS=%d, CShift=%d, PhyHop=%s\n', ...
                            ue_cfo.NCellID, formatPrbSetForPrint(chs_cfo.PRBSet), chs_cfo.DynCyclicShift, fine_best_cshift, best_phy_hop);
                        fprintf('  MAC PDU (HEX)   : %s\n', bits2hex(bits));

                        decode_ok = true;
                        best_decode_delta    = delta_cand;
                        best_decode_rv       = rv;
                        best_decode_tbs      = tbs;
                        best_decode_noise    = noiseEst;
                        best_decode_shortened = shortened;
                        best_decode_ncellid  = ue_cfo.NCellID;
                        best_decode_rb_start = min(chs_cfo.PRBSet(:,1));
                        best_decode_rb_count = size(chs_cfo.PRBSet, 1);
                        best_decode_phy_hop  = best_phy_hop;
                        best_decode_cs       = chs_cfo.DynCyclicShift;
                        best_decode_cshift_base = fine_best_cshift;
                        best_decode_cfo_hz   = cfo_cand;
                        best_decode_ta_scale = fine_best_ta_scale;
                        rxEq_best_decode     = rxEq;
                        ue_m3 = ue_cfo;
                        chs_m3 = chs_cfo;
                        break;
                    end
                    if cfo_decode_stop, break; end
                    if decode_ok, break; end
                end
                if cfo_decode_stop, break; end
                if decode_ok, break; end
            end
            if ~decode_ok && isempty(rxEq_best_decode)
                rxEq_best_decode = rxEq;
                best_decode_noise = noiseEst;
            end
            if cfo_decode_stop, break; end
            if decode_ok, break; end
        end

        if cfo_decode_stop && ~decode_ok
            fprintf('  [CFO补救] 达到解码预算并提前停止: Turbo调用=%d, 用时=%.1fs\n', ...
                cfo_decode_turbo_calls, toc(cfo_decode_timer));
        end

        if ~decode_ok
            fprintf('  [CFO补救] Turbo解码结束，未发现CRC通过 (Turbo调用=%d, 用时=%.1fs, 严格反伪命中仍生效)。\n', ...
                cfo_decode_turbo_calls, toc(cfo_decode_timer));
        end
    else
        fprintf('  [CFO补救] 未找到有效频偏候选。\n');
    end
end

if ~decode_ok
    total_decode_attempts = numel(hyp_decode) * numel(msg3_shortened_candidates) * numel(rv_candidates) * numel(tbs_candidates);
    fprintf('\n╔══════════════════════════════════════════════╗\n');
    fprintf('║  ❌  未命中有效Msg3: 所有候选均未通过判决      ║\n');
    fprintf('╚══════════════════════════════════════════════╝\n');
    fprintf('  失败原因概览     : 在当前约束下未出现CRC通过且合理的候选\n');
    fprintf('  尝试组合总数     : %d (Top-%d x Short=%d x RV=%d x TBS=%d)\n', ...
        total_decode_attempts, numel(hyp_decode), numel(msg3_shortened_candidates), numel(rv_candidates), numel(tbs_candidates));
    fprintf('  当前关键约束     : strict=%d, accept_only_hint_tbs=%d, hint_tbs=%d\n', ...
        msg3_strict_mode, msg3_accept_only_hint_tbs, msg3_hint_tbs_first);
    fprintf('  参考最强DMRS候选 : delta=%+d, corr=%.4f, NCellID=%d, RB=[%d:%d], CS=%d, CShift=%d\n', ...
        best_delta, best_corr, best_ncellid, best_rb_start, best_rb_start + best_rb_count - 1, best_cs, best_cshift_base);
    fprintf('  建议下一步       : 1)核对该事件是否确为TBS=144 2)放开msg3_rescue_enable做NCellID救援 3)检查Msg1锚点与主机时钟偏差\n\n');
end

decoded_hex = "";
if decode_ok && exist('bits', 'var') && ~isempty(bits)
    decoded_hex = string(bits2hex(bits));
end

AUTO_DECODE_RESULT = struct();
AUTO_DECODE_RESULT.auto_mode_enabled = auto_mode_enabled;
AUTO_DECODE_RESULT.manual_like_mode = manual_like_mode;
AUTO_DECODE_RESULT.decode_ok = logical(decode_ok);
AUTO_DECODE_RESULT.preamble_idx = preamble_idx;
AUTO_DECODE_RESULT.tc_rnti = tc_rnti;
AUTO_DECODE_RESULT.tc_rnti_hex = upper(string(dec2hex(tc_rnti, 4)));
AUTO_DECODE_RESULT.approx_prach_sec_csv = approx_prach_sec_csv_input;
AUTO_DECODE_RESULT.approx_prach_sec_iq = approx_prach_sec;
AUTO_DECODE_RESULT.host_to_iq_time_bias_sec = host_to_iq_time_bias_sec;
AUTO_DECODE_RESULT.msg3_frame = msg3_frame;
AUTO_DECODE_RESULT.msg3_sf = msg3_sf;
AUTO_DECODE_RESULT.msg3_rb_start = msg3_rb_start;
AUTO_DECODE_RESULT.msg3_rb_count = msg3_rb_count;
AUTO_DECODE_RESULT.msg3_hint_tbs_first = msg3_hint_tbs_first;
AUTO_DECODE_RESULT.msg3_accept_only_hint_tbs = logical(msg3_accept_only_hint_tbs);
AUTO_DECODE_RESULT.best_corr = best_corr;
AUTO_DECODE_RESULT.best_delta = best_delta;
AUTO_DECODE_RESULT.best_decode_delta = best_decode_delta;
AUTO_DECODE_RESULT.best_decode_rv = best_decode_rv;
AUTO_DECODE_RESULT.best_decode_tbs = best_decode_tbs;
AUTO_DECODE_RESULT.best_decode_shortened = best_decode_shortened;
AUTO_DECODE_RESULT.best_decode_ncellid = best_decode_ncellid;
AUTO_DECODE_RESULT.best_decode_rb_start = best_decode_rb_start;
AUTO_DECODE_RESULT.best_decode_rb_count = best_decode_rb_count;
AUTO_DECODE_RESULT.best_decode_cs = best_decode_cs;
AUTO_DECODE_RESULT.best_decode_cshift_base = best_decode_cshift_base;
AUTO_DECODE_RESULT.best_decode_noise = best_decode_noise;
AUTO_DECODE_RESULT.best_decode_phy_hop = string(best_decode_phy_hop);
AUTO_DECODE_RESULT.decoded_hex = decoded_hex;
AUTO_DECODE_RESULT.cfo_rescue_attempted = logical(cfo_rescue_attempted);
AUTO_DECODE_RESULT.cfo_rescue_best_corr = cfo_rescue_best_corr;
AUTO_DECODE_RESULT.cfo_rescue_best_cfo = cfo_rescue_best_cfo;
AUTO_DECODE_RESULT.cfo_rescue_best_delta = cfo_rescue_best_delta;
AUTO_DECODE_RESULT.rejected_crc_count = rejected_crc_count;
AUTO_DECODE_RESULT.rescue_attempted = logical(rescue_attempted);
AUTO_DECODE_RESULT.rescue_candidate_count = rescue_candidate_count;

function y = applyCFOCompensation(x, cfoHz, fs)
if isempty(x) || ~isfinite(cfoHz) || ~isfinite(fs) || fs <= 0
    y = x;
    return;
end
n = (0:numel(x)-1).';
y = x(:) .* exp(-1j * 2 * pi * cfoHz * n / fs);
if isrow(x)
    y = y.';
end
end

function cand = runMsg1MfCandidateSearch( ...
    binFile, rawFs, detFs, decim, sf_det, preamble_idx, ...
    prach_seqidx_candidates, prach_cshiftidx_candidates, prach_freqoffset_candidates, ...
    approx_prach_sec, approx_prach_sec_csv, bias_sec, nUlRb, highspeed_known)

approx_prach_raw = round(approx_prach_sec * rawFs);
mf_radius_raw    = round(0.8 * rawFs);
mf_raw_start     = max(0, approx_prach_raw - mf_radius_raw);
mf_raw_len       = 2 * mf_radius_raw;

xRaw_mf = readIQBlock(binFile, mf_raw_start, mf_raw_len);
xDet_mf = resample(xRaw_mf, 1, decim);

ue_p = struct('NULRB',nUlRb,'DuplexMode','FDD');
approx_local_det = round((approx_prach_raw - mf_raw_start) / decim);
diag_half_det = round(3 * sf_det);
diag_l = max(1, approx_local_det - diag_half_det);
diag_r = min(length(xDet_mf), approx_local_det + diag_half_det);
xDet_diag = xDet_mf(diag_l:diag_r);
diag_start_det0 = floor(mf_raw_start/decim) + (diag_l - 1);

hs_for_diag = 0;
if nargin >= 14 && isfinite(highspeed_known), hs_for_diag = highspeed_known; end
[prach_cfg_best, prach_diag_top] = quickPrachParamSearch( ...
    xDet_diag, ue_p, preamble_idx, ...
    prach_seqidx_candidates, prach_cshiftidx_candidates, prach_freqoffset_candidates, ...
    diag_start_det0, detFs, hs_for_diag);

hs = 0;
if nargin >= 14 && isfinite(highspeed_known)
    hs = round(highspeed_known);
end
chs_p = struct('Format',0, ...
               'SeqIdx',        prach_cfg_best.SeqIdx, ...
               'PreambleIdx',   preamble_idx, ...
               'CyclicShiftIdx',prach_cfg_best.CyclicShiftIdx, ...
               'HighSpeed',     hs, ...
               'FreqOffset',    prach_cfg_best.FreqOffset);

ref  = ltePRACH(ue_p, chs_p);
L_ref = length(ref);
mf   = conj(flipud(ref(:)));

y = fftfilt(mf, xDet_mf);
validIdx = L_ref : length(y);
Eref = sum(abs(ref).^2);
Ex   = fftfilt(ones(L_ref,1), abs(xDet_mf).^2);
score = abs(y(validIdx)).^2 ./ max(Eref .* Ex(validIdx), eps);

[global_best_score, global_best_local_idx] = max(score);
global_start_det0 = (validIdx(global_best_local_idx) - L_ref) + floor(mf_raw_start/decim);
global_time_sec   = global_start_det0 / detFs;

target_half_ms  = 20;
target_half_det = round(target_half_ms * sf_det);
gate_l = max(1, approx_local_det - target_half_det);
gate_r = min(length(score), approx_local_det + target_half_det);
if gate_r < gate_l
    gate_l = 1;
    gate_r = length(score);
end

[target_score, target_idx_rel] = max(score(gate_l:gate_r));
best_local_idx   = gate_l + target_idx_rel - 1;
best_score       = target_score;
msg1_start_det0  = (validIdx(best_local_idx) - L_ref) + floor(mf_raw_start/decim);
best_time_sec    = msg1_start_det0 / detFs;
best_time_ms_in_window = (best_local_idx - 1) / sf_det;
time_err_ms_vs_expected = (best_time_sec - approx_prach_sec) * 1e3;
csv_msg1_det0    = round(approx_prach_sec * detFs);

if best_score >= 0.1
    msg1_anchor_det0 = msg1_start_det0;
    msg1_anchor_src  = 'MF锁定';
else
    msg1_anchor_det0 = csv_msg1_det0;
    msg1_anchor_src  = 'CSV锚点回退';
end

cand = struct();
cand.bias_sec = bias_sec;
cand.approx_prach_sec = approx_prach_sec;
cand.approx_prach_sec_csv = approx_prach_sec_csv;
cand.approx_prach_raw = approx_prach_raw;
cand.mf_raw_start = mf_raw_start;
cand.mf_raw_len = mf_raw_len;
cand.xDet_mf = xDet_mf;
cand.ue_p = ue_p;
cand.prach_cfg_best = prach_cfg_best;
cand.prach_diag_top = prach_diag_top;
cand.chs_p = chs_p;
cand.score = score;
cand.approx_local_det = approx_local_det;
cand.gate_l = gate_l;
cand.gate_r = gate_r;
cand.global_best_score = global_best_score;
cand.global_best_local_idx = global_best_local_idx;
cand.global_time_sec = global_time_sec;
cand.best_local_idx = best_local_idx;
cand.best_score = best_score;
cand.msg1_start_det0 = msg1_start_det0;
cand.best_time_sec = best_time_sec;
cand.best_time_ms_in_window = best_time_ms_in_window;
cand.time_err_ms_vs_expected = time_err_ms_vs_expected;
cand.csv_msg1_det0 = csv_msg1_det0;
cand.msg1_anchor_det0 = msg1_anchor_det0;
cand.msg1_anchor_src = msg1_anchor_src;
end

function prbSet = buildMsg3PrbSet(rbStart, rbCount, nUlRb, phyHopMode)
if nargin < 4 || isempty(phyHopMode)
    phyHopMode = 'off';
end

slot0 = rbStart + (0:rbCount-1);
if isempty(slot0) || any(slot0 < 0) || any(slot0 > (nUlRb - 1))
    prbSet = [];
    return;
end

if strcmpi(phyHopMode, 'type2')
    hopShift = floor(nUlRb / 2);
    slot1Start = mod(rbStart + hopShift, nUlRb);
    slot1 = mod(slot1Start + (0:rbCount-1), nUlRb);
    prbSet = [slot0(:), slot1(:)];
else
    prbSet = slot0(:);
end
end

function txt = formatPrbSetForPrint(prbSet)
if isempty(prbSet)
    txt = '[]';
    return;
end

if size(prbSet, 2) == 1
    txt = sprintf('[%d:%d]', min(prbSet(:,1)), max(prbSet(:,1)));
else
    txt = sprintf('S0[%d:%d],S1[%d:%d]', ...
        min(prbSet(:,1)), max(prbSet(:,1)), min(prbSet(:,2)), max(prbSet(:,2)));
end
end

function [pOffS0, pOffS1, pHopS0, pHopS1] = compareMsg3PhyHopEnergy(rxGrid, rbStart, rbCount, nUlRb)
prbOff = buildMsg3PrbSet(rbStart, rbCount, nUlRb, 'off');
prbHop = buildMsg3PrbSet(rbStart, rbCount, nUlRb, 'type2');
[pOffS0, pOffS1] = slotDataEnergyByPrbSet(rxGrid, prbOff);
[pHopS0, pHopS1] = slotDataEnergyByPrbSet(rxGrid, prbHop);
end

function [pSlot0, pSlot1] = slotDataEnergyByPrbSet(rxGrid, prbSet)
pSlot0 = NaN;
pSlot1 = NaN;
if isempty(rxGrid) || isempty(prbSet)
    return;
end

scPerRb = 12;
nSc = size(rxGrid, 1);
symSlot0Data = [1 2 3 5 6 7];
symSlot1Data = [8 9 10 12 13 14];

rbSlot0 = prbSet(:,1).';
if size(prbSet,2) >= 2
    rbSlot1 = prbSet(:,2).';
else
    rbSlot1 = rbSlot0;
end

scSlot0 = reshape(rbSlot0(:) * scPerRb + (1:scPerRb), 1, []);
scSlot1 = reshape(rbSlot1(:) * scPerRb + (1:scPerRb), 1, []);
scSlot0 = unique(scSlot0(scSlot0 >= 1 & scSlot0 <= nSc));
scSlot1 = unique(scSlot1(scSlot1 >= 1 & scSlot1 <= nSc));
if isempty(scSlot0) || isempty(scSlot1)
    return;
end

symSlot0Data = symSlot0Data(symSlot0Data <= size(rxGrid,2));
symSlot1Data = symSlot1Data(symSlot1Data <= size(rxGrid,2));
if isempty(symSlot0Data) || isempty(symSlot1Data)
    return;
end

tmp0 = rxGrid(scSlot0, symSlot0Data);
tmp1 = rxGrid(scSlot1, symSlot1Data);
pSlot0 = mean(abs(tmp0(:)).^2);
pSlot1 = mean(abs(tmp1(:)).^2);
end

function [rxEqOut, cpeApplied, cpeSpanDeg] = applyDmrsCpeCorrection(ue, chs, rxGrid, H, noiseEst, rxEqIn, puschInd, cpeMode)
rxEqOut = rxEqIn;
cpeApplied = false;
cpeSpanDeg = 0;

if nargin < 8 || isempty(cpeMode) || strcmpi(cpeMode, 'off')
    return;
end

try
    dmrsIdx = ltePUSCHDRSIndices(ue, chs);
    dmrsRef = ltePUSCHDRS(ue, chs);
    if isempty(dmrsIdx) || isempty(dmrsRef)
        return;
    end

    rxDmrsEq = lteEqualizeMMSE(rxGrid(dmrsIdx), H(dmrsIdx), noiseEst);
    [~, symDmrs] = ind2sub(size(rxGrid), dmrsIdx);
    [~, symData] = ind2sub(size(rxGrid), puschInd);
    if isempty(symData)
        return;
    end

    uSym = unique(symDmrs(:).');
    if isempty(uSym)
        return;
    end

    ph = zeros(1, numel(uSym));
    for ii = 1:numel(uSym)
        m = (symDmrs == uSym(ii));
        acc = sum(rxDmrsEq(m) .* conj(dmrsRef(m)));
        if abs(acc) < eps
            return;
        end
        ph(ii) = angle(acc);
    end
    ph = unwrap(ph);

    if strcmpi(cpeMode, 'common') || numel(uSym) < 2
        phData = ph(1) * ones(size(symData));
    else
        phData = interp1(double(uSym), ph, double(symData), 'linear', 'extrap');
    end

    rxEqOut = rxEqIn .* exp(-1j * phData(:));
    cpeApplied = true;
    cpeSpanDeg = (max(phData) - min(phData)) * 180 / pi;
catch
    % 保持原始rxEq，避免诊断增强影响主流程稳定性
end
end

function diagCount = printRxEqAmpDiag(enableFlag, diagCount, diagLimit, tag, rxEq, corrVal, noiseEst)
if ~enableFlag || isempty(rxEq) || diagCount >= diagLimit
    return;
end

meanAmp = mean(abs(rxEq));
maxAmp = max(abs(rxEq));
sigma2 = max(noiseEst, eps);
llrScale = 2 / sigma2;
fprintf('  [rxEq诊断] %s: mean_amp=%.4f, max_amp=%.4f, noise=%.3e, 2/sigma2=%.3e, corr=%.4f\n', ...
    tag, meanAmp, maxAmp, noiseEst, llrScale, corrVal);
if meanAmp < 0.01
    fprintf('  [rxEq诊断] 警告: mean_amp < 0.01，LLR可能塌缩，Turbo输出可能接近随机。\n');
end

diagCount = diagCount + 1;
if diagCount == diagLimit
    fprintf('  [rxEq诊断] 已达到打印上限(%d)，后续省略。\n', diagLimit);
end
end

function out = parseAutoHexRnti(v, defaultVal)
out = defaultVal;
try
    if isnumeric(v)
        x = double(v);
        if isfinite(x)
            out = round(x);
        end
        return;
    end

    s = lower(strtrim(char(string(v))));
    s = strrep(s, '0x', '');
    s = regexprep(s, '[^0-9a-f]', '');
    if ~isempty(s)
        out = hex2dec(s);
    end
catch
    out = defaultVal;
end
end
