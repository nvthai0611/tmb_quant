#!/usr/bin/env python3
"""Generic MetaTrader 5 Backtest & Forward-Test Auditor for Quant Monographs.

Parses MT5 Strategy Tester .htm reports (UTF-16/UTF-8) or _deals.csv exports to compute:
- Official MT5 summary metrics (when .htm is supplied)
- Dynamic per-tag attribution by matching `out` deals to open `in` lots
- Hourly & weekday PnL breakdown + max consecutive losing deals
- Circular Block Bootstrap (5,000 trajectories, block=10) on compounded returns for DD95% / DD99%
- Wald SPRT log-likelihood ratio for forward-test edge monitoring
- Side-by-side comparison (--compare) between candidate and baseline reports
"""

from __future__ import annotations

import argparse
import csv
import math
import random
import re
import statistics
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Tuple


@dataclass
class Deal:
    time_str: str
    hour: int
    weekday: str
    symbol: str
    side: str        # buy / sell / balance
    direction: str   # in / out / ""
    volume: float
    price: float
    commission: float
    swap: float
    profit: float
    net: float
    balance: float
    comment: str


@dataclass
class OpenLot:
    tag: str
    side: str
    volume: float
    entry_price: float


@dataclass
class ReportAudit:
    path: Path
    summary: Dict[str, str] = field(default_factory=dict)
    initial_deposit: float = 10000.0
    total_closed_deals: int = 0
    total_net_pnl: float = 0.0
    gross_profit: float = 0.0
    gross_loss: float = 0.0
    profit_factor: float = 0.0
    win_rate_deals: float = 0.0
    max_bal_dd: float = 0.0
    max_bal_dd_pct: float = 0.0
    max_loss_streak: int = 0
    tag_stats: Dict[str, Dict[str, float]] = field(default_factory=dict)
    hour_pnl: Dict[int, float] = field(default_factory=dict)
    weekday_pnl: Dict[str, float] = field(default_factory=dict)
    dd95_pct: float = 0.0
    dd99_pct: float = 0.0
    sprt_lambda: float = 0.0
    sprt_status: str = "INSUFFICIENT_DATA"


def clean_num(val: str) -> float:
    s = val.replace("\xa0", " ").replace(" ", "").replace(",", "").strip()
    if not s:
        return 0.0
    return float(s)


def decode_text(path: Path) -> str:
    raw = path.read_bytes()
    for enc in ("utf-16", "utf-8-sig", "utf-8", "cp1252"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return raw.decode("utf-8", errors="replace")


def normalize_tag(comment: str) -> str:
    c = comment.strip()
    if not c:
        return "UNTAGGED"
    low = c.lower()
    if low.startswith(("sl ", "tp ", "so:")):
        return "UNTAGGED"
    # Group layer comments like QM5H_B_L1 -> QM5H_B, or keep first 2 underscore tokens
    parts = c.split("_")
    if len(parts) >= 2:
        return f"{parts[0]}_{parts[1]}"
    return c[:16]


def parse_time(time_str: str) -> Tuple[int, str]:
    for fmt in ("%Y.%m.%d %H:%M:%S", "%Y-%m-%d %H:%M:%S", "%Y.%m.%d %H:%M"):
        try:
            dt = datetime.strptime(time_str.strip(), fmt)
            return dt.hour, dt.strftime("%a")
        except ValueError:
            continue
    return -1, "UNK"


def parse_deals_csv(path: Path) -> Tuple[float, List[Deal]]:
    text = decode_text(path)
    deals: List[Deal] = []
    initial_dep = 10000.0
    reader = csv.DictReader(text.splitlines())
    first_bal = None
    for row in reader:
        t_str = row.get("time", row.get("Time", ""))
        hr, wd = parse_time(t_str)
        bal = clean_num(row.get("bal", row.get("Balance", "0")))
        net_v = clean_num(row.get("net", "0"))
        if first_bal is None and bal > 0:
            first_bal = bal
            initial_dep = max(1.0, bal - net_v)
        comm = clean_num(row.get("comm", row.get("Commission", "0")))
        swap = clean_num(row.get("swap", row.get("Swap", "0")))
        prof = clean_num(row.get("profit", row.get("Profit", "0")))
        if "net" not in row:
            net_v = prof + comm + swap
        deals.append(
            Deal(
                time_str=t_str,
                hour=hr,
                weekday=wd,
                symbol=row.get("sym", row.get("Symbol", "")),
                side=row.get("type", row.get("Type", "")).lower(),
                direction=row.get("dir", row.get("Direction", "")).lower(),
                volume=clean_num(row.get("vol", row.get("Volume", "0"))),
                price=clean_num(row.get("price", row.get("Price", "0"))),
                commission=comm,
                swap=swap,
                profit=prof,
                net=net_v,
                balance=bal,
                comment=row.get("cmt", row.get("Comment", "")).strip(),
            )
        )
    return initial_dep, deals


def parse_htm_report(path: Path) -> Tuple[Dict[str, str], float, List[Deal]]:
    html = decode_text(path)
    summary: Dict[str, str] = {}

    flat = re.sub(r"<[^>]+>", "\n", html)
    lines = [re.sub(r"\s+", " ", ln).strip() for ln in flat.splitlines() if ln.strip()]
    wanted = {
        "Symbol:": "Symbol",
        "Period:": "Period",
        "Initial Deposit:": "Initial Deposit",
        "Total Net Profit:": "Total Net Profit",
        "Gross Profit:": "Gross Profit",
        "Gross Loss:": "Gross Loss",
        "Profit Factor:": "Profit Factor",
        "Expected Payoff:": "Expected Payoff",
        "Recovery Factor:": "Recovery Factor",
        "Sharpe Ratio:": "Sharpe Ratio",
        "Balance Drawdown Maximal:": "Balance DD Max",
        "Equity Drawdown Maximal:": "Equity DD Max",
        "Total Trades:": "Total Trades",
        "Total Deals:": "Total Deals",
        "Profit Trades (% of total):": "Profit Trades",
    }
    for i, ln in enumerate(lines):
        if ln in wanted and i + 1 < len(lines):
            summary[wanted[ln]] = lines[i + 1]

    initial_dep = 10000.0
    if "Initial Deposit" in summary:
        try:
            initial_dep = clean_num(summary["Initial Deposit"])
        except ValueError:
            pass

    deals: List[Deal] = []
    idx = html.find("<b>Deals</b>")
    if idx == -1:
        idx = html.rfind("Deals")
    if idx != -1:
        rows = re.findall(r"<tr[^>]*>(.*?)</tr>", html[idx:], re.S)
        for row_html in rows:
            cells = [
                re.sub(r"\s+", " ", re.sub(r"<[^>]+>", "", c)).strip()
                for c in re.findall(r"<t[dh][^>]*>(.*?)</t[dh]>", row_html, re.S)
            ]
            if len(cells) < 13 or cells[0] == "Time":
                continue
            t_str, _, sym, side, direction, vol_s, px_s, _, comm_s, swap_s, prof_s, bal_s, cmt = cells[:13]
            if side.lower() == "balance":
                try:
                    initial_dep = clean_num(prof_s)
                except ValueError:
                    pass
                continue
            hr, wd = parse_time(t_str)
            comm = clean_num(comm_s)
            swap = clean_num(swap_s)
            prof = clean_num(prof_s)
            deals.append(
                Deal(
                    time_str=t_str,
                    hour=hr,
                    weekday=wd,
                    symbol=sym,
                    side=side.lower(),
                    direction=direction.lower(),
                    volume=clean_num(vol_s),
                    price=clean_num(px_s),
                    commission=comm,
                    swap=swap,
                    profit=prof,
                    net=prof + comm + swap,
                    balance=clean_num(bal_s),
                    comment=cmt.strip(),
                )
            )
    return summary, initial_dep, deals


def attribute_and_audit(path: Path, summary: Dict[str, str], initial_dep: float, deals: List[Deal]) -> ReportAudit:
    audit = ReportAudit(path=path, summary=summary, initial_deposit=initial_dep)
    open_lots: List[OpenLot] = []

    tag_acc: Dict[str, Dict[str, float]] = defaultdict(
        lambda: {"count": 0.0, "wins": 0.0, "net": 0.0, "gp": 0.0, "gl": 0.0}
    )
    hour_acc: Dict[int, float] = defaultdict(float)
    wd_acc: Dict[str, float] = defaultdict(float)

    closed_rets: List[float] = []
    running_bal = initial_dep
    peak_bal = initial_dep
    max_dd = 0.0
    max_dd_pct = 0.0
    cur_loss_streak = 0
    max_loss_streak = 0

    for d in deals:
        if d.direction == "in":
            open_lots.append(OpenLot(tag=normalize_tag(d.comment), side=d.side, volume=d.volume, entry_price=d.price))
            continue

        if d.direction != "out":
            continue

        target_in_side = "buy" if d.side == "sell" else "sell"
        implied_entry = d.price
        if d.volume > 0:
            sign = 1.0 if target_in_side == "buy" else -1.0
            implied_entry = d.price - sign * (d.profit / (d.volume * 100.0))

        matched_tag = normalize_tag(d.comment)
        if matched_tag == "UNTAGGED":
            candidates = [i for i, lot in enumerate(open_lots) if lot.side == target_in_side and lot.volume > 1e-6]
            if candidates:
                best_idx = min(candidates, key=lambda idx: abs(open_lots[idx].entry_price - implied_entry))
                matched_tag = open_lots[best_idx].tag
                rem = d.volume
                take = min(rem, open_lots[best_idx].volume)
                open_lots[best_idx].volume -= take
                rem -= take
                for idx in candidates:
                    if rem <= 1e-6:
                        break
                    if open_lots[idx].volume > 1e-6:
                        t2 = min(rem, open_lots[idx].volume)
                        open_lots[idx].volume -= t2
                        rem -= t2
                open_lots = [lot for lot in open_lots if lot.volume > 1e-6]

        audit.total_closed_deals += 1
        prev_bal = max(1.0, running_bal)
        closed_rets.append(max(-0.99, d.net / prev_bal))
        audit.total_net_pnl += d.net
        running_bal = d.balance if d.balance > 0 else (initial_dep + audit.total_net_pnl)

        if d.net > 0:
            audit.gross_profit += d.net
            cur_loss_streak = 0
        elif d.net < 0:
            audit.gross_loss += abs(d.net)
            cur_loss_streak += 1
            max_loss_streak = max(max_loss_streak, cur_loss_streak)

        st = tag_acc[matched_tag]
        st["count"] += 1.0
        st["net"] += d.net
        if d.net > 0:
            st["wins"] += 1.0
            st["gp"] += d.net
        elif d.net < 0:
            st["gl"] += abs(d.net)

        if d.hour >= 0:
            hour_acc[d.hour] += d.net
            wd_acc[d.weekday] += d.net

        peak_bal = max(peak_bal, running_bal)
        dd = peak_bal - running_bal
        if dd > max_dd:
            max_dd = dd
        if peak_bal > 0:
            max_dd_pct = max(max_dd_pct, (dd / peak_bal) * 100.0)

    audit.max_bal_dd = max_dd
    audit.max_bal_dd_pct = max_dd_pct
    audit.max_loss_streak = max_loss_streak
    audit.profit_factor = (audit.gross_profit / audit.gross_loss) if audit.gross_loss > 0 else 99.99
    if audit.total_closed_deals > 0:
        wins_total = sum(v["wins"] for v in tag_acc.values())
        audit.win_rate_deals = 100.0 * wins_total / audit.total_closed_deals

    audit.tag_stats = dict(tag_acc)
    audit.hour_pnl = dict(sorted(hour_acc.items()))
    audit.weekday_pnl = dict(wd_acc)

    # Circular Block Bootstrap (5,000 paths, block=10) on compounded deal returns
    if len(closed_rets) >= 20:
        rng = random.Random(42)
        n = len(closed_rets)
        block = 10
        n_blocks = math.ceil(n / block)
        max_dds: List[float] = []
        for _ in range(5000):
            eq = 1.0
            pk = 1.0
            mdd = 0.0
            taken = 0
            for _b in range(n_blocks):
                start = rng.randrange(0, n)
                for offset in range(block):
                    if taken >= n:
                        break
                    eq *= (1.0 + closed_rets[(start + offset) % n])
                    taken += 1
                    if eq > pk:
                        pk = eq
                    dd_p = ((pk - eq) / pk) * 100.0 if pk > 0 else 100.0
                    if dd_p > mdd:
                        mdd = dd_p
            max_dds.append(mdd)
        max_dds.sort()
        audit.dd95_pct = max_dds[int(0.95 * len(max_dds))]
        audit.dd99_pct = max_dds[int(0.99 * len(max_dds))]

        sigma = statistics.pstdev(closed_rets)
        if sigma > 1e-9:
            mu_target = 0.15 * sigma
            mean_x = statistics.mean(closed_rets)
            lam = (n * mu_target * (mean_x - 0.5 * mu_target)) / (sigma * sigma)
            audit.sprt_lambda = lam
            if lam >= 2.89:
                audit.sprt_status = "EDGE_CONFIRMED (H1 >= 2.89)"
            elif lam <= -2.25:
                audit.sprt_status = "EDGE_REJECTED_STOP (H0 <= -2.25)"
            else:
                audit.sprt_status = "CONTINUE_OBSERVING"

    return audit


def load_audit(path: Path) -> ReportAudit:
    if path.suffix.lower() == ".csv":
        init_dep, deals = parse_deals_csv(path)
        return attribute_and_audit(path, {}, init_dep, deals)
    summary, init_dep, deals = parse_htm_report(path)
    return attribute_and_audit(path, summary, init_dep, deals)


def print_audit(a: ReportAudit) -> None:
    print(f"\n=== MT5 QUANT AUDIT: {a.path.name} ===")
    if a.summary:
        for k in ("Symbol", "Period", "Initial Deposit", "Total Net Profit", "Profit Factor", "Sharpe Ratio", "Recovery Factor", "Balance DD Max", "Equity DD Max", "Total Trades", "Profit Trades"):
            if k in a.summary:
                print(f"  {k:<18}: {a.summary[k]}")
    print(f"  Closed Deals      : {a.total_closed_deals} | Deal Winrate: {a.win_rate_deals:.2f}%")
    print(f"  Deal Net / PF     : {a.total_net_pnl:+.2f} | PF: {a.profit_factor:.2f} | Max Bal DD: {a.max_bal_dd:.2f} ({a.max_bal_dd_pct:.2f}%)")
    print(f"  Max Loss Streak   : {a.max_loss_streak} closed deals")
    print(f"  Bootstrap (5k)    : DD95% = {a.dd95_pct:.2f}% | DD99% = {a.dd99_pct:.2f}%")
    print(f"  Wald SPRT         : Lambda = {a.sprt_lambda:+.2f} -> {a.sprt_status}")

    print("\n  --- Tag / Strategy Attribution ---")
    for tag, st in sorted(a.tag_stats.items(), key=lambda kv: kv[1]["net"], reverse=True):
        cnt = int(st["count"])
        wr = (100.0 * st["wins"] / cnt) if cnt > 0 else 0.0
        pf = (st["gp"] / st["gl"]) if st["gl"] > 0 else 99.99
        print(f"    {tag:<16} | Deals: {cnt:>4} | Win: {wr:5.1f}% | PF: {pf:5.2f} | Net: {st['net']:+10.2f}")

    if a.weekday_pnl:
        print("\n  --- Weekday PnL ---")
        order = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        parts = [f"{wd}: {a.weekday_pnl[wd]:+.1f}" for wd in order if wd in a.weekday_pnl]
        print("    " + " | ".join(parts))

    if a.hour_pnl:
        worst_hours = sorted(a.hour_pnl.items(), key=lambda kv: kv[1])[:4]
        best_hours = sorted(a.hour_pnl.items(), key=lambda kv: kv[1], reverse=True)[:4]
        print("\n  --- Worst vs Best Server Hours ---")
        print("    Worst: " + ", ".join(f"H{h:02d}({v:+.1f})" for h, v in worst_hours))
        print("    Best : " + ", ".join(f"H{h:02d}({v:+.1f})" for h, v in best_hours))


def print_compare(new_a: ReportAudit, base_a: ReportAudit) -> None:
    print(f"\n=== COMPARISON: {new_a.path.name} (NEW) vs {base_a.path.name} (BASE) ===")
    print(f"  Net PnL Delta     : {new_a.total_net_pnl - base_a.total_net_pnl:+.2f} ({base_a.total_net_pnl:+.2f} -> {new_a.total_net_pnl:+.2f})")
    print(f"  Deal PF Delta     : {new_a.profit_factor - base_a.profit_factor:+.2f} ({base_a.profit_factor:.2f} -> {new_a.profit_factor:.2f})")
    print(f"  Bal DD% Delta     : {new_a.max_bal_dd_pct - base_a.max_bal_dd_pct:+.2f}% ({base_a.max_bal_dd_pct:.2f}% -> {new_a.max_bal_dd_pct:.2f}%)")
    print(f"  Bootstrap DD99%   : {base_a.dd99_pct:.2f}% -> {new_a.dd99_pct:.2f}%")
    print(f"  Loss Streak       : {base_a.max_loss_streak} -> {new_a.max_loss_streak}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Audit MT5 Strategy Tester .htm or _deals.csv reports")
    parser.add_argument("report", type=Path, help="Path to MT5 .htm report or _deals.csv")
    parser.add_argument("--compare", type=Path, default=None, help="Optional baseline report to compare against")
    args = parser.parse_args()

    audit = load_audit(args.report)
    print_audit(audit)
    if args.compare is not None:
        base = load_audit(args.compare)
        print_audit(base)
        print_compare(audit, base)


if __name__ == "__main__":
    main()
