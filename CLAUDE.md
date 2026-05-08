# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Is

A MATLAB pipeline that detects LTE PRACH (Msg1) in raw IQ recordings and decodes the subsequent Msg3 (RRC Connection Request). Requires the **MATLAB LTE System Toolbox** (licensed) for `ltePRACH`, `ltePRACHDetect`, `ltePUSCHDRS`, `lteOFDMDemodulate`, `ltePUSCHDecode`, and related functions.

## Running the Pipeline

The only entry point is `Run_Full_Auto_Msg1_Msg3.m`. Run it directly from MATLAB — it has no CLI arguments. Everything is configured by editing the **user input section** at the top of the file.

```matlab
% Minimum required inputs to set before running:
binFile    = 'path/to/capture.bin';   % float32 IQ recording
macLogCsv  = 'path/to/mac_log.csv';  % ground-truth preamble/RNTI/Msg3 schedule

% Radio parameters — must match actual eNB SIB2:
rawFs = 15.36e6;          % capture sampling rate
detFs = 15.36e6;          % detection rate (set equal when decim=1)
decim = 1;
ue.NULRB = 50;            % 50=10MHz, 100=20MHz
chs.SeqIdx = 96;          % rootSequenceIndex from SIB2
chs.CyclicShiftIdx = 5;   % zeroCorrelationZoneConfig from SIB2
chs.HighSpeed = 1;        % 0=normal, 1=high-speed restricted set
chs.FreqOffset = 6;       % prach-FrequencyOffset from SIB2

% Msg3 decoder hints — from eNB PHY/RRC config:
msg3UserHints.ncellid     = 153;   % physCellId
msg3UserHints.tbs_bits    = 56;    % Msg3 transport block size in bits
msg3UserHints.cs          = 0;     % cyclic_shift_2_for_drms
msg3UserHints.cshift_base = 0;     % n_DMRS_1
msg3UserHints.seq_group   = 3;     % groupAssignmentPUSCH
```

Primary output: `<prefix>-auto_msg3_summary.csv` — one row per MAC event with `decode_ok`, `decoded_hex`, `best_corr`, `best_decode_tbs`, etc.

To re-run Msg3 without re-detecting Msg1, set `reuseExistingMsg1Csv = true` or delete the Msg1 CSV. The flag `autoSkipMsg1WhenCsvExists = true` (default) silently reuses an existing Msg1 CSV.

## Diagnostic Tools

When the pipeline fails, use these in order:

| Symptom | Tool |
|---|---|
| Don't know if Msg1 exists in the recording | `Msg1_BruteForce_Window_Scan.m` |
| Msg1 found but unsure if Msg3 signal is present | `Probe_Msg3_After_Msg1.m` |
| Have summary CSV, want to see offset distribution | `Plot_Msg3_Offset_Probe.m` |
| Msg1 detection returned zero results | `plotMsg1FailureDiag(binFile, rawFs, detFs, decim, ue, chs, preamble_idx, expectedTimeSec)` |
| Msg3 decode failed, want to see DMRS correlation landscape | `plotMsg3FailureDiag(binFile, rawFs, detFs, decim, ue, msg1TimeSec, msg3Frame, msg3Sf, ...)` |
| Don't know correct SeqIdx/CyclicShiftIdx/FreqOffset | `quickPrachParamSearch(xDet, ue_p, preamble_idx, seqCand, cshiftCand, freqCand, ...)` |

## Architecture

The pipeline has three stages. Sub-scripts are invoked via `run()` with a configuration struct injected into the workspace — **not** called as functions.

### Stage A — Msg1 Detection (`PRACH_msg1_chunk_realign_opt.m`)
Parameters injected as `MSG1_AUTO_CFG` struct. Processes the IQ file in 1-second chunks. Each chunk runs a two-phase detection:

1. **Timing phase**: FFT-based matched filter across all 64 preambles to estimate subframe boundary (`originDet0`). A chunk is **entirely skipped** if the best timing score is below `timingMinAdoptScore`. Once 3 consistent estimates agree within `lockOriginSpanRaw` samples, the origin is locked and timing is not recomputed for subsequent chunks.

2. **Detection phase**: Slides a 2ms window aligned to `originDet0`, calls `ltePRACHDetect`, then independently re-scores each hit via `estimatePrachHitScoresCached`. Hits below `hitScoreMin` are discarded.

**Two separate gates — both must pass:**
- `timingMinAdoptScore`: gates whether the chunk is processed at all
- `hitScoreMin`: gates whether an individual `ltePRACHDetect` result is kept

Both are set by `msg1SensitivityPreset` (`normal`/`weak`/`ultra_weak`) but can be individually overridden via `msg1OptOverrides` in `Run_Full_Auto_Msg1_Msg3.m`:
```matlab
msg1OptOverrides.hitScoreMin         = 1e-5;
msg1OptOverrides.timingMinAdoptScore = 1e-5;
```

### Stage B — Job Building (`buildDecodeJobs` inside `Run_Full_Auto_Msg1_Msg3.m`)
Joins the MAC CSV with Stage A detections. Matches by preamble index occurrence order (not time proximity). For each MAC event, builds 2–4 candidate `cfg` structs with different bridge policies (`manual_baseline`, `heuristic_fallback`) and delay/RB-count variants to try in sequence.

### Stage C — Msg3 Decoding (`Auto_Decode_Msg3.m`)
Parameters injected as `AUTO_CFG` struct. For each candidate config:
1. CFO pre-estimation (CP-based coarse + DMRS-based fine sweep)
2. DMRS correlation scan over ±`msg3_search_half` sample window
3. Turbo decoding with CRC check
4. Rescue passes (NCellID sweep 0–63, CFO rescue) on high-corr CRC failures

Returns `AUTO_DECODE_RESULT` struct. If `decode_ok = true`, pipeline moves to next MAC event; otherwise tries next candidate config.

## Shared Utilities

| File | Purpose |
|---|---|
| `readIQBlock.m` | Read float32 interleaved IQ binary (8 bytes/sample, 0-based offset, errors on short read) |
| `readLooseCsvTable.m` | Read MAC log CSVs that may have bare apostrophes or trailing commas |
| `dmrsCorrMetric.m` | Normalized DMRS correlation — coherent / noncoherent / hybrid modes |
| `bits2hex.m` | Bit vector → uppercase hex string |
| `quickPrachParamSearch.m` | Sweep SeqIdx × CyclicShiftIdx × FreqOffset to find correct PRACH parameters |

## IQ File Format

Binary: interleaved `float32` samples `[I₀ Q₀ I₁ Q₁ … Iₙ Qₙ]`, 8 bytes per complex sample. Filename encodes capture timestamp as `_YYYYMMDD_HHMMSS_uuuuuu`; this is parsed by `parseStartSecFromFilename` to align host log times with IQ sample times.

## Common Failure Modes

**Zero Msg1 detections despite correct parameters:**
Check console for `[Timing低置信] 跳过本段` — `timingMinAdoptScore` is blocking chunk processing. To diagnose, temporarily disable both gates:
```matlab
msg1OptOverrides.hitScoreMin         = 0;
msg1OptOverrides.timingMinAdoptScore = 0;
```
Run, inspect `hit_score` column in output CSV, then set thresholds just below the true Msg1's score.

**`ltePRACHInfo.SamplingRate` mismatch error on startup:**
`detFs` must exactly match what `ltePRACHInfo(ue, chs)` returns for your `ue.NULRB`. NULRB=50 → 15.36 MHz; NULRB=100 → 30.72 MHz.

**High DMRS correlation but CRC always fails:**
Usually wrong `ncellid`, `cshift_base`, or `seq_group`. Run `plotMsg3FailureDiag` to confirm signal presence, then sweep `ncellid_candidates` (0:503) inside `Auto_Decode_Msg3.m`.

**Stale Msg1 CSV being reused silently:**
Delete `<prefix>-msg1.csv` in the output directory, or set `autoSkipMsg1WhenCsvExists = false`.

## Git Workflow

Active branch: `refactor/cleanup`. Baseline snapshot: `main` (commit `69f6857`).
To recover any original file: `git checkout main -- <filename>.m`
