# CritMonitor — macOS Process & System Health Monitor

A native **Swift / SwiftUI** macOS application (`MenuBarExtra` widget + Main Dashboard Window) that continuously monitors processes and system telemetry under **standard user permissions** to detect, alert, and remediate critical issues across **Memory**, **Storage**, **Network**, and **Battery**, plus an integrated **Disk Cleanup** utility.

![CritMonitor Dashboard Screenshot](assets/screenshot.png)

## Architecture

- **`CritMonitorCore`** (`Sources/CritMonitorCore`): Pure Swift library target containing `Models`, `Collectors` (`libproc`, Mach VM, `statfs`, `getifaddrs` + persistent PTY `nettop`, `IOKit`), and `Engine` (`TelemetryEngine`, `HistoryStore` 24h persistence, `IssueDetector` with allowlist/snooze, `CleanupManager`, `ProcessGroupingService`, `LoginItemService`, `ProcessActionService`, `NotificationManager`).
- **`CritMonitor`** (`Sources/CritMonitor`): SwiftUI macOS `MenuBarExtra` and dashboard executable target (`OverviewTabView`, `SubsystemDetailView`, `ProcessTableView`, `ProcessInspectorSheet`, `DiskCleanupView`, `ThresholdSettingsView`).
- **`CritMonitorTests`** (`Tests/CritMonitorTests`): Swift Testing suite (`import Testing`) targeting `CritMonitorCore`.

## Key Features

- **Memory Monitoring (`Mach` + `libproc`)**:
  - Tracks physical footprint (`ri_phys_footprint`), wired, active, compressed RAM, swap usage (`vm.swapusage`), and macOS kernel VM pressure (`kern.memorystatus_vm_pressure_level`).
  - Detects both large memory footprints and rapid monotonic memory leaks (`+MB/min` per PID).
- **Storage, Disk I/O & Disk Cleanup (`statfs` + `rusage_info_v4`)**:
  - Tracks boot volume free capacity and real-time per-process read/write throughput (`ri_diskio_bytesread`, `ri_diskio_byteswritten`).
  - Integrated **Disk Cleanup** scans installer archives (`~/Downloads`, optionally moved to Trash), application/package caches (`Homebrew`, `pip`, `uv`, `npm`, `pnpm`, `Yarn`, `Cargo`, `Gradle`, `Maven`, `Docker/OrbStack`, `CoreSimulator`), Xcode DerivedData, logs, and macOS Trash with expandable drill-down previews.
- **Network Monitoring (`getifaddrs` + persistent PTY `/usr/bin/nettop` + `/usr/sbin/lsof`)**:
  - Streams per-PID RX/TX bandwidth and TCP retransmission rates without root privileges or per-tick process spawning, with signal-safe (`SIGTERM`/`SIGINT`) cleanup.
  - On-demand socket inspector (`lsof -Pan -p <pid> -i`) shows open local/remote endpoints per process.
- **Battery & Thermal Monitoring (`IOKit` + `AppleSmartBattery`)**:
  - Tracks battery charge %, live discharge wattage (`Voltage * InstantAmperage`), cycle count, battery health %, and `ProcessInfo.thermalState`, plus composite per-process **Energy Impact Score**.
- **Remediation, Grouping & macOS Integration**:
  - Multi-process **Group by App** view with native macOS app icons, per-process alert allowlist and 1-hour snoozes, confirmation dialogs before `SIGKILL` or Disk Cleanup, 24-hour persistent interactive `Swift Charts`, `SMAppService` Launch at Login, and optional background Menu Bar mode.

## Quick Start

### Download Installer (`.dmg`)
Download [`resources/CritMonitor-1.0.0.dmg`](resources/CritMonitor-1.0.0.dmg), open it, and drag **CritMonitor.app** into **Applications**.

> **Note (Gatekeeper / Ad-Hoc Signature)**: Because the prebuilt `.app` is ad-hoc signed, if macOS Gatekeeper prompts on first launch, right-click **CritMonitor.app** → **Open** (or run `xattr -cr /Applications/CritMonitor.app`).

### 1. Run Unit Tests (Swift Testing)
```bash
swift test
```

### 2. Run Live CLI Diagnostic Snapshot
```bash
swift run CritMonitor --cli-check
```

### 3. Build, Package & Install from Source
```bash
./scripts/build_app_bundle.sh release --install
open /Applications/CritMonitor.app

# Or build a distributable DMG in resources/
./scripts/create_dmg.sh 1.0.0
```
