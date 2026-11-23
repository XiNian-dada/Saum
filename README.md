# SysPulse

A lightweight native macOS menu bar system monitor and light ops triage app built with Swift 6 and SwiftUI, designed to sit cleanly between Activity Monitor and heavy hardware telemetry suites.

## Features

- **Minimal & Highly Customizable (`Settings`)**: Choose exactly which metrics appear in the menu bar (`CPU`, `Memory`, `Battery`, `Power W`, `SoC Temp`, `Fan RPM`, or icon-only), toggle visible tabs, toggle individual Overview cards & 60s Canvas sparklines, and switch between `简体中文` / `English` live.
- **Low-overhead vitals & Disk I/O**: Samples CPU, load averages, Mach VM memory pressure/compressed/swap, APFS free disk space, IOKit block read/write speeds, network throughput, and SoC peak temperature without spawning child processes every second.
- **Process hierarchy & app icons (`Processes` tab + `Overview` app trees)**:
  - Displays native macOS `.app` icons, groups processes by parent-child tree and `.app` bundle, extracts helper/script context (`Renderer`, `tests/scene.test.mjs`, `OutlookManager/server.py`), and shows full parent lineage, command line, Finder reveal, and safe user `SIGTERM`.
- **Battery charge control & power telemetry (`Battery` tab)**:
  - Root-free telemetry from `AppleSmartBattery` and `AppleSMC` (`PSTR`/`PDTR`/`PPBR` live watts, health %, cycles, adapter details).
  - AlDente-style charge limit (`CHTE`/`CH0B`), Top Up to 100%, and forced Discharge mode (`CHIE`/`CH0I`) with safety guards (OFF by default to prevent conflicts; runs passwordlessly when the socket helper is installed).
- **Root-free fan telemetry, manual control & simple auto curve (`Fans` tab)**:
  - Reads AppleSMC fan RPMs without root privileges; supports manual overrides and a minimal temperature-to-fan curve (`SoC Peak Temp` with 5°C cool-down hysteresis) via the optional on-demand socket-activated helper (`com.bernard.syspulse.smc-helper`, 0 KB RAM / 0% CPU when idle).
- **Ops triage (`Startup` & `Ports` tabs + opt-in notifications)**:
  - `launchd` third-party audit, TCP listening port inspection with direct jump to process tree or `SIGTERM`, `~/Library/Logs` bloat detection, and on-demand developer cache size scanner.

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
