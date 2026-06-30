# Msg5 (RRC Connection Setup Complete) Extraction — Design

Status: approved design, 2026-06-30. Branch: `feature/msg1-refactor`.

## Goal

Extend the existing MATLAB LTE pipeline (which detects Msg1/PRACH and decodes
Msg3) to also extract **Msg5 — the RRC Connection Setup Complete** uplink PUSCH.
Delivery is two-phase: a standalone test script first, then integration into the
`Run_Full_Auto_Msg1_Msg3.m` auto pipeline.

## Approved decisions (from brainstorming)

1. **Schedule source:** the OAI MAC log / MAC-LTE pcap carries the Msg5 UL grant
   (RB allocation, MCS, transmit subframe). Msg5 is therefore a *known-schedule*
   decode that mirrors the Msg3 path — not a blind search.
2. **Code structure:** add a new `msg5/` folder of thin wrappers that call the
   existing `msg3/` functions directly. The working `msg3/` code is **not edited**.
3. **Run mode:** **standalone-first, then integrate.**
   - Phase 1: a standalone `Run_Manual_Msg5.m` test harness.
   - Phase 2 (gated on Phase 1 passing): wire Msg5 into the auto pipeline.
4. **C-RNTI:** Msg5 PUSCH scrambling uses the **C-RNTI = the TC-RNTI**
   (`rar_rnti_hex`); OAI contention resolution promotes TC-RNTI to C-RNTI with
   the same value. Keep the existing RNTI-rescue as a safety net.
5. **Verification:** real capture (`rrc_setup_complete=1` + IQ `.bin`) will be
   recorded later. Build and verify on **synthetic LTE PUSCH** now; label the
   delivered verification level as "synthetic-verified; real-data pending".
6. **Anchor:** Msg5 anchors off the **Msg1** IQ detection (reusing the anchor the
   pipeline already computes) with a frame-delta delay. Msg4-anchoring is a
   future optional override, not in scope now.
7. **Eligibility:** Stage D attempts Msg5 whenever the Msg5 schedule columns are
   populated and **tags** the outcome; it does not hard-gate on
   `rrc_setup_complete==1`.

## Message model and what is reused

Msg5 is an uplink PUSCH, structurally identical to Msg3. The entire `msg3/`
decode core is reused **unchanged**:

```
calcMsg3StartSample (timing)
  -> readMsg3IqWindow
  -> makeMsg3Candidate (ue/chs structs)
  -> estimateMsg3Cfo
  -> searchMsg3DeltaByDmrs (DMRS-corr timing search, hopping Group/Off)
  -> decodeMsg3AtCandidate (CFO-pick, MMSE eq, CPE, turbo + CRC)
  -> rescues: NSubframe descrambling, NCellID, RNTI, CFO
```

Msg5 differs only in **parameters**, not algorithm: a later timing anchor, the
C-RNTI scrambling key, a DCI-0 (not RAR) grant, and a larger payload.

## New module: `msg5/` (thin wrappers; no edits to `msg3/`)

```
msg5/
  buildMsg5ManualConfig.m   % buildMsg3ManualConfig defaults + Msg5 overrides
  decodeMsg5ManualConfig.m  % maps Msg5 cfg -> calls decodeMsg3ManualConfig
  calcMsg5StartSample.m     % Msg5 timing anchor (the only genuinely new logic)
```

### `buildMsg5ManualConfig.m`

Returns the same struct shape as `buildMsg3ManualConfig()` (so the `msg3/`
functions accept it verbatim) with Msg5-appropriate defaults:

- `cfg.RNTI` — the C-RNTI (defaults to the TC-RNTI value).
- `cfg.decode.maxTbs` — raised (RRC Setup Complete + NAS can be several hundred
  bits; the Msg3 default of 512 may be too low). Default ~2048; final value
  confirmed against the real grant's MCS/RB-derived TBS.
- `cfg.search.halfWidthSamples` — widened (≈ 4800) and greedy stages enabled,
  because the Msg1->Msg5 gap is larger so timing drift / SFN-wrap risk grows.
- Optional `dynCyclicShift` sweep flag (see Decode risks below).
- Carries Msg5 schedule fields (frame/subframe/rbStart/rbCount or riv/mcs)
  reusing the existing `cfg.msg3.*` field names so no `msg3/` code needs new
  field lookups.

### `decodeMsg5ManualConfig.m`

Essentially:

```
cfg = buildMsg5ManualConfig();        % + caller overrides
cfg.msg3.* = <Msg5 schedule>;         % frame/subframe/rb/mcs into the reused fields
[cfg.msg3.delayMs, cfg.search.biasDetSamples] = calcMsg5StartSample(...);
result = decodeMsg3ManualConfig(cfg); % full reuse, all rescues available
```

The function exists so that (a) Msg5-specific defaults live in one place and
(b) the auto pipeline and the standalone script share one entry point.

### `calcMsg5StartSample.m` — the one new piece

Msg3 anchors at `Msg1_IQ_time + 11ms - TA`. Msg5 anchors off the **same Msg1 IQ
detection** with a larger, log-derived delay:

```
delayMs_msg5 = mod(msg5_frame - msg1_frame, 1024) * 10
             + (msg5_subframe - msg1_subframe)
startSample  = Msg1_IQ_anchor + delayMs_msg5 * sf_det - TA_advance + bias
```

SFN wrap is handled by the `mod 1024` term. This is the only genuinely new
arithmetic; it gets its own unit test.

**TA over the Msg1->Msg5 gap (review refinement):** Msg5 uses the UE's
*cumulative* timing advance, not just the RAR `taCmd`. If a Timing-Advance-Command
MAC CE was sent between Msg3 and Msg5, the RAR TA alone is stale. Policy:
- if the log exposes a cumulative/updated TA for the event, use it;
- otherwise reuse the RAR `taCmd` and rely on the **widened delta search window**
  to absorb residual TA drift (the Msg1->Msg5 gap is short, so drift is small).
This keeps Msg1-anchoring reliable without requiring a TA-update feed in v1.

## CSV schema + pcap extractor extension

New columns (read only if present; absent => Msg5 step skipped). Synthetic
example values shown:

| Column | Example | Meaning |
|---|---|---|
| `msg5_target_frame` | `230` | Msg5 SFN (int 0-1023) |
| `msg5_target_subframe` | `2` | Msg5 subframe (int 0-9) |
| `msg5_rb_start` | `2` | UL grant RB start (int) |
| `msg5_rb_count` *(or `msg5_riv`)* | `1` | UL grant RB count (int) |
| `msg5_mcs` | `0` | MCS index (int 0-28) -> modulation + TBS |
| `msg5_crnti_hex` *(optional)* | `"0C90"` | C-RNTI; defaults to `rar_rnti_hex` |

`Pcap_To_Msg3_Csv.m` / `Extract_Lte_Config_From_Pcap.m` gain a Msg5-grant
extraction pass (DCI-0 / MAC-LTE Msg5 PDU). **Caveat:** the exact OAI log/pcap
field names for the Msg5 grant are confirmed against the real capture recorded in
the verification step; until then the extractor fills what it can and leaves the
rest as a fillable template, the same pattern already used for Msg3. The MAC CSV
already tracks `msg4_gen_frame`, `rrc_setup_complete`, `rrc_connected`, so the
event boundary exists in the log today.

## Two-phase delivery

### Phase 1 — standalone `Run_Manual_Msg5.m`

Mirrors `Run_Manual_Msg3_Params.m`: a labeled USER-CONFIG block where the user
fills one event's parameters (binFile, Msg1 IQ anchor time, Msg5 schedule,
C-RNTI, NCellID/seq_group/cyclicShift), then it calls `decodeMsg5ManualConfig`
and prints the result (hex, corr, delta, TBS) with all rescues enabled. This is
the isolation harness used to validate Msg5 on synthetic data and then on one
real event before the pipeline is touched.

### Phase 2 — integrate into `Run_Full_Auto_Msg1_Msg3.m` (Stage D)

Gated on Phase 1 passing. Per MAC event, after the existing Msg3 decode:

- If Msg5 schedule columns are populated, build the Msg5 cfg (reusing the Msg1
  anchor already computed for the event) and call `decodeMsg5ManualConfig`.
- Append `msg5_decode_ok`, `msg5_decoded_hex`, `msg5_best_corr`, `msg5_tbs`,
  `msg5_delta`, `msg5_status` to the same summary row.

Integration anchors in `Run_Full_Auto_Msg1_Msg3.m`:
- `buildDecodeJobs` (~line 1112): extended to carry the Msg5 schedule fields.
- per-event decode loop (~lines 265-518): add the Stage D Msg5 call after Msg3.
- `makeEmptySummaryRow` / `buildConsoleSummaryTable`: add `msg5_*` columns.

The working Msg3 pipeline is never broken by unverified Msg5 code because Phase 2
only starts after Phase 1 is proven.

## Msg5-specific decode risks (explicit candidate axes, not assumptions)

Each is invisible to DMRS correlation (produces the high-corr / CRC-fail
symptom), so each is handled as an explicit search axis:

- **`dynCyclicShift` (n_DMRS_2):** comes from DCI-0, not the RAR. If the log does
  not provide it, sweep 0-7 in the Msg5 candidate builder.
- **Frequency hopping (`chs.Hopping`) (review refinement):** if OAI enables PUSCH
  frequency hopping for Msg5, `phyHop='Off'` fails — and simply toggling it on is
  NOT sufficient. Real hopping needs additional fields (`PUSCHHoppingOffset`,
  sub-band count/`NSBHop`) and per-slot PRB handling that `makeMsg3Candidate` does
  not set today. v1 assumes hopping disabled (the common OAI default for
  Msg3/Msg5) and confirms this against the real OAI config; wiring the full
  hopping path is a follow-up if the capture shows hopping enabled.
- **Larger TBS:** raise `cfg.decode.maxTbs` for Msg5 so a correct larger payload
  is not rejected by the sanity gate.

## Verification plan

- **Now (synthetic):**
  1. PUSCH round-trip: `lteULSCH`/`ltePUSCH` encode a known Msg5-sized payload at
     a chosen RB/MCS/NCellID/RNTI; add CFO + timing offset + AWGN; assert
     `decodeMsg5ManualConfig` recovers the exact bits with CRC pass.
  2. `calcMsg5StartSample` unit test: frame-delta and `mod 1024` SFN-wrap
     arithmetic against hand-computed expected sample offsets.
- **Later (real data):** end-to-end on the user's `.bin` + log once an
  `rrc_setup_complete=1` event is captured.
- Delivery message will state the exact level reached ("synthetic-verified;
  real-data pending"), per the project verification rule.

## Codex usage

Codex may be used during implementation as a second pair of eyes on (a) the
synthetic PUSCH test harness and (b) a cross-check of the LTE-toolbox Msg5 DMRS /
scrambling specifics; any differences are reconciled before delivery. Not used
during design.

## Out of scope

- Msg2 (RAR) and Msg4 (downlink PDSCH) decoding.
- Blind Msg5 search without a known schedule.
- Msg4-time anchoring (future optional override).
- PDCCH/DCI-0 blind decoding from IQ (schedule comes from the log/pcap).

## File summary

New files:
- `msg5/buildMsg5ManualConfig.m`
- `msg5/decodeMsg5ManualConfig.m`
- `msg5/calcMsg5StartSample.m`
- `Run_Manual_Msg5.m`
- a synthetic Msg5 test script (e.g. `msg5/tests/test_msg5_synthetic.m`)

Edited files (Phase 2 + extractor):
- `Run_Full_Auto_Msg1_Msg3.m` (Stage D + summary columns + buildDecodeJobs)
- `Pcap_To_Msg3_Csv.m` / `Extract_Lte_Config_From_Pcap.m` (Msg5 grant columns)
- MAC CSV template writer (new Msg5 columns)
