import Foundation
import Testing
@testable import CritMonitorCore

@Suite("CritMonitorCore Verification Suite")
struct CritMonitorTests {
    @Test("nettop CSV parser extracts per-PID network metrics")
    func nettopCSVParsing() {
        let sampleCSV = """
        ,bytes_in,bytes_out,re-tx,
        syslogd.377,0,1865,0,
        node.828,381811,45528,39,
        com.apple.WebKit.Networking.1420,10485760,2097152,12,
        """

        let parsed = NetworkCollector.parseNettopCSV(sampleCSV)
        #expect(parsed.count == 3)
        #expect(parsed[828]?.bytesIn == 381811)
        #expect(parsed[828]?.bytesOut == 45528)
        #expect(parsed[828]?.tcpRetransmissions == 39)
        #expect(parsed[1420]?.bytesIn == 10485760)
    }

    @Test("IssueDetector evaluates all four subsystems with hysteresis")
    func issueDetectorAllSubsystemsAndHysteresis() {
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
            memoryFootprintBytes: 6 * 1024 * 1024 * 1024, // 6 GB (> 4 GB critical)
            memoryGrowthBytesPerMinute: 700 * 1024 * 1024, // +700 MB/min leak
            diskWriteBytesPerSec: 150 * 1024 * 1024,       // 150 MB/s disk write thrashing
            netTxBytesPerSec: 30 * 1024 * 1024,            // 30 MB/s upload spike
            cpuPercent: 240.0,                             // 240% CPU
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
                availableDiskBytes: 15 * 1024 * 1024 * 1024, // 3% free (< 5% critical)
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
                chargePercent: 8.0, // < 10% critical
                healthPercent: 74.0, // < 80% warning
                cycleCount: 610,
                dischargeWatts: 32.0, // > 25W critical
                timeRemainingMinutes: 18,
                thermalState: .serious,
                totalCPUUsagePercent: 240.0
            ),
            processes: [runawayProcess]
        )

        // Tick 1: System rules fire immediately; process rate rules wait for tick 2
        let tick1Issues = detector.evaluate(snapshot: snapshot, config: config)
        #expect(tick1Issues.contains(where: { $0.ruleId == "sys.memory.pressure.critical" }))
        #expect(tick1Issues.contains(where: { $0.ruleId == "sys.storage.free.critical" }))
        #expect(tick1Issues.contains(where: { $0.ruleId == "sys.battery.charge.critical" }))
        #expect(!tick1Issues.contains(where: { $0.ruleId == "proc.storage.write.9999" }))

        // Tick 2: Sustained process breaches now fire across Memory, Storage, Network, and Battery
        let tick2Issues = detector.evaluate(snapshot: snapshot, config: config)
        #expect(tick2Issues.contains(where: { $0.ruleId == "proc.memory.footprint.crit.9999" }))
        #expect(tick2Issues.contains(where: { $0.ruleId == "proc.memory.leak.9999" }))
        #expect(tick2Issues.contains(where: { $0.ruleId == "proc.storage.write.9999" }))
        #expect(tick2Issues.contains(where: { $0.ruleId == "proc.network.tx.9999" }))
        #expect(tick2Issues.contains(where: { $0.ruleId == "proc.battery.energy.9999" }))
    }

    @Test("Protected system processes cannot be terminated")
    func protectedProcessTerminationSafetyGuard() {
        let res1 = ProcessActionService.terminateGracefully(pid: 1, name: "launchd", isSystemCritical: true)
        if case .blockedProtectedProcess = res1 {
            // Expected
        } else {
            Issue.record("Expected launchd termination to be blocked")
        }

        let res2 = ProcessActionService.forceQuit(pid: 999, name: "WindowServer", isSystemCritical: false)
        if case .blockedProtectedProcess = res2 {
            // Expected
        } else {
            Issue.record("Expected WindowServer forceQuit to be blocked")
        }
    }

    @Test("Bounded C-string tuple decoding and TOCTOU self-PID guard")
    func boundedCStringAndTOCTOUGuard() {
        let fullTuple: (UInt8, UInt8, UInt8, UInt8) = (65, 66, 67, 68) // "ABCD" without '\0'
        #expect(ProcessEnumerator.extractBoundedCString(from: fullTuple) == "ABCD")

        let toctouRes = ProcessActionService.terminateGracefully(
            pid: getpid(),
            name: "recycled_worker",
            isSystemCritical: false
        )
        if case .blockedProtectedProcess = toctouRes {
            // Expected
        } else {
            Issue.record("Expected self-PID / TOCTOU check to block termination")
        }
    }

    @Test("Live macOS collectors return valid system and process metrics")
    func liveSystemCollectorsReturnValidMetrics() {
        let mem = MemoryCollector.collectSystemMemory()
        #expect(mem.totalRAMBytes > 0)
        #expect(mem.usedRAMBytes > 0)

        let storage = StorageCollector.collectSystemStorage(aggregateReadBytesPerSec: 0, aggregateWriteBytesPerSec: 0)
        #expect(storage.totalDiskBytes > 0)
        #expect(storage.availableDiskBytes > 0)

        let procs = ProcessEnumerator.sampleAllProcesses()
        #expect(procs.count > 10)
    }

    @Test("Low-memory CPU hog beyond top 25 processes still triggers alert")
    func lowMemoryCPUHogBeyondTop25TriggersAlert() {
        let detector = IssueDetector()
        var config = ThresholdConfig.default
        config.sustainedBreachTicksRequired = 2

        var processes: [ProcessMetrics] = (0..<35).map { idx in
            ProcessMetrics(
                pid: pid_t(2000 + idx),
                name: "idle_mem_\(idx)",
                memoryFootprintBytes: UInt64(100 - idx) * 1024 * 1024,
                cpuPercent: 1.0,
                energyImpactScore: 1.0
            )
        }
        processes.append(ProcessMetrics(
            pid: 7777,
            name: "tiny_cpu_hog",
            memoryFootprintBytes: 15 * 1024 * 1024,
            cpuPercent: 300.0,
            energyImpactScore: 300.0
        ))

        let snapshot = makeNominalSnapshot(processes: processes, totalCPU: 335.0)
        _ = detector.evaluate(snapshot: snapshot, config: config)
        let tick2 = detector.evaluate(snapshot: snapshot, config: config)
        #expect(tick2.contains(where: { $0.ruleId == "proc.battery.energy.7777" }))
    }

    @Test("CleanupManager subpath exclusion prevents double counting and deletion")
    func cleanupExclusionPreventsDoubleCountingAndDeletion() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("critmonitor-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let excludedDir = tempRoot.appendingPathComponent("Homebrew", isDirectory: true)
        try fm.createDirectory(at: excludedDir, withIntermediateDirectories: true)

        let normalFile = tempRoot.appendingPathComponent("cache.bin")
        let excludedFile = excludedDir.appendingPathComponent("pkg.bin")
        try Data(repeating: 0xAA, count: 1024).write(to: normalFile)
        try Data(repeating: 0xBB, count: 4096).write(to: excludedFile)

        let measuredSize = CleanupManager.calculateSize(of: tempRoot, isInstallersOnly: false, excludedURLs: [excludedDir])
        #expect(measuredSize == 1024)

        _ = await CleanupManager.cleanDirectoryContents(at: tempRoot, excludedURLs: [excludedDir]) { _ in }
        #expect(!fm.fileExists(atPath: normalFile.path))
        #expect(fm.fileExists(atPath: excludedFile.path))
    }

    @Test("BatteryCollector normalizes signed and unsigned 64-bit InstantAmperage")
    func batteryCollectorAmperageNormalization() {
        #expect(BatteryCollector.normalizeAmperageMA(from: Int64(-1500)) == -1500.0)
        #expect(BatteryCollector.normalizeAmperageMA(from: UInt64(bitPattern: -1500)) == -1500.0)
        #expect(BatteryCollector.normalizeAmperageMA(from: Double(-1500.0)) == -1500.0)

        let dischargingWatts = BatteryCollector.computeDischargeWatts(
            voltageMV: 12000.0,
            rawAmperage: UInt64(bitPattern: -1500),
            isPluggedIn: false
        )
        #expect(abs(dischargingWatts - 18.0) < 0.001)

        let pluggedChargingWatts = BatteryCollector.computeDischargeWatts(
            voltageMV: 12000.0,
            rawAmperage: Int(2000),
            isPluggedIn: true
        )
        #expect(pluggedChargingWatts == 0.0)
    }

    @Test("HistoryStore batches memory growth and retains full 1h window")
    func historyStoreBatchedMemoryAndRetention() {
        let store = HistoryStore()
        let t0 = Date().addingTimeInterval(-30)
        let t1 = Date()

        _ = store.updateProcessMemoryHistory(
            samples: [
                (pid: 101, bytes: 100 * 1024 * 1024, reset: false),
                (pid: 102, bytes: 200 * 1024 * 1024, reset: false),
                (pid: 103, bytes: 50 * 1024 * 1024, reset: false)
            ],
            now: t0
        )
        let rates = store.updateProcessMemoryHistory(
            samples: [
                (pid: 101, bytes: 130 * 1024 * 1024, reset: false),
                (pid: 102, bytes: 250 * 1024 * 1024, reset: true)
            ],
            now: t1
        )
        let rate101MBPerMin = (rates[101] ?? 0) / (1024 * 1024)
        #expect(abs(rate101MBPerMin - 60.0) < 0.5)
        #expect(rates[102] == 0)
        #expect(rates[103] == nil)

        let anchorNow = Date()
        for i in 0..<3600 {
            let ts = anchorNow.addingTimeInterval(-Double(3599 - i) * 0.99)
            store.append(snapshot: makeNominalSnapshot(timestamp: ts))
        }
        #expect(store.recentPoints(lastSeconds: 3600).count == 3600)
    }

    @Test("NettopStreamCollector streams live samples and stops cleanly")
    func nettopStreamCollectorLiveStream() {
        let stream = NettopStreamCollector(sampleIntervalSeconds: 1)
        stream.start()
        var generation: UInt64 = 0
        var samples: [pid_t: RawProcessNetSample] = [:]
        for _ in 0..<25 {
            Thread.sleep(forTimeInterval: 0.1)
            let snap = stream.latestSnapshotWithGeneration()
            generation = snap.generation
            samples = snap.samples
            if !samples.isEmpty { break }
        }
        stream.stop()
        #expect(generation >= 1)
        #expect(!samples.isEmpty)
    }

    @Test("Allowlist and snooze rules suppress expected alerts")
    func allowlistAndSnoozeFiltering() {
        let detector = IssueDetector()
        var config = ThresholdConfig.default
        config.sustainedBreachTicksRequired = 1
        config.ignoredProcessNames = ["Ollama"]
        config.snoozedRules = ["sys.memory.pressure.critical": Date().addingTimeInterval(3600)]

        let ollama = ProcessMetrics(
            pid: 4242,
            name: "ollama",
            memoryFootprintBytes: 8 * 1024 * 1024 * 1024,
            cpuPercent: 250.0,
            energyImpactScore: 260.0
        )

        let snap = SystemSnapshot(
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
            storage: makeNominalSnapshot().storage,
            network: makeNominalSnapshot().network,
            battery: makeNominalSnapshot(totalCPU: 250.0).battery,
            processes: [ollama]
        )

        let issues = detector.evaluate(snapshot: snap, config: config)
        #expect(!issues.contains(where: { $0.offendingProcessName?.lowercased() == "ollama" }))
        #expect(!issues.contains(where: { $0.ruleId == "sys.memory.pressure.critical" }))
        #expect(issues.contains(where: { $0.ruleId == "sys.memory.swap.critical" }))
    }

    @Test("ProcessGroupingService combines app and helpers under outermost .app bundle")
    func processGroupingOutermostAppBundle() {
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
        #expect(groups.count == 1)
        #expect(groups[0].name == "Antigravity")
        #expect(groups[0].totalMemoryBytes == 1000 * 1024 * 1024)
        #expect(abs(groups[0].totalCPUPercent - 40.0) < 0.01)
    }

    @Test("HistoryStore persists and reloads 24h JSON snapshots")
    func historyStorePersistenceRoundTrip() {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent("critmonitor-test-hist-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: url) }

        let writer = HistoryStore(persistenceURL: url)
        writer.append(snapshot: makeNominalSnapshot())
        writer.saveToDisk()

        let reader = HistoryStore(persistenceURL: url)
        reader.loadFromDisk()
        #expect(reader.recentPoints(lastSeconds: 86400).count == 1)
    }

    @Test("CleanupManager cross-category exclusions, drill-down previews, and Trash/Delete")
    func cleanupEffectiveExclusionsAndDrillDownPreviews() async throws {
        let parent = CleanupCategory(
            id: "parent",
            name: "Parent",
            description: "",
            icon: "folder",
            paths: ["~/Library/Caches"]
        )
        let childUV = CleanupCategory(
            id: "uv",
            name: "uv",
            description: "",
            icon: "shippingbox",
            paths: ["~/Library/Caches/uv"]
        )
        let childDocker = CleanupCategory(
            id: "docker",
            name: "Docker",
            description: "",
            icon: "shippingbox",
            paths: ["~/Library/Caches/com.docker.docker"]
        )

        let effective = CleanupManager.effectiveExcludedURLs(for: parent, allCategories: [parent, childUV, childDocker]).map(\.path)
        #expect(effective.contains(CleanupManager.resolvedURLs(from: ["~/Library/Caches/uv"])[0].path))
        #expect(effective.contains(CleanupManager.resolvedURLs(from: ["~/Library/Caches/com.docker.docker"])[0].path))

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("critmonitor-preview-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let bigDir = root.appendingPathComponent("BigAppCache", isDirectory: true)
        let excludedDir = root.appendingPathComponent("uv", isDirectory: true)
        try fm.createDirectory(at: bigDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: excludedDir, withIntermediateDirectories: true)

        try Data(repeating: 0x11, count: 4096).write(to: bigDir.appendingPathComponent("big.dat"))
        try Data(repeating: 0x22, count: 512).write(to: root.appendingPathComponent("small.dat"))
        try Data(repeating: 0x33, count: 8192).write(to: excludedDir.appendingPathComponent("ignored.dat"))

        let (totalSize, items) = CleanupManager.scanCategoryItems(
            at: root,
            isInstallersOnly: false,
            excludedURLs: [excludedDir]
        )
        #expect(totalSize == 4608)
        #expect(items.count == 2)
        #expect(items[0].name == "BigAppCache")
        #expect(items[0].sizeBytes == 4096)
        #expect(items[1].name == "small.dat")
        #expect(items[1].sizeBytes == 512)

        let dmg = root.appendingPathComponent("AppInstaller.dmg")
        let txt = root.appendingPathComponent("notes.txt")
        try Data(repeating: 0x44, count: 256).write(to: dmg)
        try Data(repeating: 0x55, count: 128).write(to: txt)
        _ = await CleanupManager.cleanInstallers(in: root, moveToTrash: false) { _ in }
        #expect(!fm.fileExists(atPath: dmg.path))
        #expect(fm.fileExists(atPath: txt.path))
    }

    private func makeNominalSnapshot(
        timestamp: Date = Date(),
        processes: [ProcessMetrics] = [],
        totalCPU: Double = 10.0
    ) -> SystemSnapshot {
        SystemSnapshot(
            timestamp: timestamp,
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
                totalCPUUsagePercent: totalCPU
            ),
            processes: processes
        )
    }
}
