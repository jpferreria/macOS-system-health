import SwiftUI
import AppKit
import CritMonitorCore

@main
public struct CritMonitorApp: App {
    @StateObject private var appState = AppState()

    public init() {
        if CommandLine.arguments.contains("--self-test") {
            Self.runSelfTestsAndExit()
        } else if CommandLine.arguments.contains("--cli-check") {
            Self.runCLIDiagnosticAndExit()
        }
    }

    public var body: some Scene {
        WindowGroup("CritMonitor — macOS Process & System Health", id: "main-dashboard") {
            MainDashboardView(appState: appState)
        }
        .defaultSize(width: 1120, height: 740)

        MenuBarExtra {
            MenuBarPopoverView(appState: appState)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.overallHealthStatus.icon)
                if !appState.activeIssues.isEmpty {
                    Text("\(appState.activeIssues.count)")
                }
            }
        }
        .menuBarExtraStyle(.window)
    }

    private static func runSelfTestsAndExit() -> Never {
        print("Running CritMonitor Verification Suite...")

        // 1. Test nettop CSV parser
        let sampleCSV = """
        ,bytes_in,bytes_out,re-tx,
        syslogd.377,0,1865,0,
        node.828,381811,45528,39,
        com.apple.WebKit.Networking.1420,10485760,2097152,12,
        """
        let parsed = NetworkCollector.parseNettopCSV(sampleCSV)
        precondition(parsed.count == 3, "Expected 3 parsed nettop rows")
        precondition(parsed[828]?.bytesIn == 381811, "Expected 381811 bytesIn for PID 828")
        precondition(parsed[828]?.tcpRetransmissions == 39, "Expected 39 retransmits for PID 828")
        print("  [PASS] Nettop CSV Parser")

        // 2. Test IssueDetector across all 4 subsystems + hysteresis
        let detector = IssueDetector()
        var config = ThresholdConfig.default
        config.sustainedBreachTicksRequired = 2

        let runawayProcess = ProcessMetrics(
            pid: 9999,
            ppid: 1,
            name: "runaway_worker",
            executablePath: "/usr/local/bin/runaway_worker",
            user: "jerry",
            isSystemCritical: false,
            memoryFootprintBytes: 6 * 1024 * 1024 * 1024,
            memoryGrowthBytesPerMinute: 700 * 1024 * 1024,
            diskWriteBytesPerSec: 150 * 1024 * 1024,
            netTxBytesPerSec: 30 * 1024 * 1024,
            cpuPercent: 240.0,
            energyImpactScore: 260.0
        )

        let snapshot = SystemSnapshot(
            memory: MemorySystemMetrics(
                totalRAMBytes: 16 * 1024 * 1024 * 1024,
                usedRAMBytes: 15 * 1024 * 1024 * 1024,
                activeBytes: 8 * 1024 * 1024 * 1024,
                wiredBytes: 4 * 1024 * 1024 * 1024,
                compressedBytes: 3 * 1024 * 1024 * 1024,
                freeBytes: 1 * 1024 * 1024 * 1024,
                swapUsedBytes: 8 * 1024 * 1024 * 1024,
                swapTotalBytes: 10 * 1024 * 1024 * 1024,
                pressureLevel: .critical
            ),
            storage: StorageSystemMetrics(
                volumeName: "Macintosh HD",
                totalDiskBytes: 500 * 1024 * 1024 * 1024,
                availableDiskBytes: 15 * 1024 * 1024 * 1024,
                usedDiskBytes: 485 * 1024 * 1024 * 1024,
                aggregateReadBytesPerSec: 0,
                aggregateWriteBytesPerSec: 150 * 1024 * 1024
            ),
            network: NetworkSystemMetrics(
                primaryInterface: "en0",
                isConnected: true,
                rxBytesPerSec: 0,
                txBytesPerSec: 30 * 1024 * 1024,
                totalRxBytes: 1000,
                totalTxBytes: 1000,
                packetErrorsPerSec: 0,
                retransmitRatePercent: 0
            ),
            battery: BatterySystemMetrics(
                hasBattery: true,
                isCharging: false,
                isPluggedIn: false,
                chargePercent: 8.0,
                healthPercent: 74.0,
                cycleCount: 610,
                dischargeWatts: 32.0,
                timeRemainingMinutes: 18,
                thermalState: .serious,
                totalCPUUsagePercent: 240.0
            ),
            processes: [runawayProcess]
        )

        let tick1 = detector.evaluate(snapshot: snapshot, config: config)
        precondition(tick1.contains(where: { $0.ruleId == "sys.memory.pressure.critical" }), "Missing sys memory critical")
        precondition(!tick1.contains(where: { $0.ruleId == "proc.storage.write.9999" }), "Process rule should wait for tick 2")

        let tick2 = detector.evaluate(snapshot: snapshot, config: config)
        precondition(tick2.contains(where: { $0.ruleId == "proc.memory.footprint.crit.9999" }), "Missing proc memory critical")
        precondition(tick2.contains(where: { $0.ruleId == "proc.memory.leak.9999" }), "Missing proc memory leak")
        precondition(tick2.contains(where: { $0.ruleId == "proc.storage.write.9999" }), "Missing proc disk write")
        precondition(tick2.contains(where: { $0.ruleId == "proc.network.tx.9999" }), "Missing proc net tx")
        precondition(tick2.contains(where: { $0.ruleId == "proc.battery.energy.9999" }), "Missing proc battery energy")
        print("  [PASS] IssueDetector Heuristics & Hysteresis (Memory, Storage, Network, Battery)")

        // 3. Test Protected Process & TOCTOU PID-Reuse Safety Guard
        let guardRes = ProcessActionService.forceQuit(pid: 1, name: "launchd", isSystemCritical: true)
        if case .blockedProtectedProcess = guardRes {
            print("  [PASS] Protected Process Termination Safety Guard")
        } else {
            fatalError("Expected launchd to be protected from termination")
        }

        // Verify self-PID and PID-name mismatch (TOCTOU protection) are blocked
        let toctouRes = ProcessActionService.terminateGracefully(pid: getpid(), name: "recycled_worker", isSystemCritical: false)
        if case .blockedProtectedProcess = toctouRes {
            print("  [PASS] TOCTOU PID-Reuse & Self-Termination Guard")
        } else {
            fatalError("Expected TOCTOU / self-PID check to block termination")
        }

        // Verify bounded C-string tuple decoding with no null byte
        let fullTuple: (UInt8, UInt8, UInt8, UInt8) = (65, 66, 67, 68) // "ABCD" without '\0'
        let decodedTuple = ProcessEnumerator.extractBoundedCString(from: fullTuple)
        precondition(decodedTuple == "ABCD", "Expected bounded string ABCD, got \(decodedTuple)")
        print("  [PASS] Bounded C-Tuple Memory Safety")

        // 4. Test Live macOS System & Process Collectors
        let liveMem = MemoryCollector.collectSystemMemory()
        precondition(liveMem.totalRAMBytes > 0 && liveMem.usedRAMBytes > 0, "Expected non-zero system RAM")
        let liveStorage = StorageCollector.collectSystemStorage(aggregateReadBytesPerSec: 0, aggregateWriteBytesPerSec: 0)
        precondition(liveStorage.totalDiskBytes > 0, "Expected non-zero disk capacity")
        let liveProcs = ProcessEnumerator.sampleAllProcesses()
        precondition(liveProcs.count > 10, "Expected >10 running processes")
        print("  [PASS] Live macOS Collectors (\(liveProcs.count) active processes sampled)")

        // 5. Test Low-Memory CPU Hog detection beyond top 25 memory consumers
        var manyProcs: [ProcessMetrics] = (0..<35).map { idx in
            ProcessMetrics(
                pid: pid_t(2000 + idx),
                name: "idle_mem_\(idx)",
                memoryFootprintBytes: UInt64(100 - idx) * 1024 * 1024,
                cpuPercent: 1.0,
                energyImpactScore: 1.0
            )
        }
        manyProcs.append(ProcessMetrics(
            pid: 7777,
            name: "tiny_cpu_hog",
            memoryFootprintBytes: 15 * 1024 * 1024,
            cpuPercent: 300.0,
            energyImpactScore: 300.0
        ))
        let cpuHogSnapshot = SystemSnapshot(
            memory: MemorySystemMetrics(
                totalRAMBytes: 16 * 1024 * 1024 * 1024,
                usedRAMBytes: 8 * 1024 * 1024 * 1024,
                activeBytes: 4 * 1024 * 1024 * 1024,
                wiredBytes: 2 * 1024 * 1024 * 1024,
                compressedBytes: 0,
                freeBytes: 8 * 1024 * 1024 * 1024,
                swapUsedBytes: 0,
                swapTotalBytes: 2 * 1024 * 1024 * 1024,
                pressureLevel: .normal
            ),
            storage: StorageSystemMetrics(
                volumeName: "Macintosh HD",
                totalDiskBytes: 500 * 1024 * 1024 * 1024,
                availableDiskBytes: 200 * 1024 * 1024 * 1024,
                usedDiskBytes: 300 * 1024 * 1024 * 1024,
                aggregateReadBytesPerSec: 0,
                aggregateWriteBytesPerSec: 0
            ),
            network: NetworkSystemMetrics(
                primaryInterface: "en0",
                isConnected: true,
                rxBytesPerSec: 0,
                txBytesPerSec: 0,
                totalRxBytes: 0,
                totalTxBytes: 0,
                packetErrorsPerSec: 0,
                retransmitRatePercent: 0
            ),
            battery: BatterySystemMetrics(
                hasBattery: true,
                isCharging: false,
                isPluggedIn: true,
                chargePercent: 95.0,
                healthPercent: 100.0,
                cycleCount: 10,
                dischargeWatts: 0,
                timeRemainingMinutes: nil,
                thermalState: .nominal,
                totalCPUUsagePercent: 335.0
            ),
            processes: manyProcs
        )
        let cpuDetector = IssueDetector()
        _ = cpuDetector.evaluate(snapshot: cpuHogSnapshot, config: config)
        let cpuTick2 = cpuDetector.evaluate(snapshot: cpuHogSnapshot, config: config)
        precondition(
            cpuTick2.contains(where: { $0.ruleId == "proc.battery.energy.7777" }),
            "Expected low-memory CPU hog at index 35 to trigger proc.battery.energy.7777"
        )
        print("  [PASS] Low-Memory CPU Hog Detection Beyond Top 25")

        // 6. Test CleanupManager subpath exclusion prevents double-counting and preserves excluded subdirs
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("critmonitor-selftest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }
        let excludedDir = tempRoot.appendingPathComponent("Homebrew", isDirectory: true)
        try! fm.createDirectory(at: excludedDir, withIntermediateDirectories: true)
        let normalFile = tempRoot.appendingPathComponent("cache.bin")
        let excludedFile = excludedDir.appendingPathComponent("pkg.bin")
        try! Data(repeating: 0xAA, count: 1024).write(to: normalFile)
        try! Data(repeating: 0xBB, count: 4096).write(to: excludedFile)

        let measuredSize = CleanupManager.calculateSize(of: tempRoot, isInstallersOnly: false, excludedURLs: [excludedDir])
        precondition(measuredSize == 1024, "Expected excluded size 1024, got \(measuredSize)")

        let cleanSem = DispatchSemaphore(value: 0)
        Task.detached {
            _ = await CleanupManager.cleanDirectoryContents(at: tempRoot, excludedURLs: [excludedDir]) { _ in }
            cleanSem.signal()
        }
        cleanSem.wait()
        precondition(!fm.fileExists(atPath: normalFile.path), "Expected non-excluded cache.bin to be deleted")
        precondition(fm.fileExists(atPath: excludedFile.path), "Expected excluded Homebrew/pkg.bin to be preserved")
        print("  [PASS] CleanupManager Overlapping Subpath Exclusion")

        // 7. Test BatteryCollector unsigned 64-bit InstantAmperage normalization
        precondition(BatteryCollector.normalizeAmperageMA(from: Int64(-1500)) == -1500.0, "Int64(-1500) normalization failed")
        precondition(BatteryCollector.normalizeAmperageMA(from: UInt64(bitPattern: -1500)) == -1500.0, "UInt64 two's-complement normalization failed")
        precondition(BatteryCollector.normalizeAmperageMA(from: Double(-1500.0)) == -1500.0, "Double(-1500.0) normalization failed")
        let dischargingWatts = BatteryCollector.computeDischargeWatts(
            voltageMV: 12000.0,
            rawAmperage: UInt64(bitPattern: -1500),
            isPluggedIn: false
        )
        precondition(abs(dischargingWatts - 18.0) < 0.001, "Expected 18.0W discharge, got \(dischargingWatts)")
        let pluggedChargingWatts = BatteryCollector.computeDischargeWatts(
            voltageMV: 12000.0,
            rawAmperage: Int(2000),
            isPluggedIn: true
        )
        precondition(pluggedChargingWatts == 0.0, "Expected 0.0W discharge when plugged in and charging")
        print("  [PASS] BatteryCollector Amperage & Wattage Normalization")

        // 8. Test HistoryStore batched memory history & 1-hour adaptive retention
        let batchStore = HistoryStore()
        let t0 = Date().addingTimeInterval(-30)
        let t1 = Date()
        _ = batchStore.updateProcessMemoryHistory(
            samples: [
                (pid: 101, bytes: 100 * 1024 * 1024, reset: false),
                (pid: 102, bytes: 200 * 1024 * 1024, reset: false),
                (pid: 103, bytes: 50 * 1024 * 1024, reset: false)
            ],
            now: t0
        )
        let rates = batchStore.updateProcessMemoryHistory(
            samples: [
                (pid: 101, bytes: 130 * 1024 * 1024, reset: false),
                (pid: 102, bytes: 250 * 1024 * 1024, reset: true)
            ],
            now: t1
        )
        let rate101MBPerMin = (rates[101] ?? 0) / (1024 * 1024)
        precondition(abs(rate101MBPerMin - 60.0) < 0.5, "Expected +60 MB/min for PID 101, got \(rate101MBPerMin)")
        precondition((rates[102] ?? -1) == 0, "Expected reset PID 102 growth rate to be 0")
        precondition(rates[103] == nil, "Expected dead PID 103 to be pruned")

        let baseSnap = SystemSnapshot(
            memory: MemorySystemMetrics(
                totalRAMBytes: 16 * 1024 * 1024 * 1024,
                usedRAMBytes: 8 * 1024 * 1024 * 1024,
                activeBytes: 4 * 1024 * 1024 * 1024,
                wiredBytes: 2 * 1024 * 1024 * 1024,
                compressedBytes: 0,
                freeBytes: 8 * 1024 * 1024 * 1024,
                swapUsedBytes: 0,
                swapTotalBytes: 2 * 1024 * 1024 * 1024,
                pressureLevel: .normal
            ),
            storage: StorageSystemMetrics(
                volumeName: "Macintosh HD",
                totalDiskBytes: 500 * 1024 * 1024 * 1024,
                availableDiskBytes: 200 * 1024 * 1024 * 1024,
                usedDiskBytes: 300 * 1024 * 1024 * 1024,
                aggregateReadBytesPerSec: 0,
                aggregateWriteBytesPerSec: 0
            ),
            network: NetworkSystemMetrics(
                primaryInterface: "en0",
                isConnected: true,
                rxBytesPerSec: 0,
                txBytesPerSec: 0,
                totalRxBytes: 0,
                totalTxBytes: 0,
                packetErrorsPerSec: 0,
                retransmitRatePercent: 0
            ),
            battery: BatterySystemMetrics(
                hasBattery: true,
                isCharging: false,
                isPluggedIn: true,
                chargePercent: 95.0,
                healthPercent: 100.0,
                cycleCount: 10,
                dischargeWatts: 0,
                timeRemainingMinutes: nil,
                thermalState: .nominal,
                totalCPUUsagePercent: 10.0
            ),
            processes: []
        )
        let anchorNow = Date()
        for i in 0..<3600 {
            let ts = anchorNow.addingTimeInterval(-Double(3599 - i) * 0.99)
            let ptSnap = SystemSnapshot(
                timestamp: ts,
                memory: baseSnap.memory,
                storage: baseSnap.storage,
                network: baseSnap.network,
                battery: baseSnap.battery,
                processes: []
            )
            batchStore.append(snapshot: ptSnap)
        }
        let retained = batchStore.recentPoints(lastSeconds: 3600)
        precondition(retained.count == 3600, "Expected 3600 retained points for 1h window, got \(retained.count)")
        print("  [PASS] HistoryStore Batched Locking & 1h Retention")

        // 9. Test NettopStreamCollector PTY live streaming and clean shutdown
        let stream = NettopStreamCollector(sampleIntervalSeconds: 1)
        stream.start()
        var streamGen: UInt64 = 0
        var streamSamples: [pid_t: RawProcessNetSample] = [:]
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.1)
            let snap = stream.latestSnapshotWithGeneration()
            streamGen = snap.generation
            streamSamples = snap.samples
            if !streamSamples.isEmpty { break }
        }
        stream.stop()
        Thread.sleep(forTimeInterval: 0.1)
        precondition(streamGen >= 1, "Expected NettopStreamCollector generation >= 1, got \(streamGen)")
        precondition(!streamSamples.isEmpty, "Expected NettopStreamCollector to emit non-empty per-PID samples")
        print("  [PASS] NettopStreamCollector PTY Live Stream (\(streamSamples.count) PIDs, gen \(streamGen))")

        // 10. Test Allowlist & Snooze filtering
        var allowConfig = ThresholdConfig.default
        allowConfig.sustainedBreachTicksRequired = 1
        allowConfig.ignoredProcessNames = ["Ollama"]
        allowConfig.snoozedRules = ["sys.memory.pressure.critical": Date().addingTimeInterval(3600)]
        let ollamaProc = ProcessMetrics(
            pid: 4242,
            name: "ollama",
            memoryFootprintBytes: 8 * 1024 * 1024 * 1024,
            cpuPercent: 250.0,
            energyImpactScore: 260.0
        )
        let allowSnap = SystemSnapshot(
            memory: MemorySystemMetrics(
                totalRAMBytes: 16 * 1024 * 1024 * 1024,
                usedRAMBytes: 15 * 1024 * 1024 * 1024,
                activeBytes: 8 * 1024 * 1024 * 1024,
                wiredBytes: 4 * 1024 * 1024 * 1024,
                compressedBytes: 3 * 1024 * 1024 * 1024,
                freeBytes: 1 * 1024 * 1024 * 1024,
                swapUsedBytes: 8 * 1024 * 1024 * 1024,
                swapTotalBytes: 10 * 1024 * 1024 * 1024,
                pressureLevel: .critical
            ),
            storage: baseSnap.storage,
            network: baseSnap.network,
            battery: baseSnap.battery,
            processes: [ollamaProc]
        )
        let filteredDetector = IssueDetector()
        let filteredIssues = filteredDetector.evaluate(snapshot: allowSnap, config: allowConfig)
        precondition(!filteredIssues.contains(where: { $0.offendingProcessName?.lowercased() == "ollama" }), "Ignored process ollama should be suppressed")
        precondition(!filteredIssues.contains(where: { $0.ruleId == "sys.memory.pressure.critical" }), "Snoozed rule should be suppressed")
        precondition(filteredIssues.contains(where: { $0.ruleId == "sys.memory.swap.critical" }), "Non-snoozed sys rule should still fire")
        print("  [PASS] Allowlist & Snooze Filtering")

        // 11. Test ProcessGroupingService outermost .app bundle grouping
        let appMain = ProcessMetrics(
            pid: 5001,
            name: "Antigravity",
            executablePath: "/Applications/Antigravity.app/Contents/MacOS/Electron",
            memoryFootprintBytes: 400 * 1024 * 1024,
            cpuPercent: 12.0
        )
        let appHelper = ProcessMetrics(
            pid: 5002,
            name: "Antigravity Helper (Renderer)",
            executablePath: "/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper (Renderer).app/Contents/MacOS/Antigravity Helper (Renderer)",
            memoryFootprintBytes: 600 * 1024 * 1024,
            cpuPercent: 28.0
        )
        let groups = ProcessGroupingService.groupProcesses([appMain, appHelper], sortBy: .memory)
        precondition(groups.count == 1, "Expected 1 combined group for Antigravity, got \(groups.count)")
        precondition(groups[0].name == "Antigravity", "Expected group name Antigravity, got \(groups[0].name)")
        precondition(groups[0].totalMemoryBytes == 1000 * 1024 * 1024, "Expected combined memory 1000 MB")
        precondition(abs(groups[0].totalCPUPercent - 40.0) < 0.01, "Expected combined CPU 40%")
        print("  [PASS] ProcessGroupingService Outermost .app Bundle Grouping")

        // 12. Test Persistent HistoryStore JSON Save & Load round-trip
        let persistURL = fm.temporaryDirectory.appendingPathComponent("critmonitor-history-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: persistURL) }
        let writerStore = HistoryStore(persistenceURL: persistURL)
        writerStore.append(snapshot: baseSnap)
        writerStore.saveToDisk()
        let readerStore = HistoryStore(persistenceURL: persistURL)
        readerStore.loadFromDisk()
        let reloaded = readerStore.recentPoints(lastSeconds: 86400)
        precondition(reloaded.count == 1, "Expected 1 persisted history point, got \(reloaded.count)")
        print("  [PASS] HistoryStore Persistent 24h Save/Load Round-Trip")

        // 13. Test CleanupManager cross-category overlap exclusion, drill-down previews & Trash/Delete
        let parentCat = CleanupCategory(
            id: "parent",
            name: "Parent Caches",
            description: "",
            icon: "folder",
            paths: ["~/Library/Caches"]
        )
        let childCatUV = CleanupCategory(
            id: "child_uv",
            name: "uv",
            description: "",
            icon: "shippingbox",
            paths: ["~/Library/Caches/uv"]
        )
        let childCatDocker = CleanupCategory(
            id: "child_docker",
            name: "Docker",
            description: "",
            icon: "shippingbox",
            paths: ["~/Library/Caches/com.docker.docker"]
        )
        let effectiveExcl = CleanupManager.effectiveExcludedURLs(
            for: parentCat,
            allCategories: [parentCat, childCatUV, childCatDocker]
        ).map(\.path)
        let uvPath = CleanupManager.resolvedURLs(from: ["~/Library/Caches/uv"])[0].path
        let dockerPath = CleanupManager.resolvedURLs(from: ["~/Library/Caches/com.docker.docker"])[0].path
        precondition(effectiveExcl.contains(uvPath) && effectiveExcl.contains(dockerPath), "Expected effectiveExcludedURLs to include child category paths")

        let previewRoot = fm.temporaryDirectory.appendingPathComponent("critmonitor-preview-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: previewRoot) }
        let previewChildDir = previewRoot.appendingPathComponent("BigAppCache", isDirectory: true)
        let previewExcludedDir = previewRoot.appendingPathComponent("uv", isDirectory: true)
        try! fm.createDirectory(at: previewChildDir, withIntermediateDirectories: true)
        try! fm.createDirectory(at: previewExcludedDir, withIntermediateDirectories: true)
        try! Data(repeating: 0x11, count: 4096).write(to: previewChildDir.appendingPathComponent("big.dat"))
        try! Data(repeating: 0x22, count: 512).write(to: previewRoot.appendingPathComponent("small.dat"))
        try! Data(repeating: 0x33, count: 8192).write(to: previewExcludedDir.appendingPathComponent("ignored.dat"))

        let (scannedTotal, topItems) = CleanupManager.scanCategoryItems(
            at: previewRoot,
            isInstallersOnly: false,
            excludedURLs: [previewExcludedDir]
        )
        precondition(scannedTotal == 4608, "Expected scannedTotal 4608, got \(scannedTotal)")
        precondition(topItems.count == 2, "Expected 2 preview items, got \(topItems.count)")
        precondition(topItems[0].name == "BigAppCache" && topItems[0].sizeBytes == 4096, "Expected BigAppCache sorted first")
        precondition(topItems[1].name == "small.dat" && topItems[1].sizeBytes == 512, "Expected small.dat sorted second")

        let installerDir = fm.temporaryDirectory.appendingPathComponent("critmonitor-inst-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: installerDir) }
        try! fm.createDirectory(at: installerDir, withIntermediateDirectories: true)
        let dmgFile = installerDir.appendingPathComponent("AppInstaller.dmg")
        let keepTxt = installerDir.appendingPathComponent("notes.txt")
        try! Data(repeating: 0x44, count: 256).write(to: dmgFile)
        try! Data(repeating: 0x55, count: 128).write(to: keepTxt)
        let instSem = DispatchSemaphore(value: 0)
        Task.detached {
            _ = await CleanupManager.cleanInstallers(in: installerDir, moveToTrash: false) { _ in }
            instSem.signal()
        }
        instSem.wait()
        precondition(!fm.fileExists(atPath: dmgFile.path), "Expected AppInstaller.dmg to be deleted")
        precondition(fm.fileExists(atPath: keepTxt.path), "Expected notes.txt to be preserved")

        let trashTestFile = installerDir.appendingPathComponent("TrashMe.dmg")
        try! Data(repeating: 0x66, count: 256).write(to: trashTestFile)
        if let trashedURL = try? CleanupManager.trashOrRemoveItem(at: trashTestFile, moveToTrash: true) {
            try? fm.removeItem(at: trashedURL)
        }
        precondition(!fm.fileExists(atPath: trashTestFile.path), "Expected TrashMe.dmg to be moved out of source folder")
        print("  [PASS] CleanupManager Drill-Down Previews, Overlap Exclusion & Trash")

        print("All CritMonitor verification checks passed!")
        Foundation.exit(0)
    }

    private static func runCLIDiagnosticAndExit() -> Never {
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            let store = HistoryStore()
            let detector = IssueDetector()
            let engine = TelemetryEngine(historyStore: store, issueDetector: detector)
            var config = ThresholdConfig.load()
            config.sustainedBreachTicksRequired = 1

            _ = await engine.collectSnapshotAndEvaluate(config: config)
            try? await Task.sleep(for: .milliseconds(900))
            let (snap, issues) = await engine.collectSnapshotAndEvaluate(config: config)

            print("=== CritMonitor Live Diagnostic Snapshot ===")
            print(String(format: "Memory:  %.2f / %.0f GB Used (%.1f%%) | Swap: %.2f GB | Pressure: %@",
                         snap.memory.usedGB, snap.memory.totalGB, snap.memory.usagePercentage,
                         snap.memory.swapUsedGB, snap.memory.pressureLevel.rawValue))
            print(String(format: "Storage: %@ — %.1f / %.1f GB Free (%.1f%%) | Read: %.2f MB/s | Write: %.2f MB/s",
                         snap.storage.volumeName, snap.storage.availableGB, snap.storage.totalGB,
                         snap.storage.freePercentage,
                         snap.storage.aggregateReadBytesPerSec / (1024 * 1024),
                         snap.storage.aggregateWriteBytesPerSec / (1024 * 1024)))
            print(String(format: "Network: %@ (%@) | RX: %.2f MB/s | TX: %.2f MB/s | Re-TX: %.1f/s",
                         snap.network.primaryInterface, snap.network.isConnected ? "Online" : "Offline",
                         snap.network.rxMBps, snap.network.txMBps, snap.network.retransmitRatePercent))
            print(String(format: "Battery: %@ (%.0f%%) | Health: %.0f%% (%d cycles) | Drain: %.1fW | Thermal: %@ | CPU: %.1f%%",
                         snap.battery.isPluggedIn ? "AC Power" : "Battery",
                         snap.battery.chargePercent, snap.battery.healthPercent, snap.battery.cycleCount,
                         snap.battery.dischargeWatts, snap.battery.thermalStateLabel, snap.battery.totalCPUUsagePercent))
            print("\nTop 5 Processes by Memory:")
            for proc in snap.processes.prefix(5) {
                let paddedName = proc.name.padding(toLength: 24, withPad: " ", startingAt: 0)
                print(String(format: "  - %@ (PID %5d): %7.1f MB RAM | %5.1f%% CPU | W: %5.2f MB/s | Net: %5.2f MB/s",
                             paddedName, proc.pid, proc.memoryMB, proc.cpuPercent, proc.diskWriteMBps, proc.netRxMBps + proc.netTxMBps))
            }
            print("\nDetected Critical/Warning Issues (\(issues.count)):")
            if issues.isEmpty {
                print("  [OK] No critical issues detected.")
            } else {
                for issue in issues {
                    print("  [\(issue.severity.rawValue.uppercased())][\(issue.subsystem.rawValue)] \(issue.title) — \(issue.detail)")
                }
            }
            semaphore.signal()
        }
        semaphore.wait()
        Foundation.exit(0)
    }
}
