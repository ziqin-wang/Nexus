"""Builds the public price package: official pages in, one signed table out.

    python3 build.py --base ../../Sources/NexusCore/Prices.json --last published --out out --fetch
    python3 build.py --base ../../Sources/NexusCore/Prices.json --pages folder --out out

Meant for a server. It never runs on a user's Mac and knows nothing about anybody's usage: it reads
public pages, always all of them, and writes one table with every model. `README.md` says how to
switch it on.

What is already known is only replaced by something better proven. A page that cannot be read, a
price that jumps, one that another source contradicts: each keeps the last good price and is named
in the report.
"""

import argparse
import base64
import json
import re
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path

sys.dont_write_bytecode = True  # leaves nothing behind in the repository
import pages

PAGES = {
    "anthropic": ("https://platform.claude.com/docs/en/about-claude/pricing.md", pages.claude),
    "openai": ("https://developers.openai.com/api/docs/pricing.md", pages.openai),
    "google": ("https://ai.google.dev/gemini-api/docs/pricing.md.txt", pages.google),
}
#: Kept by others. They confirm or contradict an official page, they never replace it.
LISTS = {
    "litellm": ("https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json", pages.litellm),
    "models.dev": ("https://models.dev/api.json", pages.models_dev),
}
RATES = {
    "ecb": ("https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml", pages.ecb),
    "bank-of-canada": ("https://www.bankofcanada.ca/valet/observations/group/FX_RATES_DAILY/json?recent=5", pages.bank_of_canada),
}
#: The currencies the app offers.
CURRENCIES = ("CNY", "USD", "TRY", "EUR", "GBP", "JPY", "HKD", "TWD", "KRW", "SGD")
#: Days an official price has to stay the same before it counts without anybody confirming it.
PATIENCE = 3
#: A price that moves by this factor is a slip until somebody confirms it.
JUMP = 10


# Prices


def complete(provider, model, rates):
    """Fills in what a page leaves out, by the same rules as `Rates.completed` in the app."""
    version = tuple(int(n) for n in re.findall(r"\d+", model)[:2])
    usual = (1, 1) if provider == "google" or (provider == "openai" and version < (5, 6)) else (
        Decimal("1.25"), Decimal(2) if provider == "anthropic" else Decimal("2.5"))
    r = rates["input"]
    return dict(input=r, output=rates["output"], cached=rates.get("cached", r),
                shortWrite=rates.get("shortWrite", rates.get("write", r * usual[0])), longWrite=rates.get("longWrite", r * usual[1]))


def slip(rates, long):
    """Why these figures cannot be right, or nothing."""
    if min(rates["input"], rates["output"]) <= 0 or rates["input"] > 1_000 or rates["output"] > 5_000:
        return "a price of zero or far outside of anything known"
    if rates["cached"] > rates["input"] or rates["output"] < rates["input"]:
        return "cached input dearer than input, or output cheaper"
    if not all(rates["input"] <= rates[k] <= rates["input"] * 4 for k in ("shortWrite", "longWrite")):
        return "an unlikely price for writing the cache"
    if long and any(long[k] < rates[k] for k in rates):
        return "long prompts cheaper than short ones"


def period(entry, day):
    """The price that applies on a day: one that ends later, or the last one."""
    for p in sorted(entry.get("past", []), key=lambda p: p["until"]):
        if day < p["until"]:
            return p
    return entry


def is_same(price, rates, over, long):
    return price["standard"] == rates and price.get("threshold") == over and price.get("extended") == long


def cut(price, day):
    """The same price as one that ended on a day."""
    begin = price.get("effective") or price.get("from")
    out = {"from": begin} if begin else {}
    out.update(until=day, standard=price["standard"])
    out.update({k: price[k] for k in ("threshold", "extended", "modes") if price.get(k)})
    return out


def update(entries, provider, page, lists, held, today, notes):
    """Takes over what a page says. Returns False when the page as a whole is not to be believed."""
    known = {e["model"]: e for e in entries if e["provider"] == provider}
    newest = max((e["verified"] for e in known.values()), default="")
    expected = [m for m, e in known.items() if e["verified"] == newest]
    if 2 * sum(m in page.models for m in expected) < len(expected):
        notes.append(f"{provider}: most models known so far are missing on the page. Nothing was taken from it.")
        return False
    waiting, accepted = [], []
    for model, found in page.models.items():
        key, old = f"{provider}:{model}", known.get(model)
        rates = complete(provider, model, found.rates)
        long = complete(provider, model, found.long) if found.long else None
        if why := slip(rates, long):
            notes.append(f"{key}: {why}. Left out.")
            continue
        now = period(old, today) if old else None
        if now and is_same(now, rates, found.over, long):
            old["verified"] = today
            held.pop(key, None)
        else:
            price = [str(rates[k].normalize()) for k in ("input", "output", "cached")]
            if held.get(key, {}).get("price") != price:
                held[key] = dict(since=today, price=price)
            since = held[key]["since"]
            others = [l[model] for l in lists.values() if model in l]
            agreed = any(o[:2] == (rates["input"], rates["output"]) and o[2] in (None, rates["cached"]) for o in others)
            waited = (day(today) - day(since)).days >= PATIENCE
            steps = [max(a / b, b / a) for a, b in ((rates[k], now["standard"][k]) for k in ("input", "output"))] if now else [1]
            if not (agreed or (waited and max(steps) < JUMP) or (not now and not others)):
                waiting.append(f"{key}: {' / '.join(price)} instead of "
                               + (" / ".join(str(now["standard"][k].normalize()) for k in ("input", "output", "cached")) if now else "nothing")
                               + f", first seen {since}. Waiting" + (", another list says otherwise." if others else "."))
                continue
            accepted.append((model, found, rates, long, old, now, since, agreed))
            continue
        extras(old, found, rates, today, notes)
    unproven = [a for a in accepted if a[4] and not a[7]] + waiting
    if len(unproven) > max(3, len(page.models) // 3):
        # Prices do not all change on one day. A page that is read wrongly looks exactly like this.
        notes.append(f"{provider}: {len(unproven)} prices seem to have changed at once. Nothing was taken from it.")
        return False
    notes += waiting
    for model, found, rates, long, old, now, since, _ in accepted:
        entry = dict(provider=provider, model=model, displayName=found.name if not old else old["displayName"], unit="USD/MTok",
                     source=PAGES[provider][0].removesuffix(".txt").removesuffix(".md"), verified=today)
        if old:
            entry["effective"] = since
        entry.update(conditions=old["conditions"] if old else "Standard processing", standard=rates)
        if long:
            entry.update(threshold=found.over, extended=long)
        for k in ("modes", "calls", "aliases"):
            if old and old.get(k):
                # A factor still applies to the new price; rates of their own do not.
                kept = {n: v for n, v in old[k].items() if "rates" not in v} if k == "modes" else old[k]
                entry.update({k: kept} if kept else {})
        if old:
            if any(p["until"] > today for p in old.get("past", [])):
                notes.append(f"{provider}:{model}: an announced change was replaced by the new price. Please check it.")
            entry["past"] = [p for p in old.get("past", []) if p["until"] <= since] + [cut(now, since)]
            entries.remove(old)
        entries.append(entry)
        extras(entry, found, rates, today, notes)
        held.pop(f"{provider}:{model}", None)
        notes.append(f"{provider}:{model}: {'new price since ' + since if old else 'new model'}, "
                     f"{rates['input'].normalize():f} / {rates['output'].normalize():f}.")
    return True


def extras(entry, found, rates, today, notes):
    """Service levels, calls and an announced price, where the page states them."""
    now = period(entry, today)
    if now is entry and found.modes:
        modes = {k: m if "factor" in m else {"rates": complete(entry["provider"], entry["model"], m["rates"])} for k, m in found.modes.items()}
        entry["modes"] = {**entry.get("modes", {}), **modes}
    if found.calls:
        entry["calls"] = {**entry.get("calls", {}), **found.calls}
    if found.next and found.next[0] > today and not found.long:
        begins, later = found.next[0], complete(entry["provider"], entry["model"], found.next[1])
        if entry["standard"] == later or slip(later, None):
            return
        if max(max(later[k] / rates[k], rates[k] / later[k]) for k in ("input", "output")) >= JUMP:
            notes.append(f"{entry['provider']}:{entry['model']}: an unlikely price is announced for {begins}. Left out.")
            return
        entry["past"] = [p for p in entry.get("past", []) if p["until"] <= today] + [cut({**now, "standard": rates}, begins)]
        entry.update(standard=later, effective=begins)
        notes.append(f"{entry['provider']}:{entry['model']}: new price announced for {begins}.")
    elif found.next == () and now is not entry:
        for k in ("threshold", "extended", "modes", "effective"):
            entry.pop(k, None)
        entry.update({k: now[k] for k in ("standard", "threshold", "extended", "modes") if k in now})
        entry.update({"effective": now["from"]} if "from" in now else {})
        entry["past"] = [p for p in entry["past"] if p["until"] <= today]
        notes.append(f"{entry['provider']}:{entry['model']}: the announced price was withdrawn.")


# Exchange rates


def dollars(table, currency):
    """What one unit is worth in dollars, by one table."""
    value = {**table["values"], table["base"]: Decimal(1)}
    return value[currency] / value["USD"] if currency in value and "USD" in value else None


def exchange(tables, found, today, notes):
    """Adds the rates of a day. A currency two banks disagree about, or that jumps, is left out."""
    fresh = []
    known = {c: next((d for t in sorted(tables, key=lambda t: t["date"], reverse=True) if (d := dollars(t, c))), None) for c in CURRENCIES}
    for name, table in found.items():
        if not (day(today) - timedelta(days=10) <= day(table["date"]) <= day(today) + timedelta(days=1)):
            notes.append(f"{name}: rates of {table['date']} are not of today. Left out.")
            continue
        kept = {}
        for currency in (c for c in CURRENCIES if c in table["values"]):
            value = dollars(table, currency)
            others = [d for t in found.values() if t is not table and (d := dollars(t, currency))]
            if (known[currency] and abs(value / known[currency] - 1) > Decimal("0.25")) or any(abs(value / o - 1) > Decimal("0.03") for o in others):
                notes.append(f"{name}: an unlikely rate for {currency}. Left out.")
            else:
                kept[currency] = table["values"][currency]
        if "USD" in kept and len(kept) > 1 and not any((t["date"], t["base"]) == (table["date"], table["base"]) for t in tables):
            fresh.append({**table, "source": RATES[name][0], "values": kept})
    old = (day(today) - timedelta(days=400)).isoformat()
    # One table a month is enough for what lies further back.
    months, kept = set(), []
    for t in sorted(tables + fresh, key=lambda t: (t["date"], t["base"]), reverse=True):
        month = (t["date"][:7], t["base"])
        if t["date"] >= old or month not in months:
            kept.append(t)
        months.add(month)
    return kept[::-1]


# The table


def day(text):
    return datetime.strptime(text, "%Y-%m-%d").date()


def check(table):
    """The rules the app applies to a table. One that breaks any of them is not published."""

    def rates(r):
        assert set(r) >= {"input", "output", "cached", "shortWrite", "longWrite"} and all(0 <= v < 1_000_000 for v in r.values()), r

    def price(p):
        rates(p["standard"])
        assert ("threshold" in p) == ("extended" in p) and p.get("threshold", 1) > 0, p
        if "extended" in p:
            rates(p["extended"])
        for m in p.get("modes", {}).values():
            assert 0 < m["factor"] <= 20 if "factor" in m else rates(m["rates"]) is None, m

    keys = [(e["provider"], e["model"]) for e in table["entries"]]
    assert keys and len(set(keys)) == len(keys) and 0 < len(table["version"]) < 80
    for e in table["entries"]:
        price(e)
        day(e["verified"])
        assert e["unit"] == "USD/MTok" and e["source"].startswith("https://") and e["conditions"] and 0 < len(e["model"]) <= 100, e
        assert "effective" not in e or day(e["effective"])
        assert all(0 <= v < 1_000 for v in e.get("calls", {}).values()), e
        for p in e.get("past", []):
            price(p)
            day(p["until"])
    for t in table.get("exchange", []):
        day(t["date"])
        assert t["source"].startswith("https://") and t["values"] and all(len(k) == 3 and 0 < v < 1_000_000 for k, v in t["values"].items()), t
    assert len(text(table).encode()) < 2_000_000
    return table


def text(table):
    """JSON with one line for each model and day, and numbers written out in full."""

    def write(x):
        if isinstance(x, dict):
            return "{" + ", ".join(f"{json.dumps(k)}: {write(v)}" for k, v in x.items()) + "}"
        if isinstance(x, (list, tuple)):
            return "[" + ", ".join(map(write, x)) + "]"
        return format(x.normalize(), "f") if isinstance(x, Decimal) else json.dumps(x, ensure_ascii=False)

    def lines(x):
        return "[\n" + ",\n".join(map(write, x)) + "\n]" if isinstance(x, list) else write(x)

    return "{\n" + ",\n".join(f"{json.dumps(k)}: {lines(v)}" for k, v in table.items()) + "\n}\n"


def load(data):
    """A table with exact numbers. Whole ones are decimals too, except where they count something."""
    table = json.loads(data, parse_float=Decimal)

    def exact(x, name=""):
        if isinstance(x, dict):
            return {k: exact(v, k) for k, v in x.items()}
        if isinstance(x, list):
            return [exact(v) for v in x]
        return Decimal(x) if isinstance(x, int) and not isinstance(x, bool) and name not in ("serial", "threshold", "over") else x

    return check(exact(table))


def build(base, last, documents, held, now):
    """Pure: tables and documents in, `(table, held, notes, unreadable)` out.

    `base` is the table shipped with the app, `last` what was published before, `documents` the text
    of each source by its name. A source that is missing or cannot be read costs only its own news.
    """
    today, notes, unreadable = now.date().isoformat(), [], []
    entries = {(e["provider"], e["model"]): e for e in (last or {}).get("entries", [])}
    for e in base["entries"]:
        # A correction in the shipped table carries a newer date.
        known = entries.get((e["provider"], e["model"]))
        if not known or e["verified"] >= known["verified"]:
            entries[e["provider"], e["model"]] = e
    entries, held = [dict(e) for e in entries.values()], {k: dict(v) for k, v in held.items()}
    known = {(t["date"], t["base"]): t for source in (base, last or {}) for t in source.get("exchange", [])}

    def read(sources):
        out = {}
        for name, (_, parse) in sources.items():
            try:
                out[name] = parse(documents[name])
            except (pages.Unreadable, KeyError, ValueError, TypeError, AttributeError, IndexError, ArithmeticError) as e:
                notes.append(f"{name}: not readable ({'not available' if name not in documents else e or type(e).__name__}).")
                unreadable.append(name)
        return out

    lists = read(LISTS)
    for provider, page in read(PAGES).items():
        notes += [f"{provider}: {note}." for note in page.notes]
        if not update(entries, provider, page, lists, held, today, notes):
            unreadable.append(provider)
    rates = exchange(list(known.values()), read(RATES), today, notes)
    if set(PAGES) <= set(unreadable):
        raise SystemExit("None of the official pages could be read. The last package stays.\n" + "\n".join(notes))
    order = {name: i for i, name in enumerate(PAGES)}
    entries.sort(key=lambda e: order.get(e["provider"], len(order)))
    table = dict(version=f"{now:%Y.%m.%d}-standard", serial=max(int(now.timestamp()), (last or {}).get("serial", 0) + 1), entries=entries, exchange=rates)
    return check(table), held, notes, unreadable


# Signing


def openssl(*args):
    return subprocess.run(["openssl", *map(str, args)], check=True, capture_output=True).stdout


def public_key(key):
    """The 32 bytes the app has to know."""
    return openssl("pkey", "-in", key, "-pubout", "-outform", "DER")[-32:]


def sign(payload, key):
    """An Ed25519 signature over the payload, checked again before it is used."""
    with tempfile.TemporaryDirectory() as folder:
        data, signature = Path(folder, "data"), Path(folder, "signature")
        data.write_bytes(payload)
        openssl("pkeyutl", "-sign", "-rawin", "-inkey", key, "-in", data, "-out", signature)
        openssl("pkeyutl", "-verify", "-rawin", "-inkey", key, "-in", data, "-sigfile", signature)
        return signature.read_bytes()


def package(payload, key):
    """The file the app downloads, as `PricePackage` reads it."""
    return json.dumps(dict(format=1, payload=base64.b64encode(payload).decode(), signature=base64.b64encode(sign(payload, key)).decode())) + "\n"


# The command


def fetch(url):
    """One public document. No cookies, no parameters of our own, no other host."""
    request = urllib.request.Request(url, headers={"User-Agent": "price-table-builder"})
    with urllib.request.urlopen(request, timeout=30) as answer:
        host = urllib.parse.urlsplit(url).hostname
        if urllib.parse.urlsplit(answer.url)[:2] != ("https", host):
            raise OSError(f"redirected away from {host}")
        data = answer.read(20_000_001)
    if len(data) > 20_000_000:
        raise OSError("too large")
    return data.decode("utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--base", required=True, type=Path, help="the table shipped with the app")
    parser.add_argument("--last", type=Path, help="folder with prices.json and held.json of the last run")
    parser.add_argument("--out", required=True, type=Path, help="folder for the results")
    parser.add_argument("--key", type=Path, help="Ed25519 private key (PEM); without it no package.json is written")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--fetch", action="store_true", help="download the documents")
    source.add_argument("--pages", type=Path, help="folder with the documents, named after their sources")
    args = parser.parse_args()

    documents = {}
    for name, (url, _) in {**PAGES, **LISTS, **RATES}.items():
        try:
            documents[name] = fetch(url) if args.fetch else (args.pages / name).read_text("utf-8")
        except (OSError, ValueError) as e:
            print(f"{name}: {e}", file=sys.stderr)
    base, last, held = load(args.base.read_text("utf-8")), None, {}
    if args.last and (args.last / "prices.json").exists():
        try:
            last = load((args.last / "prices.json").read_text("utf-8"))
            held = json.loads((args.last / "held.json").read_text("utf-8"))
        except (OSError, ValueError, AssertionError, KeyError, TypeError) as e:
            print(f"The last package is damaged and was ignored: {e!r}", file=sys.stderr)
    table, held, notes, unreadable = build(base, last, documents, held, datetime.fromtimestamp(time.time(), timezone.utc))
    payload = text(table).encode()
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "prices.json").write_bytes(payload)
    (args.out / "held.json").write_text(json.dumps(held, indent=1) + "\n")
    lines = [f"# Prices {table['version']}", "", f"{len(table['entries'])} models, {len(table['exchange'])} exchange tables."] + ["", *(f"- {n}" for n in notes)] * bool(notes)
    (args.out / "report.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))
    if args.key:
        (args.out / "package.json").write_text(package(payload, args.key))
        print("\nPublic key:", base64.b64encode(public_key(args.key)).decode())
    if unreadable:
        print("\nNot read: " + ", ".join(sorted(set(unreadable))))


if __name__ == "__main__":
    main()
