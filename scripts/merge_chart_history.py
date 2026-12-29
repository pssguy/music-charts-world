#!/usr/bin/env python3
"""Add markets missing from a stored week, without changing any stored chart row.

A week can first be stored while a market is failing. When a later run of the
same week validates that market, only its rows are added. Nothing is written
when there is nothing to add.
"""

from __future__ import annotations

import csv
import gzip
import sys
from pathlib import Path


def records(text: str) -> list[str]:
    """Split CSV text into raw records, keeping newlines inside quoted fields."""
    result, pending = [], ""
    for line in text.splitlines(keepends=True):
        pending += line
        if pending.count('"') % 2 == 0:
            result.append(pending)
            pending = ""
    if pending:
        raise ValueError("Unterminated quoted field in chart history")
    return result


def load(text: str) -> tuple[str, list[tuple[dict[str, str], str]]]:
    header, *body = records(text)
    names = next(csv.reader([header]))
    return header, [(dict(zip(names, next(csv.reader([raw])))), raw) for raw in body]


def read_text(path: Path) -> str:
    data = path.read_bytes()
    return (gzip.decompress(data) if path.suffix == ".gz" else data).decode("utf-8")


def merge(stored: Path, incoming: Path) -> list[str]:
    """Merge `incoming` into `stored`; return the codes of the added markets."""
    if stored.name != incoming.name:
        raise ValueError(f"Cannot merge {incoming.name} into {stored.name}")
    chart_header, stored_rows = load(read_text(stored / "charts.csv.gz"))
    new_chart_header, new_rows = load(read_text(incoming / "charts.csv.gz"))
    market_header, stored_markets = load(read_text(stored / "markets.csv"))
    new_market_header, new_markets = load(read_text(incoming / "markets.csv"))
    if chart_header != new_chart_header or market_header != new_market_header:
        raise ValueError("Stored and incoming history columns differ")

    present = {row["country_code"] for row, _ in stored_rows}
    passed = {row["country_code"]: raw for row, raw in new_markets if row["status"] == "success"}
    added = sorted({row["country_code"] for row, _ in new_rows} & passed.keys() - present)
    if not added:
        return []

    charts = [raw for _, raw in stored_rows] + [raw for row, raw in new_rows if row["country_code"] in added]
    known = {row["country_code"] for row, _ in stored_markets}
    markets = [passed[row["country_code"]] if row["country_code"] in added else raw for row, raw in stored_markets]
    markets += [passed[code] for code in added if code not in known]
    (stored / "charts.csv.gz").write_bytes(
        gzip.compress((chart_header + "".join(charts)).encode("utf-8"), mtime=0))
    (stored / "markets.csv").write_bytes((market_header + "".join(markets)).encode("utf-8"))
    return added


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: merge_chart_history.py STORED_WEEK_DIR INCOMING_WEEK_DIR")
    print("Markets added: " + (", ".join(merge(Path(sys.argv[1]), Path(sys.argv[2]))) or "none"))
