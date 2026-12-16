import Foundation

public enum MemoryPressureLevel: String, Codable, Sendable {
    case normal = "Normal"
    case warning = "Warning"
    case critical = "Critical"
}

public struct MemorySystemMetrics: Sendable, Hashable {
    public let totalRAMBytes: UInt64
    public let usedRAMBytes: UInt64
    public let activeBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let freeBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let pressureLevel: MemoryPressureLevel

    public init(
        totalRAMBytes: UInt64,
        usedRAMBytes: UInt64,
        activeBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        freeBytes: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        pressureLevel: MemoryPressureLevel
    ) {
        self.totalRAMBytes = totalRAMBytes
        self.usedRAMBytes = usedRAMBytes
        self.activeBytes = activeBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.freeBytes = freeBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressureLevel = pressureLevel
    }

    public var usagePercentage: Double {
        guard totalRAMBytes > 0 else { return 0 }
        return (Double(usedRAMBytes) / Double(totalRAMBytes)) * 100.0
    }

    public var usedGB: Double {
        Double(usedRAMBytes) / (1024 * 1024 * 1024)
    }

    public var totalGB: Double {
        Double(totalRAMBytes) / (1024 * 1024 * 1024)
    }

    public var swapUsedGB: Double {
        Double(swapUsedBytes) / (1024 * 1024 * 1024)
    }
}

public struct StorageSystemMetrics: Sendable, Hashable {
    public let volumeName: String
    public let totalDiskBytes: UInt64
    public let availableDiskBytes: UInt64
    public let usedDiskBytes: UInt64
    public let aggregateReadBytesPerSec: Double
    public let aggregateWriteBytesPerSec: Double

    public init(
        volumeName: String,
        totalDiskBytes: UInt64,
        availableDiskBytes: UInt64,
        usedDiskBytes: UInt64,
        aggregateReadBytesPerSec: Double,
        aggregateWriteBytesPerSec: Double
    ) {
        self.volumeName = volumeName
        self.totalDiskBytes = totalDiskBytes
        self.availableDiskBytes = availableDiskBytes
        self.usedDiskBytes = usedDiskBytes
        self.aggregateReadBytesPerSec = aggregateReadBytesPerSec
        self.aggregateWriteBytesPerSec = aggregateWriteBytesPerSec
    }

    public var freePercentage: Double {
        guard totalDiskBytes > 0 else { return 100.0 }
        return (Double(availableDiskBytes) / Double(totalDiskBytes)) * 100.0
    }

    public var usedPercentage: Double {
        100.0 - freePercentage
    }

    public var availableGB: Double {
        Double(availableDiskBytes) / (1024 * 1024 * 1024)
    }

    public var totalGB: Double {
        Double(totalDiskBytes) / (1024 * 1024 * 1024)
    }
}

public struct NetworkSystemMetrics: Sendable, Hashable {
    public let primaryInterface: String
    public let isConnected: Bool
    public let rxBytesPerSec: Double
    public let txBytesPerSec: Double
    public let totalRxBytes: UInt64
    public let totalTxBytes: UInt64
    public let packetErrorsPerSec: Double
    public let retransmitRatePercent: Double

    public init(
        primaryInterface: String,
        isConnected: Bool,
        rxBytesPerSec: Double,
        txBytesPerSec: Double,
        totalRxBytes: UInt64,
        totalTxBytes: UInt64,
        packetErrorsPerSec: Double,
        retransmitRatePercent: Double
    ) {
        self.primaryInterface = primaryInterface
        self.isConnected = isConnected
        self.rxBytesPerSec = rxBytesPerSec
        self.txBytesPerSec = txBytesPerSec
        self.totalRxBytes = totalRxBytes
        self.totalTxBytes = totalTxBytes
        self.packetErrorsPerSec = packetErrorsPerSec
        self.retransmitRatePercent = retransmitRatePercent
    }

    public var rxMBps: Double {
        rxBytesPerSec / (1024 * 1024)
    }

    public var txMBps: Double {
        txBytesPerSec / (1024 * 1024)
    }
}

public struct BatterySystemMetrics: Sendable, Hashable {
    public let hasBattery: Bool
    public let isCharging: Bool
    public let isPluggedIn: Bool
    public let chargePercent: Double
    public let healthPercent: Double
    public let cycleCount: Int
    public let dischargeWatts: Double
    public let timeRemainingMinutes: Int?
    public let thermalState: ProcessInfo.ThermalState
    public let totalCPUUsagePercent: Double

    public init(
        hasBattery: Bool,
        isCharging: Bool,
        isPluggedIn: Bool,
        chargePercent: Double,
        healthPercent: Double,
        cycleCount: Int,
        dischargeWatts: Double,
        timeRemainingMinutes: Int?,
        thermalState: ProcessInfo.ThermalState,
        totalCPUUsagePercent: Double
    ) {
        self.hasBattery = hasBattery
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.chargePercent = chargePercent
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.dischargeWatts = dischargeWatts
        self.timeRemainingMinutes = timeRemainingMinutes
        self.thermalState = thermalState
        self.totalCPUUsagePercent = totalCPUUsagePercent
    }

    public var thermalStateLabel: String {
        switch thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}

public struct SystemSnapshot: Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let memory: MemorySystemMetrics
    public let storage: StorageSystemMetrics
    public let network: NetworkSystemMetrics
    public let battery: BatterySystemMetrics
    public let processes: [ProcessMetrics]

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        memory: MemorySystemMetrics,
        storage: StorageSystemMetrics,
        network: NetworkSystemMetrics,
        battery: BatterySystemMetrics,
        processes: [ProcessMetrics]
    ) {
        self.id = id
        self.timestamp = timestamp
        self.memory = memory
        self.storage = storage
        self.network = network
        self.battery = battery
        self.processes = processes
    }
}
