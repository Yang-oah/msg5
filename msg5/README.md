# Msg5 (RRC Connection Setup Complete) Decoder

This folder adds **Msg5** decoding to the existing Msg1/Msg3 pipeline. Msg5 is
an uplink PUSCH structurally identical to Msg3, so it **reuses the Msg3 decode
core** — only the parameters differ (later timing anchor, C-RNTI scrambling,
DCI-0 grant, larger transport block).

**This folder is self-contained.** The Msg3 decode core and shared utilities are
vendored into `lib/`, so `msg5/` runs on its own — you do NOT need the `msg3/`
or `utils/` sibling folders on the machine. Copy the whole `msg5/` folder
(including `lib/` and `tests/`) and it works anywhere.

Requires the **MATLAB LTE System Toolbox** (same as the rest of the project).

## Files in this folder

| File | Purpose |
|---|---|
| `calcMsg5StartSample.m`   | Msg5 timing delay from the Msg1 anchor (SFN/subframe delta, with frame wrap) |
| `buildMsg5ManualConfig.m` | Msg5 decoder config defaults (C-RNTI, larger `maxTbs`, wider search window) |
| `decodeMsg5ManualConfig.m`| Top-level Msg5 decode — maps the Msg5 schedule into the Msg3 core and calls it |
| `Run_Manual_Msg5.m`       | Standalone single-event harness (fill config, run, see result) |
| `lib/`                    | Vendored Msg3 decode core + `utils/` (so this folder is standalone) |
| `tests/`                  | Self-tests (synthetic round-trip + timing arithmetic) |

The auto-pipeline integration (Stage D) lives in the main entry script
`../Run_Full_Auto_Msg1_Msg3.m`, not here — see section 3 below. That integration
uses the repo's own `msg3/`/`utils/`, not this `lib/` copy.

> Note: `lib/` is a **vendored copy** of `../msg3/` + `../utils/`. If you change
> the Msg3 decode core in the repo, refresh it with
> `cp ../msg3/*.m ../utils/*.m lib/`.

---

## 1. Confirm it works first (no capture needed)

A synthetic PUSCH round-trip proves the decoder is correct on your machine. The
scripts add their own paths, so you can run from anywhere — just point MATLAB at
the files:

```matlab
run <path-to>/msg5/tests/test_calcMsg5StartSample.m
run <path-to>/msg5/tests/test_buildMsg5ManualConfig.m
run <path-to>/msg5/tests/test_msg5_synthetic.m
```

Expect three `PASS` lines. The last one is the real gate — it encodes a known
Msg5-sized PUSCH, writes it to a temp `.bin`, decodes it, and asserts a CRC
pass plus an exact bit match:

```
PASS test_msg5_synthetic (TBS=..., corr=0.9xx, delta=+0)
```

> If `test_msg5_synthetic` errors on `lteULSCH(...)`, your toolbox version may
> use a different signature — report the error and the MATLAB version.

---

## 2. Decode ONE Msg5 from a real capture (standalone)

Open `msg5/Run_Manual_Msg5.m`, fill the USER CONFIG block, and run it. Example:

```matlab
cfg.binFile = 'D:\yourcapture.bin';   % interleaved float32 IQ .bin
cfg.rawFs   = 30.72e6;  cfg.detFs = 15.36e6;  cfg.NULRB = 50;
cfg.NCellID = 153;      cfg.RNTI  = hex2dec('0C90');   % C-RNTI (= TC-RNTI)

% Msg1 anchor: from the Stage-A Msg1 CSV (time_sec) + OAI MAC log SFN/subframe
cfg.msg1.timeSec  = 2.4553;
cfg.msg1.frame    = 228;   cfg.msg1.subframe = 9;

% Msg5 schedule: from the OAI log / DCI-0 UL grant
cfg.msg5.frame    = 240;   cfg.msg5.subframe = 3;
cfg.msg5.rbStart  = 2;     cfg.msg5.rbCount  = 3;   cfg.msg5.mcs = 4;

% PHY params: the same SIB2/DCI values you use for Msg3
cfg.dmrs.seqGroup = 0; cfg.dmrs.cyclicShift = 0; cfg.dmrs.dynCyclicShift = 0;
cfg.rar.taCmd     = 48;    % cumulative TA if known, else the RAR TA
```

It prints `decode_ok`, `hex`, `best_corr`, `delta`, `TBS`.

If `best_corr` is high (~0.9+) but CRC fails, a scrambling parameter is wrong —
turn on a rescue and re-run:

```matlab
cfg.rescue.rntiEnable    = true;  cfg.rescue.rntiCandidates = [hex2dec('0C90')];
% or sweep the DCI cyclic shift n_DMRS_2 if unknown:
% (try cfg.dmrs.dynCyclicShift = 0,1,...,7)
```

---

## 3. Decode Msg5 for a whole capture (integrated pipeline)

Run the normal entry script `../Run_Full_Auto_Msg1_Msg3.m` as usual — **the
Msg3 behaviour is unchanged**. To also decode Msg5, add these columns to the
MAC CSV you already feed it (the auto-generated MAC template now includes them):

| Column | Example | Meaning |
|---|---|---|
| `msg5_target_frame`    | `240`  | Msg5 SFN (0–1023) |
| `msg5_target_subframe` | `3`    | Msg5 subframe (0–9) |
| `msg5_rb_start`        | `2`    | UL grant RB start |
| `msg5_rb_count`        | `3`    | UL grant RB count |
| `msg5_mcs`             | `4`    | MCS index (0–28) |
| `msg5_crnti_hex`       | *(blank)* | C-RNTI; blank => uses that event's TC-RNTI |

The summary CSV `<prefix>-auto_msg3_summary.csv` then gains:
`msg5_status`, `msg5_decode_ok`, `msg5_decoded_hex`, `msg5_best_corr`,
`msg5_tbs`, `msg5_delta`. The console summary shows an `msg5_status` / `msg5_ok`
column per event.

`msg5_status` values:

| Value | Meaning |
|---|---|
| `ok`                  | Msg5 decoded, CRC passed |
| `crc_fail`            | signal present (corr >= 0.7) but CRC failed — collision or wrong PHY param |
| `no_signal`           | no Msg5 energy found in the window |
| `skipped_no_schedule` | no Msg5 columns for this event (Msg5 is opt-in per row) |
| `error`               | an exception occurred (message stored in `msg5_decoded_hex`) |

Rows with no `msg5_*` values are silently skipped, so adding the columns is
opt-in per event and never disturbs Msg3.

---

## Status / limitations

- **C-RNTI** defaults to the event's `rar_rnti_hex` (TC-RNTI), which OAI
  contention resolution promotes to C-RNTI with the same value. Only set
  `msg5_crnti_hex` if your eNB assigns a different one.
- **PUSCH frequency hopping** is assumed disabled (the common OAI default). If
  your eNB enables it for Msg5, decoding needs extra hopping parameters not yet
  wired here.
- **Automatic Msg5 extraction from pcap is not implemented yet** — fill the
  `msg5_*` CSV columns manually for now. Auto-extraction needs a real
  `rrc_setup_complete=1` capture to confirm the OAI DCI-0 field names.

Design and implementation notes:
`../docs/superpowers/specs/2026-06-30-msg5-extraction-design.md` and
`../docs/superpowers/plans/2026-06-30-msg5-extraction.md`.
