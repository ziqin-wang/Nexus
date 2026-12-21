# Network

The Network module answers three questions about this Mac's connection: **what it is like now,
how good it has been, and what happened.** It is a personal tool, not a monitoring platform.

## What it shows

| Where | What |
|---|---|
| Network page | A one-line verdict, the last 24 hours as a strip, and the chain This Mac → Wi-Fi/wired → router → DNS → internet. One chart (latency, Wi-Fi signal or traffic over 1 h, 24 h or 7 days) with changes and problems marked. “What happened”: outages, internet not answering, slow internet, slow router, weak Wi-Fi, grouped by day. One inspector for whatever is selected. |
| Dashboard card | The same verdict, the 24-hour strip and the latest problem (opens the page with it selected). |
| Menu bar | `NET 18 ms`, `NET ✓` or `NET ✕`; the panel row shows the verdict. |
| Sidebar | A “!” on Network while there is a problem now. |

Verdict, in order: asleep or waiting · not connected · internet not answering · internet slow ·
router slow · Wi-Fi weak · good (or “connected” while quality checks are off). Thresholds are
fixed: router good ≤ 20 ms, fair ≤ 60; internet good ≤ 60 ms, fair ≤ 150; unanswered good < 5 %,
fair < 20 %. A problem is recorded when it lasts: outage ≥ 10 s in all, slow ≥ 3 minutes, weak
signal (< −70 dBm) ≥ 5 minutes. Switching networks, sleep and a router that never answers echoes
are not problems.

What is not measured is not judged: with checks off the verdict is a neutral “connected” and the
summaries say speed was not measured; a lane is graded only after 3 rounds on the current network;
through a tunnel, handshakes under 3 ms are answered by tunnel software on this Mac and are neither
graded nor recorded.

## What it reads, sends and keeps

- **Reads** (always, while the module is on): what macOS reports — path status, interfaces,
  addresses, router and its hardware address, DNS servers, Wi-Fi signal/noise/rate/channel, tunnel
  interfaces, per-interface byte counters. No Wi-Fi name (no Location permission), no proxy
  settings, no other apps' connections.
- **Sends** only when the user turns on quality checks and confirms 1–3 targets: one ICMP echo to
  the router (skipped through a tunnel) and one TCP handshake per target, closed at once, every
  10 s (30 s on metered networks, Low Data Mode or Low Power Mode). About 280 KB an hour with two
  targets. Code: `NetworkQuality/QualityProbes.swift`, behind its own `LiveAccessGate`.
- **Keeps** one summary per minute for 8 days in the Live workspace folder
  (`network-history/YYYY-MM-DD.jsonl`, owner-only): link type, metered/tunnel flags, offline and
  asleep seconds, check counts and medians, Wi-Fi signal, bytes. No names or addresses. About
  100 KB a day; 8 days load in ~40 ms. Cleared from Settings › Monitoring › Network.
- **Notifies** (off by default): connection dropped or internet not answering for 2 minutes, slow
  for 5 minutes; once per problem.
- Simulation mode shows a fictional network and a generated week; it reads and writes nothing.

## Code

- `NexusCore/NetworkObservation` — snapshot, change log, redaction, system and simulated sources.
- `NexusCore/NetworkQuality` — quality checks, statistics, the two probes.
- `NexusCore/NetworkHistory` — minute records, episodes, ranges, the on-disk archive, verdict.
- `NexusCore/Stores/NetworkMonitor.swift` — the module of one workspace, and notifications.
- `NexusApp/Features/Network` — page, components, developer preview (`NEXUS --network-lab`,
  `--network-lab-render <dir>` for simulated screenshots).

Retired in this version: the topology editor, custom HTTP/TCP/DNS checks with expectations and
baselines, and their dashboard and menu bar counts. Their files in existing workspaces
(`topology.json`, `probes.json`) and keychain entries are left untouched; older configuration
exports still import (those keys are ignored).

## Not yet verified on a real network

Built and tested with simulated data and automated tests only. To check on a real Mac:

1. Wired Ethernet, a VPN/tunnel, an IPv6-only network, a captive portal (a portal may answer the
   handshakes itself and read as “good”).
2. Quality checks: real latency figures, a router that ignores ICMP, host-name targets, metered
   and Low Power cadence.
3. History across days: quit and relaunch, sleep overnight, clock or time-zone change.
4. Notifications as banners, and their wording.
5. Long-run cost with the window closed (menu bar only).

The developer preview's Development › Acceptance summary produces a redacted report (counts and
durations only) for these checks.
