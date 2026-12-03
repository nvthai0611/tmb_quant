---
name: qm5h-mql5-builder
description: >-
  Use when the user asks to design, implement, compile, or iteratively improve
  a MetaTrader 5 (MQL5) Expert Advisor based on the QM5H v1.0 specification (docs 01-24).
---

# QM5H v1.0 MQL5 Implementation & Evolution Workflow

Because this repository ships the **specification** rather than pre-built `.mq5` source code, your job is to generate clean, modular, non-repaint MQL5 code into a new workspace folder (e.g., `mql5_ea/`) and help the user test and refine it on their own MT5 installation.

## Step 1: Align with Module Architecture (`20_mql5_module_architecture.md`)
Organize generated code cleanly under `mql5_ea/MQL5/`:
- `Experts/QM5H_EA.mq5`: `OnInit`, `OnDeinit`, `OnTick` (tick guards + `OnNewBar` dispatch).
- `Include/QM5H/`:
  - `CBinaryConfig.mqh` (128B `.bin` + CRC32, `.qbc` + CRC16 parser matching `17`–`18` and `tools/preset_codec.py`)
  - `CGateRegister.mqh` (64-bit bitmask register matching `16_bitfield_gate_register.md`)
  - `CQuantEstimators.mqh` ($O(1)$ Welford, RingBuffer, Hurst/DFA/VR, 2-State Joseph Kalman + NIS $\chi^2$, OU AR(1) OLS)
  - `CSingleEngine.mqh` (Engine A trend entry, SL/TP, ratchet BE/trailing per `05`–`08`)
  - `CDcaEngine.mqh` (Engine B nonlinear Z-score grid + HJB skewed basket TP per `09`–`11`)
  - `CHybridArbiter.mqh` (Hybrid automaton + QBC1 VM evaluation + `GlobalVariable` restart recovery per `13`)
  - `CRiskTargeting.mqh` (Fractional Kelly, vol targeting, CVaR/Hard Equity Cut per `12`, `14`, `15`)

## Step 2: Enforce Non-Repaint & Real-Broker Protections
- Closed-bar shift `[1]` for all HTF and bar-level estimators.
- Check `SYMBOL_TRADE_MODE_FULL` and trading session before `OrderModify` / `PositionModify` to avoid `[Market closed]` errors during daily rollovers.
- Tag orders consistently (e.g., `QM5H_A_*`, `QM5H_B_*`) with a dedicated Magic Number so `tools/audit_mt5_report.py` can attribute deals per engine.

## Step 3: Compile & Test on User's MT5
Ask the user for their local MT5 installation directory if they want automated compile/test, or provide exact commands for their terminal:
- **Compile:** `"<MT5_DIR>\MetaEditor64.exe" /compile:"<path_to_QM5H_EA.mq5>" /log:"compile.log"` (require `0 errors, 0 warnings`).
- **Backtest:** Run Strategy Tester with `Model=4` (*Every tick based on real ticks*) across multi-year history (`1Y` + `3Y`) and realistic latency stress (`100–200 ms`).

## Step 4: Iterative Improvement Loop
1. Export the MT5 `.htm` report or `_deals.csv` and audit it with:
   ```bash
   python tools/audit_mt5_report.py <report.htm>
   ```
2. Diagnose the weakest component (hour-of-day bleed, Engine A vs B drawdown, stop-loss sizing, or regime threshold) using `23_failure_modes_and_postmortem.md`.
3. Change **only 1–2 hypotheses per iteration**, re-compile, re-test across multiple periods (out-of-sample Walk-Forward per `21_walk_forward_monte_carlo_dsr.md`), and compare with `--compare`.
4. Keep changes only when risk-adjusted metrics (Profit Factor, Sharpe, Max Equity DD%, Bootstrap DD99%) improve across out-of-sample windows.
