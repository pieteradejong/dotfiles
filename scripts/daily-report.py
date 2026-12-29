#!/usr/bin/env python3
"""daily-report.py — write the daily maintenance and work report (markdown + JSON).

The command launchd runs every morning (macos/com.pieterdejong.dailyreport.plist). The code,
with the full description of what it reads and never does, is scripts/app/daily.py.

Usage:  scripts/daily-report.py                write the report, notify, update the state
        scripts/daily-report.py --stdout       print the markdown; write nothing, keep the state
        scripts/daily-report.py --json         print the JSON; write nothing, keep the state
        scripts/daily-report.py --summary      also print the one-line summary
        options: --out DIR  --since ISO  --no-notify  -h
Exit:   0 nothing needs action · 1 something needs action · 2 incomplete or bad usage ·
        3 refused (output directory inside a git repo)
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "app"))
import daily  # after the path line above

if __name__ == "__main__":
    sys.exit(daily.main(sys.argv[1:]))
