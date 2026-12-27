#!/usr/bin/env python3
"""Checks that every localization key used in Sources has a Simplified Chinese translation
and that placeholders match. Usage: python3 Scripts/check_l10n.py  (exit 1 on problems)."""
import re, sys, pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
TABLE = ROOT / "Sources/NexusCore/Foundation/Strings+zhHans.swift"
LIT = r'"((?:[^"\\\n]|\\.)*)"'
USE = [re.compile(r'\bL\(\s*' + LIT), re.compile(r'LocalizedText\(\s*' + LIT), re.compile(r'\.key\(\s*' + LIT + r'\s*\)'),
       re.compile(r'LocalizedText\([^,\n]*\? ' + LIT + r' : ' + LIT)]
LP = re.compile(r'\bLP\(\s*' + LIT + r',\s*' + LIT)
PAIR = re.compile(r'^\s*' + LIT + r':\s*' + LIT + r',\s*$', re.M)
# Keys that are legitimately identical in both languages.
IDENTITY = {"%@", "%@ / %@ W", "%@ = %@", "%@ · %@%@", "%@/%@ GB", "CPU", "GPU", "GPU %@", "SSH", "NEXUS", "PID", "URL", "IPv4", "IPv6",
            "HTTP(S)", "HTTP %@", "CPU · %@", "esc", "data.status", "training, a100", "/Users/you/.ssh/id_ed25519",
            "https://service.example/health", "200, 204 (default: 200–399)", "Server Delta", "SSH agent"}

def placeholders(s):
    pos = set(re.findall(r'%(\d+)\$@', s))
    seq = len(re.findall(r'%@', s))
    return seq + len(pos)

def main():
    used = set()
    for p in (ROOT / "Sources").rglob("*.swift"):
        if p == TABLE: continue
        s = p.read_text()
        for r in USE:
            for m in r.finditer(s):
                used.update(g for g in m.groups() if g)
        for m in LP.finditer(s):
            used.update(m.groups())
    table = dict()
    dupes = []
    for k, v in PAIR.findall(TABLE.read_text()):
        if k in table: dupes.append(k)
        table[k] = v
    missing = sorted(k for k in used if k not in table and k not in IDENTITY and re.search(r'[A-Za-z]', k.replace('%@', '')))
    bad = sorted(k for k, v in table.items() if placeholders(k) != placeholders(v))
    print(f"keys used: {len(used)}  translations: {len(table)}")
    for k in dupes: print("DUPLICATE:", k)
    for k in missing: print("MISSING:", k)
    for k in bad: print("PLACEHOLDER MISMATCH:", k, "→", table[k])
    sys.exit(1 if (dupes or missing or bad) else 0)

if __name__ == "__main__":
    main()
