# SysPulse

A lightweight native macOS menu bar system monitor and light ops triage app built with Swift 6 and SwiftUI, designed to sit cleanly between Activity Monitor and heavy hardware telemetry suites.

## Features

- **Bilingual (`简体中文` / `English`)**: Follows macOS system language automatically (`Locale.preferredLanguages`) with instant in-app switching.
- **Low-overhead vitals**: Samples CPU usage, load averages, Mach VM memory pressure/compressed/swap, APFS free disk space, and network throughput directly via Darwin/Mach APIs without spawning child processes every second.
- **Process hierarchy & context (`Processes` tab + `Overview` app trees)**:
  - Groups processes by parent-child tree and `.app` bundle (so Chromium/Electron renderers, language servers, and nested scripts aggregate under their parent app).
  - Extracts meaningful context (e.g. `tests/scene.test.mjs`, `OutlookManager/server.py`, `Renderer`, `GPU Process`) and shows the full parent lineage chain, command line, Finder reveal, and safe user-owned `SIGTERM`.
- **Runaway & ops anomaly detection**:
  - Sustained high-CPU processes, `launchd` third-party audit (crash loops, broken `.plist`, missing binaries, user-domain enable/disable), TCP listening ports (`0.0.0.0` / `*` / `[::]` exposure), and bloated logs (`~/Library/Logs` >= 50 MB).
- **Root-free fan telemetry & optional passwordless control**:
  - Reads AppleSMC fan sensors directly via IOKit without root privileges.
  - Supports either one-time administrator prompts or installing an **on-demand socket-activated helper** (`com.bernard.syspulse.smc-helper`) with 1-time authorization so subsequent fan speed changes need no password and consume 0 KB RAM / 0% CPU when idle (auto-exits after 10s idle).

## Build & Run

```bash
# Build and run unit/smoke tests
swift build
swift test

# Inspect SMC fan status without root
.build/debug/syspulse-smc status

# Build release .app bundle at dist/SysPulse.app
./scripts/build-app.sh
open dist/SysPulse.app
```
