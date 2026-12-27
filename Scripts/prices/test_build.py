"""Offline tests of the price builder: python3 -m unittest (in this folder). All pages are made up."""

import base64
import io
import json
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from decimal import Decimal as D
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
import build
import pages

START = datetime(2027, 1, 4, 5, 0, tzinfo=timezone.utc)
SHIPPED = Path(__file__).parents[2] / "Sources/NexusCore/Prices.json"

HEAD = "| Model | Base input tokens | 5m cache writes | 1h cache writes | Cache hits and refreshes | Output tokens |\n| :-- | :-- | :-- | :-- | :-- | :-- |\n"


def claude_row(name, i, o, cached=None):
    return f"| {name} | ${i} / MTok | ${D(str(i)) * D('1.25')} / MTok | ${D(str(i)) * 2} / MTok | ${cached or D(str(i)) / 10} / MTok<sup>1</sup> | ${o} / MTok |\n"


def claude_page(rows, more=""):
    return "# Pricing\n\n## Model pricing\n\nAll models:\n\n" + HEAD + "".join(rows) + "\n* **MTok:** Million tokens. $5 / MTok is $5 for every million tokens.\n" + more


ROWS = {"Claude Saga 1": (10, 50), "Claude Saga 2": (8, 40), "Claude Verse 1": (3, 15), "Claude Verse 2": (2, 10), "Claude Rhyme 1": (1, 5), "Claude Rhyme 2": (0.5, 2.5)}


def page(**changes):
    rows = {**ROWS, **{k.replace("_", " "): v for k, v in changes.items()}}
    return claude_page([claude_row(name, *price) for name, price in rows.items() if price])


OPENAI = """# Pricing
Prices per 1M tokens. Requests with up to 272,000 input tokens, including cached input, use Short rates.

## Text tokens
### Standard
| Model | Short context | | | Long context | | |
| --- | --- | --- | --- | --- | --- | --- |
| Model | Input | Cached input | Output | Input | Cached input | Output |
| `gpt-9-sol` | $2.00 | $0.10 | $10.00 | $4.00 | $0.20 | $15.00 |
| gpt-9-luna | $0.10 | $0.01 | $0.50 | - | - | - |

### Batch
| Model | Short context Input | Short context Cached input | Short context Output | Long context Input | Long context Cached input | Long context Output |
| --- | --- | --- | --- | --- | --- | --- |
| gpt-9-sol | $1.00 | $0.05 | $5.00 | $2.00 | $0.10 | $7.50 |

Fast

| Model | Input | Cached input | Output |
| --- | --- | --- | --- |
| gpt-9-sol | $4.00 | $0.20 | $20.00 |
| gpt-9-luna | $0.25 | $0.02 | $1.00 |

## Audio tokens
| Model | Input | Output |
| --- | --- | --- |
| gpt-9-sol | $32.00 | $64.00 |
"""

GOOGLE = """# Gemini Developer API pricing

## Gemini 9 Pro
*`gemini-9-pro-preview`*

### Standard
| | Free Tier | Paid Tier, per 1M tokens in USD |
| --- | --- | --- |
| Input price | Free of charge | $2.00, prompts <= 200k tokens<br>$4.00, prompts &gt; 200k tokens |
| Output price (including thinking tokens) | Free of charge | $12.00, prompts <= 200k tokens<br>$18.00, prompts &gt; 200k tokens |
| Context caching price | Not available | $0.20, prompts <= 200k tokens<br>$0.40, prompts &gt; 200k<br>$4.50 / 1,000,000 tokens per hour (storage price) |

### Batch
| | Free Tier | Paid Tier, per 1M tokens in USD |
| --- | --- | --- |
| Input price | Not available | $1.00, prompts <= 200k tokens |
| Output price (including thinking tokens) | Not available | $6.00, prompts <= 200k tokens |

## Gemini 9 Flash
*`gemini-9-flash`*
### Standard
| | Free Tier | Paid Tier, per 1M tokens in USD |
| --- | --- | --- |
| Input price | Free of charge | $0.75 (text / image / video) through February 28, 2027<br>$1.50 (text / image / video) starting March 1, 2027<br>$3.00 (audio) |
| Output price (including thinking tokens) | Free of charge | $3.75 through February 28, 2027<br>$7.50 starting March 1, 2027 |
| Context caching price | Free of charge | $0.075 (text / image / video) through February 28, 2027<br>$0.15 (text / image / video) starting March 1, 2027 |

## Gemini 9 Voice
*`gemini-9-voice`*
| | Free Tier | Paid Tier, per 1M tokens in USD |
| --- | --- | --- |
| Input price | Free of charge | Not available |
| Output price | Free of charge | Not available |
"""


def ecb(day, **rates):
    cubes = "".join(f"<Cube currency='{c}' rate='{r}'/>" for c, r in rates.items())
    return f"""<?xml version="1.0" encoding="UTF-8"?><gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
<gesmes:subject>Reference rates</gesmes:subject><Cube><Cube time='{day}'>{cubes}</Cube></Cube></gesmes:Envelope>"""


def canada(day, **rates):
    return json.dumps({"observations": [{"d": "2026-01-01", "FXUSDCAD": {"v": "1"}}, {"d": day, **{f"FX{c}CAD": {"v": str(r)} for c, r in rates.items()}}]})


def entry(model, i, o, provider="anthropic", verified="2026-12-27", **more):
    return dict(provider=provider, model=model, displayName=model, unit="USD/MTok", source="https://example.com/p", verified=verified,
                conditions="Standard processing", standard=build.complete(provider, model, dict(input=D(str(i)), output=D(str(o)), cached=D(str(i)) / 10)), **more)


def base():
    return dict(version="base", entries=[entry("claude-" + "-".join(n.lower().split()[1:]) if int(n[-1]) >= 4 else pages.claude_id(n), *p) for n, p in ROWS.items()], exchange=[])


def lists(**prices):
    return json.dumps({k.replace("_", "-"): dict(input_cost_per_token=i / 1e6, output_cost_per_token=o / 1e6, cache_read_input_token_cost=i / 1e7) for k, (i, o) in prices.items()})


class Run:
    """A series of daily builds, each on top of the last one."""

    def __init__(self, start=None):
        self.base, self.last, self.held, self.day = start or base(), None, {}, 0

    def __call__(self, text, day=None, **documents):
        self.day = self.day if day is None else day
        now = START + timedelta(days=self.day)
        self.last, self.held, self.notes, self.unreadable = build.build(self.base, self.last, {"anthropic": text, **documents}, self.held, now)
        self.day += 1
        return self

    def __getitem__(self, name):
        return next(e for e in self.last["entries"] if e["model"] == (pages.claude_id(name) if " " in name else name))

    def price(self, name):
        return tuple(float(self[name]["standard"][k]) for k in ("input", "output"))


SAGA = pages.claude_id("Claude Saga 1")


class Pages(unittest.TestCase):
    def test_claude(self):
        text = claude_page(
            [claude_row("Claude Saga 5.2 ([limited availability](https://example.com/a))", 8, 40, "0.20"), claude_row("Claude Opus 4", 15, 75),
             claude_row("Claude Haiku 3.5 ([retired, except (elsewhere) and there](https://example.com))", "0.80", 4), claude_row("Claude Verse 5.5 (for prompts up to 100,000 tokens)", "0.10", "0.50"),
             claude_row("Claude Verse 5.5 (for prompts over 100,000 tokens)", "0.50", "2.50")],
            """
### Prompt caching
| Model | Cache hit multiplier | Cache hit price per million tokens |
| --- | --- | --- |
| Claude Saga 5.2 | 0.025x | $0.20 USD |
### Data residency pricing
For Claude 4.6 and later models, specifying US-only inference through the `inference_geo` parameter incurs a 1.1x multiplier on all token pricing categories.
### Fast mode pricing
| Model | Input | Output |
| --- | --- | --- |
| Claude Saga 5.2 | $16 USD / MTok | $80 USD / MTok |
| Claude Opus 4 | $45 USD / MTok | $150 USD / MTok |
### Batch processing
| Model | Batch input | Batch output |
| --- | --- | --- |
| Claude Verse 5.5 (for prompts up to 100,000 tokens) | $0.05 / MTok | $0.25 / MTok |
| Claude Verse 5.5 (for prompts over 100,000 tokens) | $0.25 / MTok | $1.25 / MTok |
#### Web search tool
On the Claude API, web search costs **$10 USD per 1,000 searches**, plus tokens.
""")
        found = pages.claude(text).models
        self.assertEqual(sorted(found), ["claude-3-5-haiku", "claude-opus-4", "claude-saga-5-2", "claude-verse-5-5"])
        saga = found["claude-saga-5-2"]
        self.assertEqual(saga.rates, dict(input=8, output=40, cached=D("0.20"), shortWrite=10, longWrite=16))
        self.assertEqual((saga.modes, saga.calls), ({"fast": {"factor": 2}, "us": {"factor": D("1.1")}}, {"webSearch": D("0.01")}))
        # Input three times as dear, output twice: no single factor says that.
        self.assertEqual(found["claude-opus-4"].modes["fast"]["rates"]["output"], 150)
        self.assertEqual(found["claude-opus-4"].modes["fast"]["rates"]["cached"], D("4.5"))
        self.assertNotIn("us", found["claude-opus-4"].modes)
        verse = found["claude-verse-5-5"]
        self.assertEqual((verse.over, verse.long["input"], verse.modes["batch"]), (100_000, D("0.50"), {"factor": D("0.5")}))

    def test_a_changed_claude_page_is_refused(self):
        good = page()
        for old, new in [("Base input tokens", "Input"), ("/ MTok |", "/ kTok |"), ("1h cache writes", "5m cache writes"), ("$3 / MTok", "from $3 / MTok"),
                         ("$3 / MTok", "€3 / MTok"), ("| Claude Verse 1 ", "| Claude Verse 2 "), ("| Claude Verse 1 |", "| Claude Verse 1 | new |"),
                         ("## Model pricing", "## Prices\n" + HEAD + "\n## Model pricing"), (HEAD, "<table><tr><td>")]:
            self.assertNotEqual(good.replace(old, new), good)
            with self.assertRaises(pages.Unreadable, msg=new):
                pages.claude(good.replace(old, new))
        with self.assertRaises(pages.Unreadable):
            pages.claude(claude_page([claude_row("Claude Saga 1 (for prompts up to 100,000 tokens)", 1, 5)]))

    def test_openai(self):
        found = pages.openai(OPENAI).models
        self.assertEqual(sorted(found), ["gpt-9-luna", "gpt-9-sol"])
        sol = found["gpt-9-sol"]
        self.assertEqual((sol.rates, sol.over, sol.long), (dict(input=2, cached=D("0.1"), output=10), 272_000, dict(input=4, cached=D("0.2"), output=15)))
        self.assertEqual(sol.modes, {"batch": {"factor": D("0.5")}, "fast": {"factor": 2}})
        self.assertEqual((found["gpt-9-luna"].over, found["gpt-9-luna"].modes["fast"]["rates"]["output"]), (None, 1))
        for old, new in [("per 1M tokens", ""), ("up to 272,000 input tokens", "short prompts"), ("### Standard", "### Prices"), ("Model | Input | Cached input | Output | Input", "Model | A | B | C | D"),
                         ("$10.00 |", "ten dollars |"), ("| gpt-9-luna | $0.10 | $0.01 | $0.50", "| gpt-9-sol | $0.10 | $0.01 | $0.50")]:
            self.assertNotEqual(OPENAI.replace(old, new), OPENAI)
            with self.assertRaises(pages.Unreadable, msg=new):
                pages.openai(OPENAI.replace(old, new))

    def test_google(self):
        found = pages.google(GOOGLE).models
        self.assertEqual(sorted(found), ["gemini-9-flash", "gemini-9-pro-preview"])
        pro, flash = found["gemini-9-pro-preview"], found["gemini-9-flash"]
        self.assertEqual((pro.rates, pro.over, pro.long, pro.next), (dict(input=2, output=12, cached=D("0.2")), 200_000, dict(input=4, output=18, cached=D("0.4")), ()))
        self.assertEqual((flash.rates, flash.over), (dict(input=D("0.75"), output=D("3.75"), cached=D("0.075")), None))
        self.assertEqual(flash.next, ("2027-03-01", dict(input=D("1.5"), output=D("7.5"), cached=D("0.15"))))
        for old, new in [("per 1M tokens in USD", "in USD"), ("$1.50 (text / image / video) starting March 1", "$1.50 (text / image / video) starting April 1"), ("## Gemini", "## Models")]:
            with self.assertRaises(pages.Unreadable, msg=new):
                pages.google(GOOGLE.replace(old, new) if new != "## Models" else GOOGLE.replace("`gemini", "`other"))


class Changes(unittest.TestCase):
    def test_what_stays_the_same_is_only_dated(self):
        run = Run()(page())
        self.assertEqual({e["verified"] for e in run.last["entries"]}, {"2027-01-04"})
        self.assertEqual([{**e, "verified": 0} for e in run.last["entries"]], [{**e, "verified": 0} for e in run.base["entries"]])
        self.assertEqual((run.held, run.last["version"], run.last["serial"]), ({}, "2027.01.04-standard", int(START.timestamp())))

    def test_a_confirmed_change_counts_from_the_day_it_was_seen(self):
        run = Run()(page())
        run(page(Claude_Saga_1=(12, 60)), litellm=lists(**{SAGA.replace("-", "_"): (12, 60)}))
        self.assertEqual((run.price("Claude Saga 1"), run["Claude Saga 1"]["effective"]), ((12, 60), "2027-01-05"))
        self.assertEqual([(p["until"], p["standard"]["input"]) for p in run["Claude Saga 1"]["past"]], [("2027-01-05", 10)])
        run(page(Claude_Saga_1=(14, 70)), litellm=lists(**{SAGA.replace("-", "_"): (14, 70)}))
        self.assertEqual([(p.get("from"), p["until"]) for p in run["Claude Saga 1"]["past"]], [(None, "2027-01-05"), ("2027-01-05", "2027-01-06")])

    def test_an_unconfirmed_change_waits(self):
        run, new = Run(), page(Claude_Saga_1=(12, 60))
        for day in range(3):
            run(new)
            self.assertEqual((run.price("Claude Saga 1"), run["Claude Saga 1"]["verified"]), ((10, 50), "2026-12-27"), day)
        self.assertEqual((run(new).price("Claude Saga 1"), run["Claude Saga 1"]["effective"], run.held), ((12, 60), "2027-01-04", {}))
        # One that goes back and forth starts to wait again.
        run = Run()(new)(page())(new)(new)(new)
        self.assertEqual((run.price("Claude Saga 1"), run.held["anthropic:" + SAGA]["since"]), ((10, 50), "2027-01-06"))

    def test_a_jump_needs_somebody_else(self):
        run = Run()
        for _ in range(9):
            run(page(Claude_Saga_1=(100, 500)))
        self.assertEqual(run.price("Claude Saga 1"), (10, 50))
        run(page(Claude_Saga_1=(100, 500)), **{"models.dev": json.dumps({"anthropic": {"models": {SAGA: {"cost": {"input": 100, "output": 500, "cache_read": 10}}}}})})
        self.assertEqual(run.price("Claude Saga 1"), (100, 500))

    def test_impossible_prices_are_left_out(self):
        for price in [(0, 0), (0, 50), (10, 0), (50, 10), (10, 50, 20)]:
            run = Run()
            for _ in range(5):
                run(page(Claude_Saga_1=price), litellm=lists(**{SAGA.replace("-", "_"): price[:2]}))
            self.assertEqual(run.price("Claude Saga 1"), (10, 50), price)
            self.assertEqual(run.price("Claude Verse 1"), (3, 15))

    def test_many_changes_at_once_are_a_page_read_wrongly(self):
        shifted = page(**{name.replace(" ", "_"): (i * 2, o * 2) for name, (i, o) in ROWS.items()})
        run = Run()
        for _ in range(9):
            run(shifted, google=GOOGLE)
        self.assertEqual((run.unreadable.count("anthropic"), run.last["entries"][: len(ROWS)]), (1, run.base["entries"]))

    def test_models_that_are_no_longer_listed_stay(self):
        run = Run()(page())(page(Claude_Saga_1=None))
        self.assertEqual((run.price("Claude Saga 1"), run["Claude Saga 1"]["verified"], run["Claude Saga 2"]["verified"]), ((10, 50), "2027-01-04", "2027-01-05"))
        run(page(**{name.replace(" ", "_"): None for name in list(ROWS)[:4]}), google=GOOGLE)
        self.assertIn("anthropic", run.unreadable)
        self.assertEqual({e["verified"] for e in run.last["entries"] if e["provider"] == "anthropic"}, {"2027-01-04", "2027-01-05"})

    def test_new_models(self):
        run = Run()(page(Claude_Epic_1=(6, 30)))
        self.assertEqual((run.price("Claude Epic 1"), "effective" in run["Claude Epic 1"], run["Claude Epic 1"]["displayName"]), ((6, 30), False, "Claude Epic 1"))
        # Another list knows it, and says something else: nobody is right yet.
        run, other = Run(), lists(claude_1_epic=(5, 25))
        for _ in range(3):
            run(page(Claude_Epic_1=(6, 30)), litellm=other)
            self.assertNotIn("claude-1-epic", [e["model"] for e in run.last["entries"]])
        self.assertEqual(run(page(Claude_Epic_1=(6, 30)), litellm=other).price("Claude Epic 1"), (6, 30))

    def test_what_is_only_told_elsewhere_survives(self):
        start = base()
        start["entries"][0].update(modes={"fast": {"factor": D(3)}, "x": {"rates": start["entries"][0]["standard"]}}, calls={"webSearch": D("0.01")}, conditions="Told elsewhere")
        run = Run(start)(page(Claude_Saga_1=(12, 60)), litellm=lists(**{SAGA.replace("-", "_"): (12, 60)}))
        now = run["Claude Saga 1"]
        self.assertEqual((now["modes"], now["calls"], now["conditions"]), ({"fast": {"factor": 3}}, {"webSearch": D("0.01")}, "Told elsewhere"))
        self.assertEqual(set(now["past"][0]["modes"]), {"fast", "x"})

    def test_an_announced_price(self):
        run = Run()(page(), google=GOOGLE, openai=OPENAI)
        flash = run["gemini-9-flash"]
        self.assertEqual((flash["standard"]["input"], flash["effective"], flash["past"][0]["until"], flash["past"][0]["standard"]["input"]), (D("1.5"), "2027-03-01", "2027-03-01", D("0.75")))
        self.assertEqual((run["gemini-9-pro-preview"]["threshold"], run["gpt-9-sol"]["modes"]["fast"], run["gpt-9-sol"]["standard"]["longWrite"]), (200_000, {"factor": 2}, 5))
        before = json.dumps(run["gemini-9-flash"], default=str)
        self.assertEqual(json.dumps({**run(page(), google=GOOGLE)["gemini-9-flash"], "verified": "2027-01-04"}, default=str), before)
        gone = GOOGLE.replace(" through February 28, 2027", "")
        for later in ("$1.50 (text / image / video) starting March 1, 2027<br>", "<br>$7.50 starting March 1, 2027", "<br>$0.15 (text / image / video) starting March 1, 2027"):
            gone = gone.replace(later, "")
        flash = run(page(), google=gone)["gemini-9-flash"]
        self.assertEqual((flash["standard"]["input"], flash["past"], "effective" in flash), (D("0.75"), [], False))

    def test_sources_fail_one_by_one(self):
        run = Run()("<html>Access denied</html>", google=GOOGLE, litellm="{", ecb="<a>", **{"bank-of-canada": "[]"})
        self.assertEqual((run.last["entries"][:6], run["gemini-9-pro-preview"]["standard"]["input"]), (run.base["entries"], 2))
        self.assertEqual(sorted(run.unreadable), ["anthropic", "bank-of-canada", "ecb", "litellm", "models.dev", "openai"])
        with self.assertRaises(SystemExit):
            Run()("nothing")
        # Rows of a kind nobody has seen yet do not stop the others.
        run = Run()(page().replace("| Claude Verse 1 ", "| Claude for Teams "))
        self.assertEqual((run.unreadable.count("anthropic"), "a model name of a new kind" in str(run.notes), run["Claude Saga 1"]["verified"]), (0, True, "2027-01-04"))

    def test_a_correction_in_the_shipped_table_wins(self):
        run = Run()(page())
        run.base = dict(run.base, entries=[entry(SAGA, 9, 45, verified="2027-01-06")])
        self.assertEqual(run("", google=GOOGLE).price("Claude Saga 1"), (9, 45))
        run.base["entries"][0]["verified"] = "2026-12-30"
        run = Run()(page())
        self.assertEqual(run.price("Claude Saga 1"), (10, 50))


class Exchange(unittest.TestCase):
    ECB = ecb("2027-01-04", USD="1.0700", CNY="7.1690", JPY="173.02", TRY="55.1")
    CANADA = canada("2027-01-04", USD="1.3700", CNY="0.2045", TWD="0.0415", JPY="0.00847")

    def test_both_banks(self):
        run = Run()(page(), ecb=self.ECB, **{"bank-of-canada": self.CANADA})
        a, b = run.last["exchange"]
        self.assertEqual((a["base"], a["values"]["CNY"], b["base"]), ("CAD", D("0.2045"), "EUR"))
        self.assertAlmostEqual(float(build.dollars(b, "CNY")), 1.07 / 7.169, 6)
        self.assertAlmostEqual(float(build.dollars(a, "TWD")), 0.0415 / 1.37, 9)
        self.assertEqual(len(run(page(), ecb=self.ECB).last["exchange"]), 2)

    def test_doubtful_rates_are_left_out(self):
        def currencies(*texts, before=()):
            run = Run(dict(base(), exchange=list(before)))(page(), **dict(zip(("ecb", "bank-of-canada"), texts)))
            return {t["base"]: set(t["values"]) for t in run.last["exchange"] if t not in before}

        self.assertEqual(currencies(self.ECB, canada("2027-01-04", USD="1.37", CNY="0.23", JPY="0.00847")), {"EUR": {"USD", "JPY", "TRY"}, "CAD": {"USD", "JPY"}})
        known = dict(date="2026-12-31", base="EUR", source="https://example.com", values={"USD": 1 / D("1.07"), "JPY": 1 / D(100), "CNY": 1 / D("7.17")})
        self.assertEqual(currencies(self.ECB, before=[known]), {"EUR": {"USD", "CNY", "TRY"}})
        for old in (ecb("2026-12-01", USD=1, CNY=7), ecb("2027-02-01", USD=1, CNY=7), ecb("2027-01-04", CNY=7), ecb("2027-01-04", USD=0, CNY=7)):
            self.assertEqual(currencies(old), {})

    def test_old_days_are_thinned_out(self):
        days = [(START.date() - timedelta(days=n)).isoformat() for n in range(500, 0, -1)]
        tables = [dict(date=d, base="EUR", source="https://example.com", values={"USD": D(1), "CNY": D("0.14")}) for d in days]
        kept = [t["date"] for t in Run(dict(base(), exchange=tables))(page()).last["exchange"]]
        self.assertEqual(kept, sorted(kept))
        self.assertEqual(kept[-400:], days[-400:])
        self.assertLessEqual(len(kept), 405)


class Results(unittest.TestCase):
    def test_the_shipped_table_is_a_valid_start(self):
        shipped = build.load(SHIPPED.read_text())
        self.assertEqual(build.load(build.text(shipped)), shipped)
        # A page with the prices it holds changes nothing but the day they were checked.
        rows = []
        for e in shipped["entries"]:
            if e["provider"] == "anthropic":
                now = build.period(e, "2027-01-04")
                for part, note in (("standard", "up to"), ("extended", "over")) if "extended" in now else (("standard", None),):
                    price = now[part]
                    name = e["displayName"] + (f" (for prompts {note} {now['threshold']:,} tokens)" if note else "")
                    rows.append(f"| {name} | " + " | ".join(f"${price[k]} / MTok" for k in ("input", "shortWrite", "longWrite", "cached", "output")) + " |\n")
        run = Run(shipped)(claude_page(rows))
        self.assertGreater(len(rows), 20)
        self.assertEqual({e["verified"] for e in run.last["entries"] if e["provider"] == "anthropic"}, {"2027-01-04"})
        self.assertEqual([{**e, "verified": 0} for e in run.last["entries"]], [{**e, "verified": 0} for e in shipped["entries"]])

    def test_broken_tables_are_refused(self):
        for change in (dict(entries=[]), dict(entries=base()["entries"] * 2), dict(version=""), dict(exchange=[dict(date="2027-01-04", base="EUR", source="http://x", values={"USD": D(1)})])):
            with self.assertRaises(AssertionError, msg=change):
                build.check({**base(), **change})
        for change in (dict(unit="USD/kTok"), dict(threshold=5), dict(verified=""), dict(source="x"), dict(modes={"fast": {"factor": D(0)}})):
            with self.assertRaises((AssertionError, ValueError), msg=change):
                build.check(dict(base(), entries=[{**entry("m-1", 1, 5), **change}]))

    def test_numbers_are_written_in_full(self):
        self.assertEqual(build.text({"a": D("0.0000012"), "b": D("1E+2"), "c": [D("0.10"), True, None, 7]}), '{\n"a": 0.0000012,\n"b": 100,\n"c": [\n0.1,\ntrue,\nnull,\n7\n]\n}\n')

    def test_a_download_keeps_to_its_host(self):
        def answer(url):
            reply = io.BytesIO(b"text")
            reply.url = url
            return mock.patch("urllib.request.urlopen", return_value=reply)

        with answer("https://models.dev/api.json"):
            self.assertEqual(build.fetch("https://models.dev/api.json"), "text")
        for elsewhere in ("https://example.com/api.json", "http://models.dev/api.json"):
            with answer(elsewhere), self.assertRaises(OSError):
                build.fetch("https://models.dev/api.json")

    def test_the_command_signs_what_it_builds(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            key, documents, first, second = folder / "key.pem", folder / "pages", folder / "first", folder / "second"
            documents.mkdir()
            (documents / "anthropic").write_text(page())
            (folder / "base.json").write_text(build.text(base()))
            subprocess.run(["openssl", "genpkey", "-algorithm", "ed25519", "-out", key], check=True, capture_output=True)

            def command(out, *more):
                return subprocess.run([sys.executable, "-B", build.__file__, "--base", folder / "base.json", "--pages", documents, "--out", out, "--key", key, *more], capture_output=True, text=True)

            done = command(first)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertIn("Not read: ", done.stdout)
            package = json.loads((first / "package.json").read_text())
            payload, signature = base64.b64decode(package["payload"]), base64.b64decode(package["signature"])
            self.assertEqual((package["format"], payload, len(signature), len(build.public_key(key))), (1, (first / "prices.json").read_bytes(), 64, 32))

            def verified(data):
                (folder / "data").write_bytes(data)
                (folder / "signature").write_bytes(signature)
                return subprocess.run(["openssl", "pkeyutl", "-verify", "-rawin", "-inkey", key, "-in", folder / "data", "-sigfile", folder / "signature"], capture_output=True).returncode == 0

            self.assertTrue(verified(payload))
            self.assertFalse(verified(payload.replace(b'"input": 10', b'"input": 11')))
            # On top of the last one; a damaged last one is ignored.
            self.assertEqual(command(second, "--last", first).returncode, 0)
            serial = [json.loads((f / "prices.json").read_text())["serial"] for f in (first, second)]
            self.assertLess(*serial)
            (first / "prices.json").write_text("{}")
            done = command(second, "--last", first)
            self.assertEqual((done.returncode, "was ignored" in done.stderr), (0, True))
            (documents / "anthropic").unlink()
            self.assertNotEqual(command(folder / "third").returncode, 0)
            self.assertFalse((folder / "third").exists())


if __name__ == "__main__":
    unittest.main()
