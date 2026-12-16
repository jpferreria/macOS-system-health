import Foundation

public struct ThresholdConfig: Codable, Equatable, Sendable {
    // Polling & General
    public var pollingIntervalSeconds: Double
    public var sustainedBreachTicksRequired: Int
    public var enablePushNotifications: Bool
    public var notificationCooldownSeconds: Double

    // Memory Thresholds
    public var processMemoryWarningMB: Double
    public var processMemoryCriticalMB: Double
    public var processMemoryGrowthCriticalMBPerMin: Double
    public var swapUsageCriticalGB: Double

    // Storage Thresholds
    public var diskFreeWarningPercent: Double
    public var diskFreeCriticalPercent: Double
    public var processDiskWriteCriticalMBps: Double

    // Network Thresholds
    public var processNetRxCriticalMBps: Double
    public var processNetTxCriticalMBps: Double
    public var tcpRetransmitCriticalPerSec: Double

    // Battery & Energy Thresholds
    public var batteryLowWarningPercent: Double
    public var batteryLowCriticalPercent: Double
    public var batteryDischargeCriticalWatts: Double
    public var processCPUOnBatteryCriticalPercent: Double
    public var processEnergyScoreCritical: Double
    public var batteryHealthWarningPercent: Double

    // Alert Allowlist, Snoozes & UX/Safety Preferences
    public var ignoredProcessNames: [String]
    public var snoozedRules: [String: Date]
    public var confirmDestructiveActions: Bool
    public var hideDockWhenClosed: Bool

    public init(
        pollingIntervalSeconds: Double,
        sustainedBreachTicksRequired: Int,
        enablePushNotifications: Bool,
        notificationCooldownSeconds: Double,
        processMemoryWarningMB: Double,
        processMemoryCriticalMB: Double,
        processMemoryGrowthCriticalMBPerMin: Double,
        swapUsageCriticalGB: Double,
        diskFreeWarningPercent: Double,
        diskFreeCriticalPercent: Double,
        processDiskWriteCriticalMBps: Double,
        processNetRxCriticalMBps: Double,
        processNetTxCriticalMBps: Double,
        tcpRetransmitCriticalPerSec: Double,
        batteryLowWarningPercent: Double,
        batteryLowCriticalPercent: Double,
        batteryDischargeCriticalWatts: Double,
        processCPUOnBatteryCriticalPercent: Double,
        processEnergyScoreCritical: Double,
        batteryHealthWarningPercent: Double,
        ignoredProcessNames: [String] = [],
        snoozedRules: [String: Date] = [:],
        confirmDestructiveActions: Bool = true,
        hideDockWhenClosed: Bool = false
    ) {
        self.pollingIntervalSeconds = pollingIntervalSeconds
        self.sustainedBreachTicksRequired = sustainedBreachTicksRequired
        self.enablePushNotifications = enablePushNotifications
        self.notificationCooldownSeconds = notificationCooldownSeconds
        self.processMemoryWarningMB = processMemoryWarningMB
        self.processMemoryCriticalMB = processMemoryCriticalMB
        self.processMemoryGrowthCriticalMBPerMin = processMemoryGrowthCriticalMBPerMin
        self.swapUsageCriticalGB = swapUsageCriticalGB
        self.diskFreeWarningPercent = diskFreeWarningPercent
        self.diskFreeCriticalPercent = diskFreeCriticalPercent
        self.processDiskWriteCriticalMBps = processDiskWriteCriticalMBps
        self.processNetRxCriticalMBps = processNetRxCriticalMBps
        self.processNetTxCriticalMBps = processNetTxCriticalMBps
        self.tcpRetransmitCriticalPerSec = tcpRetransmitCriticalPerSec
        self.batteryLowWarningPercent = batteryLowWarningPercent
        self.batteryLowCriticalPercent = batteryLowCriticalPercent
        self.batteryDischargeCriticalWatts = batteryDischargeCriticalWatts
        self.processCPUOnBatteryCriticalPercent = processCPUOnBatteryCriticalPercent
        self.processEnergyScoreCritical = processEnergyScoreCritical
        self.batteryHealthWarningPercent = batteryHealthWarningPercent
        self.ignoredProcessNames = ignoredProcessNames
        self.snoozedRules = snoozedRules
        self.confirmDestructiveActions = confirmDestructiveActions
        self.hideDockWhenClosed = hideDockWhenClosed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.pollingIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .pollingIntervalSeconds) ?? d.pollingIntervalSeconds
        self.sustainedBreachTicksRequired = try c.decodeIfPresent(Int.self, forKey: .sustainedBreachTicksRequired) ?? d.sustainedBreachTicksRequired
        self.enablePushNotifications = try c.decodeIfPresent(Bool.self, forKey: .enablePushNotifications) ?? d.enablePushNotifications
        self.notificationCooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .notificationCooldownSeconds) ?? d.notificationCooldownSeconds
        self.processMemoryWarningMB = try c.decodeIfPresent(Double.self, forKey: .processMemoryWarningMB) ?? d.processMemoryWarningMB
        self.processMemoryCriticalMB = try c.decodeIfPresent(Double.self, forKey: .processMemoryCriticalMB) ?? d.processMemoryCriticalMB
        self.processMemoryGrowthCriticalMBPerMin = try c.decodeIfPresent(Double.self, forKey: .processMemoryGrowthCriticalMBPerMin) ?? d.processMemoryGrowthCriticalMBPerMin
        self.swapUsageCriticalGB = try c.decodeIfPresent(Double.self, forKey: .swapUsageCriticalGB) ?? d.swapUsageCriticalGB
        self.diskFreeWarningPercent = try c.decodeIfPresent(Double.self, forKey: .diskFreeWarningPercent) ?? d.diskFreeWarningPercent
        self.diskFreeCriticalPercent = try c.decodeIfPresent(Double.self, forKey: .diskFreeCriticalPercent) ?? d.diskFreeCriticalPercent
        self.processDiskWriteCriticalMBps = try c.decodeIfPresent(Double.self, forKey: .processDiskWriteCriticalMBps) ?? d.processDiskWriteCriticalMBps
        self.processNetRxCriticalMBps = try c.decodeIfPresent(Double.self, forKey: .processNetRxCriticalMBps) ?? d.processNetRxCriticalMBps
        self.processNetTxCriticalMBps = try c.decodeIfPresent(Double.self, forKey: .processNetTxCriticalMBps) ?? d.processNetTxCriticalMBps
        self.tcpRetransmitCriticalPerSec = try c.decodeIfPresent(Double.self, forKey: .tcpRetransmitCriticalPerSec) ?? d.tcpRetransmitCriticalPerSec
        self.batteryLowWarningPercent = try c.decodeIfPresent(Double.self, forKey: .batteryLowWarningPercent) ?? d.batteryLowWarningPercent
        self.batteryLowCriticalPercent = try c.decodeIfPresent(Double.self, forKey: .batteryLowCriticalPercent) ?? d.batteryLowCriticalPercent
        self.batteryDischargeCriticalWatts = try c.decodeIfPresent(Double.self, forKey: .batteryDischargeCriticalWatts) ?? d.batteryDischargeCriticalWatts
        self.processCPUOnBatteryCriticalPercent = try c.decodeIfPresent(Double.self, forKey: .processCPUOnBatteryCriticalPercent) ?? d.processCPUOnBatteryCriticalPercent
        self.processEnergyScoreCritical = try c.decodeIfPresent(Double.self, forKey: .processEnergyScoreCritical) ?? d.processEnergyScoreCritical
        self.batteryHealthWarningPercent = try c.decodeIfPresent(Double.self, forKey: .batteryHealthWarningPercent) ?? d.batteryHealthWarningPercent
        self.ignoredProcessNames = try c.decodeIfPresent([String].self, forKey: .ignoredProcessNames) ?? d.ignoredProcessNames
        self.snoozedRules = try c.decodeIfPresent([String: Date].self, forKey: .snoozedRules) ?? d.snoozedRules
        self.confirmDestructiveActions = try c.decodeIfPresent(Bool.self, forKey: .confirmDestructiveActions) ?? d.confirmDestructiveActions
        self.hideDockWhenClosed = try c.decodeIfPresent(Bool.self, forKey: .hideDockWhenClosed) ?? d.hideDockWhenClosed
    }

    public static let `default` = ThresholdConfig(
        pollingIntervalSeconds: 2.5,
        sustainedBreachTicksRequired: 2,
        enablePushNotifications: true,
        notificationCooldownSeconds: 300,
        processMemoryWarningMB: 2048,        // 2 GB
        processMemoryCriticalMB: 4096,       // 4 GB
        processMemoryGrowthCriticalMBPerMin: 500, // +500 MB/min leak
        swapUsageCriticalGB: 6.0,            // 6 GB swap
        diskFreeWarningPercent: 15.0,
        diskFreeCriticalPercent: 5.0,
        processDiskWriteCriticalMBps: 80.0,  // 80 MB/s sustained writes
        processNetRxCriticalMBps: 45.0,      // 45 MB/s download
        processNetTxCriticalMBps: 15.0,      // 15 MB/s upload
        tcpRetransmitCriticalPerSec: 25.0,
        batteryLowWarningPercent: 20.0,
        batteryLowCriticalPercent: 10.0,
        batteryDischargeCriticalWatts: 25.0,
        processCPUOnBatteryCriticalPercent: 120.0,
        processEnergyScoreCritical: 150.0,
        batteryHealthWarningPercent: 80.0,
        ignoredProcessNames: [],
        snoozedRules: [:],
        confirmDestructiveActions: true,
        hideDockWhenClosed: false
    )

    public func isProcessIgnored(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ignoredProcessNames.contains { $0.lowercased() == lower }
    }

    public func isRuleSnoozed(_ ruleId: String, now: Date = Date()) -> Bool {
        guard let expiry = snoozedRules[ruleId] else { return false }
        return expiry > now
    }

    public mutating func pruneExpiredSnoozes(now: Date = Date()) {
        snoozedRules = snoozedRules.filter { $0.value > now }
    }

    private static let storageKey = "CritMonitor.ThresholdConfig.v1"

    public static func load() -> ThresholdConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              var decoded = try? JSONDecoder().decode(ThresholdConfig.self, from: data) else {
            return .default
        }
        decoded.pruneExpiredSnoozes()
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
