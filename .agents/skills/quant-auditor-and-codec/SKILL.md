---
name: quant-auditor-and-codec
description: >-
  Use when the user asks to decode or encode .bin/.qbc files, inspect QBC1 VM traces,
  build the knowledge base, or audit/compare MT5 backtest reports (.htm or _deals.csv).
---

# Quant Auditor & Binary Codec Workflow

## 1. Binary Preset (`.bin`) & QBC1 Bytecode (`.qbc`)
- Specs: `16_bitfield_gate_register.md`, `17_binary_preset_spec.md`, `18_rule_bytecode_isa.md`, `19_hex_dump_and_decoder_guide.md`.
- Regenerate and inspect reference binaries:
  ```bash
  python tools/preset_codec.py --out-dir bin
  ```
- For custom presets after Walk-Forward optimization, import `HybridPreset` and `encode_preset` from `tools/preset_codec.py`, verify the CRC32 checksum, and test feature vectors via `execute_qbc` / `trace_qbc` or `tools/decoder.html`.

## 2. Auditing MT5 Backtest Reports (`.htm` or `_deals.csv`)
Run the built-in auditor:
```bash
python tools/audit_mt5_report.py <path_to_report.htm_or_deals.csv>
```
Compare candidate vs baseline:
```bash
python tools/audit_mt5_report.py <new_report.htm> --compare <baseline_report.htm>
```
Review:
- Per-tag/engine attribution (derived from entry order comments).
- Weekday and server-hour PnL distribution (spot toxic rollover/illiquid hours).
- Circular Block Bootstrap (`5,000` trajectories, block `10`) `DD95%` and `DD99%` (Doc `21`).
- Wald SPRT $\Lambda_n$ status (`EDGE_CONFIRMED >= +2.89`, `EDGE_REJECTED_STOP <= -2.25`) for forward testing (Doc `22`).

## 3. Rebuilding Knowledge Base
If `knowledge/qm5h_v1_knowledge.jsonl` is updated:
```bash
python tools/build_knowledge.py
```
