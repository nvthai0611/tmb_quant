---
name: lgem-bot-builder
description: >-
  Use when the user asks to design, code, backtest, or optimize a trading bot
  based on the Liquidity Grab Entry Model (LGEM v2.0) in LGEM_Quant_Docs/.
---

# LGEM v2.0 (`LGEM-ALPHA-02`) Implementation Workflow

Always treat `LGEM_Quant_Docs/Tonghop/Liq_Grab_Entry_Model.agent.yaml` and `LGEM_Quant_Docs/00`–`06_*.md` as the deterministic contract.

## Step 1: Load the Contract First
Read:
1. `LGEM_Quant_Docs/Tonghop/Liq_Grab_Entry_Model.agent.yaml`
2. `LGEM_Quant_Docs/03_EXECUTION_STATE_MACHINE.md` (FSM `S0 -> S7`)
3. `LGEM_Quant_Docs/01_MARKET_MICROSTRUCTURE_AND_MATH.md` (LP, WBR, Displacement Z-score, MSS vs IDM, FVG/iFVG)

## Step 2: Enforce Non-Negotiable LGEM Invariants
1. **Zero Lookahead:** Fractal swing highs/lows with `fractal_k` at index `t` are NOT known until bar `t + k`. Never evaluate `high[t+1..t+k]` on live/historical bar `t`.
2. **Never Enter Mid-Sweep:** Only track sweep when price pierces LP and closes back inside within `max_recovery_candles`, with `wick_to_body_ratio >= 1.5` and bounded tail penetration (`0.05–0.85 * HTF_ATR`).
3. **Displacement + True MSS + Imbalance Required:** Require body Z-score `>= 1.5` (and volume Z-score `>= 1.0` where tick volume is meaningful), full-body close past true structural pivot (not shallow inducement), and valid FVG/iFVG (`>= 0.25 * ATR(14)`) in Premium/Discount.
4. **Temporal & Regime Gates:** Respect EST Killzones (`london_open`, `new_york_am`, `london_close`, `new_york_pm`), avoid trading inside `asian_range` accumulation window, enforce news blackout & `spread_to_sl <= 0.12`, and respect Hurst counter-trend bans (`> 0.65`).
5. **Risk & Exit Rules:** Never widen SL after submission; size via Quarter-Kelly capped fractional risk (`0.5%–1.0%`), enforce `min_rr_ratio >= 2.5`, move to BE at `+1.5R`, and enforce the daily circuit breaker (`-2.0%`).

## Step 3: Implement & Validate
- Put generated Python backtest code or MQL5 EA files into a dedicated directory (e.g., `lgem_bot/`).
- Validate using Walk-Forward splits (`05_ALGORITHMIC_IMPLEMENTATION_AND_BACKTEST.md`) and audit any MT5 exports with `tools/audit_mt5_report.py`.
