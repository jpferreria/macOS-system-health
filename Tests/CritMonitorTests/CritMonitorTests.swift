import XCTest
@testable import CritMonitor

final class CritMonitorTests: XCTestCase {
    func testNettopCSVParsing() {
        let sampleCSV = """
        ,bytes_in,bytes_out,re-tx,
        syslogd.377,0,1865,0,
        node.828,381811,45528,39,
        com.apple.WebKit.Networking.1420,10485760,2097152,12,
        """

        let parsed = NetworkCollector.parseNettopCSV(sampleCSV)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[828]?.bytesIn, 381811)
        XCTAssertEqual(parsed[828]?.bytesOut, 45528)
        XCTAssertEqual(parsed[828]?.tcpRetransmissions, 39)
        XCTAssertEqual(parsed[1420]?.bytesIn, 10485760)
    }

    func testIssueDetectorAllSubsystemsAndHysteresis() {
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
        XCTAssertTrue(tick1Issues.contains(where: { $0.ruleId == "sys.memory.pressure.critical" }))
        XCTAssertTrue(tick1Issues.contains(where: { $0.ruleId == "sys.storage.free.critical" }))
        XCTAssertTrue(tick1Issues.contains(where: { $0.ruleId == "sys.battery.charge.critical" }))
        XCTAssertFalse(tick1Issues.contains(where: { $0.ruleId == "proc.storage.write.9999" }))

        // Tick 2: Sustained process breaches now fire across Memory, Storage, Network, and Battery
        let tick2Issues = detector.evaluate(snapshot: snapshot, config: config)
        XCTAssertTrue(tick2Issues.contains(where: { $0.ruleId == "proc.memory.footprint.crit.9999" }))
        XCTAssertTrue(tick2Issues.contains(where: { $0.ruleId == "proc.memory.leak.9999" }))
        XCTAssertTrue(tick2Issues.contains(where: { $0.ruleId == "proc.storage.write.9999" }))
        XCTAssertTrue(tick2Issues.contains(where: { $0.ruleId == "proc.network.tx.9999" }))
        XCTAssertTrue(tick2Issues.contains(where: { $0.ruleId == "proc.battery.energy.9999" }))
    }

    func testProtectedProcessTerminationSafetyGuard() {
        let res1 = ProcessActionService.terminateGracefully(pid: 1, name: "launchd", isSystemCritical: true)
        if case .blockedProtectedProcess = res1 {
            // Expected
        } else {
            XCTFail("Expected launchd termination to be blocked")
        }

        let res2 = ProcessActionService.forceQuit(pid: 999, name: "WindowServer", isSystemCritical: false)
        if case .blockedProtectedProcess = res2 {
            // Expected
        } else {
            XCTFail("Expected WindowServer forceQuit to be blocked")
        }
    }

    func testLiveSystemCollectorsReturnValidMetrics() {
        let mem = MemoryCollector.collectSystemMemory()
        XCTAssertGreaterThan(mem.totalRAMBytes, 0)
        XCTAssertGreaterThan(mem.usedRAMBytes, 0)

        let storage = StorageCollector.collectSystemStorage(aggregateReadBytesPerSec: 0, aggregateWriteBytesPerSec: 0)
        XCTAssertGreaterThan(storage.totalDiskBytes, 0)
        XCTAssertGreaterThan(storage.availableDiskBytes, 0)

        let procs = ProcessEnumerator.sampleAllProcesses()
        XCTAssertGreaterThan(procs.count, 10)
    }

    func testLowMemoryCPUHogBeyondTop25TriggersAlert() {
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

        let snapshot = SystemSnapshot(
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
            processes: processes
        )

        _ = detector.evaluate(snapshot: snapshot, config: config)
        let tick2 = detector.evaluate(snapshot: snapshot, config: config)
        XCTAssertTrue(tick2.contains(where: { $0.ruleId == "proc.battery.energy.7777" }))
    }

    func testCleanupExclusionPreventsDoubleCountingAndDeletion() async throws {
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
        XCTAssertEqual(measuredSize, 1024)

        _ = await CleanupManager.cleanDirectoryContents(at: tempRoot, excludedURLs: [excludedDir]) { _ in }
        XCTAssertFalse(fm.fileExists(atPath: normalFile.path))
        XCTAssertTrue(fm.fileExists(atPath: excludedFile.path))
    }

    func testBatteryCollectorAmperageNormalization() {
        XCTAssertEqual(BatteryCollector.normalizeAmperageMA(from: Int64(-1500)), -1500.0)
        XCTAssertEqual(BatteryCollector.normalizeAmperageMA(from: UInt64(bitPattern: -1500)), -1500.0)
        XCTAssertEqual(BatteryCollector.normalizeAmperageMA(from: Double(-1500.0)), -1500.0)

        let dischargingWatts = BatteryCollector.computeDischargeWatts(
            voltageMV: 12000.0,
            rawAmperage: UInt64(bitPattern: -1500),
            isPluggedIn: false
        )
        XCTAssertEqual(dischargingWatts, 18.0, accuracy: 0.001)

        let pluggedChargingWatts = BatteryCollector.computeDischargeWatts(
            voltageMV: 12000.0,
            rawAmperage: Int(2000),
            isPluggedIn: true
        )
        XCTAssertEqual(pluggedChargingWatts, 0.0)
    }

    func testHistoryStoreBatchedMemoryAndRetention() {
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
        XCTAssertEqual(rate101MBPerMin, 60.0, accuracy: 0.5)
        XCTAssertEqual(rates[102], 0)
        XCTAssertNil(rates[103])

        let anchorNow = Date()
        for i in 0..<3600 {
            let ts = anchorNow.addingTimeInterval(-Double(3599 - i) * 0.99)
            let snap = SystemSnapshot(
                timestamp: ts,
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
            store.append(snapshot: snap)
        }
        XCTAssertEqual(store.recentPoints(lastSeconds: 3600).count, 3600)
    }

    func testNettopStreamCollectorLiveStream() {
        let stream = NettopStreamCollector(sampleIntervalSeconds: 1)
        stream.start()
        var samples: [pid_t: RawProcessNetSample] = [:]
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.1)
            samples = stream.latestSamples()
            if !samples.isEmpty { break }
        }
        stream.stop()
        XCTAssertFalse(samples.isEmpty)
    }

    func testAllowlistAndSnoozeFiltering() {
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
                totalCPUUsagePercent: 250.0
            ),
            processes: [ollama]
        )

        let issues = detector.evaluate(snapshot: snap, config: config)
        XCTAssertFalse(issues.contains(where: { $0.offendingProcessName?.lowercased() == "ollama" }))
        XCTAssertFalse(issues.contains(where: { $0.ruleId == "sys.memory.pressure.critical" }))
        XCTAssertTrue(issues.contains(where: { $0.ruleId == "sys.memory.swap.critical" }))
    }

    func testProcessGroupingOutermostAppBundle() {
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
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].name, "Antigravity")
        XCTAssertEqual(groups[0].totalMemoryBytes, 1000 * 1024 * 1024)
        XCTAssertEqual(groups[0].totalCPUPercent, 40.0, accuracy: 0.01)
    }

    func testHistoryStorePersistenceRoundTrip() {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent("critmonitor-test-hist-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: url) }

        let snap = SystemSnapshot(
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

        let writer = HistoryStore(persistenceURL: url)
        writer.append(snapshot: snap)
        writer.saveToDisk()

        let reader = HistoryStore(persistenceURL: url)
        reader.loadFromDisk()
        XCTAssertEqual(reader.recentPoints(lastSeconds: 86400).count, 1)
    }

    func testCleanupEffectiveExclusionsAndDrillDownPreviews() async throws {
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
        XCTAssertTrue(effective.contains(CleanupManager.resolvedURLs(from: ["~/Library/Caches/uv"])[0].path))
        XCTAssertTrue(effective.contains(CleanupManager.resolvedURLs(from: ["~/Library/Caches/com.docker.docker"])[0].path))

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
        XCTAssertEqual(totalSize, 4608)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].name, "BigAppCache")
        XCTAssertEqual(items[0].sizeBytes, 4096)
        XCTAssertEqual(items[1].name, "small.dat")
        XCTAssertEqual(items[1].sizeBytes, 512)

        let dmg = root.appendingPathComponent("AppInstaller.dmg")
        let txt = root.appendingPathComponent("notes.txt")
        try Data(repeating: 0x44, count: 256).write(to: dmg)
        try Data(repeating: 0x55, count: 128).write(to: txt)
        _ = await CleanupManager.cleanInstallers(in: root, moveToTrash: false) { _ in }
        XCTAssertFalse(fm.fileExists(atPath: dmg.path))
        XCTAssertTrue(fm.fileExists(atPath: txt.path))
    }
}
