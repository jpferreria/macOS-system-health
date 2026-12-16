import Foundation

public struct TimeSeriesPoint: Identifiable, Codable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let memoryUsedGB: Double
    public let memoryPressure: MemoryPressureLevel
    public let swapUsedGB: Double
    public let diskFreePercent: Double
    public let diskReadMBps: Double
    public let diskWriteMBps: Double
    public let netRxMBps: Double
    public let netTxMBps: Double
    public let batteryChargePercent: Double
    public let batteryDischargeWatts: Double
    public let totalCPUPercent: Double

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        memoryUsedGB: Double,
        memoryPressure: MemoryPressureLevel,
        swapUsedGB: Double,
        diskFreePercent: Double,
        diskReadMBps: Double,
        diskWriteMBps: Double,
        netRxMBps: Double,
        netTxMBps: Double,
        batteryChargePercent: Double,
        batteryDischargeWatts: Double,
        totalCPUPercent: Double
    ) {
        self.id = id
        self.timestamp = timestamp
        self.memoryUsedGB = memoryUsedGB
        self.memoryPressure = memoryPressure
        self.swapUsedGB = swapUsedGB
        self.diskFreePercent = diskFreePercent
        self.diskReadMBps = diskReadMBps
        self.diskWriteMBps = diskWriteMBps
        self.netRxMBps = netRxMBps
        self.netTxMBps = netTxMBps
        self.batteryChargePercent = batteryChargePercent
        self.batteryDischargeWatts = batteryDischargeWatts
        self.totalCPUPercent = totalCPUPercent
    }
}

public final class HistoryStore: @unchecked Sendable {
    private let lock = NSLock()
    private var points: [TimeSeriesPoint] = []
    private let maxRetentionSeconds: TimeInterval
    private let maxCapacity: Int
    private let persistenceURL: URL?

    // Per-PID memory history (timestamp, bytes) for calculating MB/min growth rate
    private var pidMemoryHistory: [pid_t: [(timestamp: Date, bytes: UInt64)]] = [:]

    public static var defaultPersistenceURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("CritMonitor", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    public init(
        maxRetentionSeconds: TimeInterval = 86400,
        maxCapacity: Int = 36000,
        persistenceURL: URL? = nil
    ) {
        self.maxRetentionSeconds = maxRetentionSeconds
        self.maxCapacity = maxCapacity
        self.persistenceURL = persistenceURL
    }

    public func loadFromDisk() {
        guard let url = persistenceURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([TimeSeriesPoint].self, from: data) else {
            return
        }

        let cutoff = Date().addingTimeInterval(-maxRetentionSeconds)
        let valid = decoded.filter { $0.timestamp >= cutoff }.sorted { $0.timestamp < $1.timestamp }

        lock.lock()
        self.points = Array(valid.suffix(maxCapacity))
        lock.unlock()
    }

    public func saveToDisk() {
        guard let url = persistenceURL else { return }

        lock.lock()
        let snapshot = self.points
        lock.unlock()

        guard !snapshot.isEmpty else { return }

        let payload: [TimeSeriesPoint]
        if snapshot.count > 2400 {
            let recentCutoff = (snapshot.last?.timestamp ?? Date()).addingTimeInterval(-900)
            let older = snapshot.filter { $0.timestamp < recentCutoff }
            let recent = snapshot.filter { $0.timestamp >= recentCutoff }

            if recent.count >= 2400 {
                payload = Array(recent.suffix(2400))
            } else {
                let olderBudget = max(1, 2400 - recent.count)
                var sampledOlder: [TimeSeriesPoint] = []
                if older.count <= olderBudget {
                    sampledOlder = older
                } else {
                    sampledOlder.reserveCapacity(olderBudget)
                    for i in 0..<olderBudget {
                        let idx = Int(Double(i) * Double(older.count) / Double(olderBudget))
                        sampledOlder.append(older[min(idx, older.count - 1)])
                    }
                }
                payload = sampledOlder + recent
            }
        } else {
            payload = snapshot
        }

        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: url, options: .atomic)
        } catch {
            // Non-fatal persistence error
        }
    }

    public func append(snapshot: SystemSnapshot) {
        lock.lock()
        defer { lock.unlock() }

        let point = TimeSeriesPoint(
            timestamp: snapshot.timestamp,
            memoryUsedGB: snapshot.memory.usedGB,
            memoryPressure: snapshot.memory.pressureLevel,
            swapUsedGB: snapshot.memory.swapUsedGB,
            diskFreePercent: snapshot.storage.freePercentage,
            diskReadMBps: snapshot.storage.aggregateReadBytesPerSec / (1024 * 1024),
            diskWriteMBps: snapshot.storage.aggregateWriteBytesPerSec / (1024 * 1024),
            netRxMBps: snapshot.network.rxMBps,
            netTxMBps: snapshot.network.txMBps,
            batteryChargePercent: snapshot.battery.chargePercent,
            batteryDischargeWatts: snapshot.battery.dischargeWatts,
            totalCPUPercent: snapshot.battery.totalCPUUsagePercent
        )

        points.append(point)

        let retentionCutoff = snapshot.timestamp.addingTimeInterval(-maxRetentionSeconds)
        if let firstValidIdx = points.firstIndex(where: { $0.timestamp >= retentionCutoff }), firstValidIdx > 0 {
            points.removeFirst(firstValidIdx)
        }
        if points.count > maxCapacity {
            points.removeFirst(points.count - maxCapacity)
        }
    }

    /// Updates per-PID memory history and computes growth rates (bytes/min) for an entire tick under a single lock.
    public func updateProcessMemoryHistory(
        samples: [(pid: pid_t, bytes: UInt64, reset: Bool)],
        now: Date
    ) -> [pid_t: Double] {
        lock.lock()
        defer { lock.unlock() }

        let activePIDs = Set(samples.map(\.pid))
        pidMemoryHistory = pidMemoryHistory.filter { activePIDs.contains($0.key) }

        let cutoff = now.addingTimeInterval(-90)
        var growthRates = [pid_t: Double](minimumCapacity: samples.count)

        for sample in samples {
            var history = sample.reset ? [] : (pidMemoryHistory[sample.pid] ?? [])
            history.append((timestamp: now, bytes: sample.bytes))
            history.removeAll { $0.timestamp < cutoff }
            pidMemoryHistory[sample.pid] = history

            if let oldest = history.first {
                let elapsedSeconds = now.timeIntervalSince(oldest.timestamp)
                if elapsedSeconds >= 10 {
                    let deltaBytes = Double(Int64(sample.bytes) - Int64(oldest.bytes))
                    growthRates[sample.pid] = (deltaBytes / elapsedSeconds) * 60.0
                } else {
                    growthRates[sample.pid] = 0
                }
            } else {
                growthRates[sample.pid] = 0
            }
        }

        return growthRates
    }

    public func recordAndCalculateMemoryGrowthPerMin(
        pid: pid_t,
        currentBytes: UInt64,
        now: Date
    ) -> Double {
        lock.lock()
        defer { lock.unlock() }

        var history = pidMemoryHistory[pid] ?? []
        history.append((timestamp: now, bytes: currentBytes))

        // Keep last 90 seconds of samples per PID
        let cutoff = now.addingTimeInterval(-90)
        history.removeAll { $0.timestamp < cutoff }
        pidMemoryHistory[pid] = history

        guard let oldest = history.first else { return 0 }
        let elapsedSeconds = now.timeIntervalSince(oldest.timestamp)
        guard elapsedSeconds >= 10 else { return 0 }

        let deltaBytes = Double(Int64(currentBytes) - Int64(oldest.bytes))
        return (deltaBytes / elapsedSeconds) * 60.0
    }

    public func resetPID(_ pid: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        pidMemoryHistory.removeValue(forKey: pid)
    }

    public func pruneDeadPIDs(activePIDs: Set<pid_t>) {
        lock.lock()
        defer { lock.unlock() }
        pidMemoryHistory = pidMemoryHistory.filter { activePIDs.contains($0.key) }
    }

    public func recentPoints(lastSeconds: TimeInterval) -> [TimeSeriesPoint] {
        lock.lock()
        defer { lock.unlock() }
        let cutoff = Date().addingTimeInterval(-lastSeconds)
        return points.filter { $0.timestamp >= cutoff }
    }
}
