# Quant Monograph & Blueprint Workspace (`QM5H v1.0` + `LGEM v2.0`)

This repository is an **open mathematical specification and engineering blueprint** for building algorithmic trading systems (MQL5 Expert Advisors or Python research engines). It does **not** ship with pre-compiled EA source code or live-optimized broker parameters.

When the user asks you to explain the math, scaffold an EA/bot, modify binary presets, or audit a MetaTrader 5 backtest report, follow this map and the invariants below.

---

## 1. Repository Map

| Area | Path | Purpose |
|---|---|---|
| **QM5H v1.0 Monograph** | `01_*.md` – `24_*.md`, `README.md` | Regime-switching XAUUSD hybrid control (Kalman + OU DCA + Fractional Kelly + QBC1 VM). |
| **LGEM v2.0 Spec** | `LGEM_Quant_Docs/00`–`06_*.md` | Liquidity Grab Entry Model (Institutional microstructure, Killzones, MSS/FVG, FSM `S0–S7`). |
| **LGEM Machine Contract** | `LGEM_Quant_Docs/Tonghop/Liq_Grab_Entry_Model.agent.yaml` | Deterministic YAML rules, parameters, and invariants for `LGEM-ALPHA-02`. |
| **Binary Reference** | `bin/xauusd_hybrid_v1.bin`, `bin/rule_program_v1.qbc`, `bin/xauusd_hybrid_v1_bits.txt` | Reference 128-byte preset (default/zeroed optimization fields) and QBC1 rule bytecode. |
| **Tools** | `tools/preset_codec.py`, `tools/decoder.html`, `tools/audit_mt5_report.py`, `tools/build_knowledge.py` | Codec/VM simulator, browser decoder, generic MT5 report auditor, knowledge builder. |
| **Knowledge Base** | `knowledge/qm5h_v1_knowledge.jsonl`, `.db`, `.qkb` | Structured Q&A dataset for RAG / local LLMs (see `knowledge/README.md`). |

---

## 2. Routing Table (Read Relevant Specs Before Coding)

| Task | Documents to Read |
|---|---|
| **QM5H Architecture & Conventions** | `01_architecture_overview.md`, `04_glossary_and_conventions.md`, `20_mql5_module_architecture.md` |
| **QM5H Regime & Microstructure** | `03_market_regime_classifier.md`, `08_microstructure_session_spread_filters.md` |
| **QM5H Engine A (Trend / Kalman)** | `05_kalman_filter_state_estimation.md`, `06_single_order_entry_and_sl_tp.md`, `07_breakeven_and_trailing_dynamics.md` |
| **QM5H Engine B (OU Mean-Reversion / DCA)** | `09_ou_mean_reversion_and_halflife.md`, `10_nonlinear_zscore_dca_grid.md`, `11_inventory_skew_tp_and_lot_sizing.md` |
| **QM5H Risk, Arbiter & Circuit Breakers** | `02_math_winrate_vs_tail_risk.md`, `12_risk_of_ruin_cvar_equity_guard.md`, `13_hybrid_arbiter_state_machine.md`, `14_fractional_kelly_vol_targeting.md`, `15_volatility_circuit_breaker.md` |
| **QM5H Binary Preset & QBC1 Bytecode** | `16_bitfield_gate_register.md`, `17_binary_preset_spec.md`, `18_rule_bytecode_isa.md`, `19_hex_dump_and_decoder_guide.md`, `tools/preset_codec.py` |
| **Validation, Overfit Checks & Ops** | `21_walk_forward_monte_carlo_dsr.md`, `22_forward_test_and_vps_checklist.md`, `23_failure_modes_and_postmortem.md`, `24_risk_disclaimer_and_release_notes.md` |
| **LGEM v2.0 Strategy & FSM** | `LGEM_Quant_Docs/00`–`06`, `LGEM_Quant_Docs/Tonghop/Liq_Grab_Entry_Model.agent.yaml` |

---

## 3. Mandatory Engineering & Quant Invariants

1. **Preserve Reference Specs:** Do not overwrite `01`–`24_*.md` or `LGEM_Quant_Docs/` unless explicitly requested. Place newly generated bot code in a dedicated directory (e.g. `my_ea/` or `src/`).
2. **Strict Non-Repaint / Zero-Lookahead:**
   - Multi-timeframe and closed-bar indicators in MQL5 must query shift `[1]`.
   - For `LGEM`, a fractal swing point with parameter `k` at bar `t` is only observable at bar `>= t + k`.
   - Update heavy statistical estimators on bar close (`OnNewBar`), and monitor stops, breakeven, trailing, and equity guards on tick (`OnTick`) with market-open/session checks.
3. **Numerical Stability & Broker Normalization:**
   - Clamp denominators (`ATR`, variance, std, tick size, margin) against division by zero. Use Joseph-form covariance updates for Kalman and $O(1)$ Welford/ring-buffer estimators.
   - Normalize lot sizes using `SYMBOL_TRADE_TICK_SIZE`, `SYMBOL_TRADE_TICK_VALUE`, and clamp to `SYMBOL_VOLUME_STEP` / `MIN` / `MAX`.
4. **Honest Optimization & Safety:**
   - Reference `.bin` defaults are **not** live-optimized parameters. Never fabricate backtest results or promise profitability.
   - Require Walk-Forward / CPCV (`PBO < 0.25`, `DSR >= 0.95`), MT5 Strategy Tester `Every tick based on real ticks (Model=4)`, and Demo/Cent Wald SPRT validation (`21`–`22`) before any real-capital deployment.

---

## 4. Skill Routing
- Building/evolving an MQL5 EA from `QM5H v1.0` $\to$ `.agents/skills/qm5h-mql5-builder/SKILL.md`
- Building/testing an `LGEM v2.0` bot $\to$ `.agents/skills/lgem-bot-builder/SKILL.md`
- Decoding/encoding `.bin`/`.qbc` or auditing MT5 reports $\to$ `.agents/skills/quant-auditor-and-codec/SKILL.md`
