import Foundation
import AppKit

public struct ProcessGroup: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let bundlePath: String?
    public let processes: [ProcessMetrics]

    public var totalMemoryBytes: UInt64 {
        processes.reduce(0) { $0 &+ $1.memoryFootprintBytes }
    }

    public var totalMemoryMB: Double {
        Double(totalMemoryBytes) / (1024.0 * 1024.0)
    }

    public var totalCPUPercent: Double {
        processes.reduce(0) { $0 + $1.cpuPercent }
    }

    public var totalEnergyImpact: Double {
        processes.reduce(0) { $0 + $1.energyImpactScore }
    }

    public var totalDiskWriteBytesPerSec: Double {
        processes.reduce(0) { $0 + $1.diskWriteBytesPerSec }
    }

    public var totalDiskWriteMBps: Double {
        totalDiskWriteBytesPerSec / (1024.0 * 1024.0)
    }

    public var totalDiskWriteBytes: UInt64 {
        processes.reduce(0) { $0 &+ $1.totalDiskWriteBytes }
    }

    public var totalNetBytesPerSec: Double {
        processes.reduce(0) { $0 + $1.netRxBytesPerSec + $1.netTxBytesPerSec }
    }

    public var totalNetMBps: Double {
        totalNetBytesPerSec / (1024.0 * 1024.0)
    }

    public var totalNetBytes: UInt64 {
        processes.reduce(0) { $0 &+ $1.totalNetRxBytes &+ $1.totalNetTxBytes }
    }

    public var isAllSystemCritical: Bool {
        processes.allSatisfy(\.isSystemCritical)
    }

    public var primaryProcess: ProcessMetrics {
        processes.max(by: { $0.memoryFootprintBytes < $1.memoryFootprintBytes }) ?? processes[0]
    }
}

public enum ProcessGroupingService {
    /// Extracts the outermost `.app` bundle path from an executable path
    /// (e.g. `/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper.app/...` -> `/Applications/Antigravity.app`).
    public static func appBundlePath(for executablePath: String) -> String? {
        guard !executablePath.isEmpty else { return nil }
        if let range = executablePath.range(of: ".app/") {
            return String(executablePath[..<executablePath.index(range.lowerBound, offsetBy: 4)])
        }
        if executablePath.hasSuffix(".app") {
            return executablePath
        }
        return nil
    }

    public static func groupKeyAndName(for proc: ProcessMetrics) -> (id: String, name: String, bundlePath: String?) {
        if let bundlePath = appBundlePath(for: proc.executablePath) {
            let appName = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
            return ("bundle:\(bundlePath)", appName.isEmpty ? proc.name : appName, bundlePath)
        }
        if proc.name.hasPrefix("com.apple.WebKit") {
            return ("webkit", "WebKit / Safari Content", nil)
        }
        return ("proc:\(proc.name)", proc.name, nil)
    }

    public static func groupProcesses(_ processes: [ProcessMetrics], sortBy: ProcessSortField) -> [ProcessGroup] {
        var buckets: [String: (name: String, bundlePath: String?, items: [ProcessMetrics])] = [:]

        for proc in processes {
            let (key, name, bundlePath) = groupKeyAndName(for: proc)
            if var existing = buckets[key] {
                existing.items.append(proc)
                buckets[key] = existing
            } else {
                buckets[key] = (name: name, bundlePath: bundlePath, items: [proc])
            }
        }

        let groups = buckets.map { key, value in
            let sortedChildren = sortProcesses(value.items, by: sortBy)
            return ProcessGroup(
                id: key,
                name: value.name,
                bundlePath: value.bundlePath,
                processes: sortedChildren
            )
        }

        return groups.sorted { a, b in
            switch sortBy {
            case .memory:
                return a.totalMemoryBytes > b.totalMemoryBytes
            case .cpu:
                return a.totalCPUPercent > b.totalCPUPercent
            case .energy:
                return a.totalEnergyImpact > b.totalEnergyImpact
            case .diskWrite:
                if abs(a.totalDiskWriteBytesPerSec - b.totalDiskWriteBytesPerSec) > 512 {
                    return a.totalDiskWriteBytesPerSec > b.totalDiskWriteBytesPerSec
                }
                return a.totalDiskWriteBytes > b.totalDiskWriteBytes
            case .network:
                if abs(a.totalNetBytesPerSec - b.totalNetBytesPerSec) > 512 {
                    return a.totalNetBytesPerSec > b.totalNetBytesPerSec
                }
                return a.totalNetBytes > b.totalNetBytes
            }
        }
    }

    public static func sortProcesses(_ processes: [ProcessMetrics], by sortBy: ProcessSortField) -> [ProcessMetrics] {
        processes.sorted { a, b in
            switch sortBy {
            case .memory:
                return a.memoryFootprintBytes > b.memoryFootprintBytes
            case .cpu:
                return a.cpuPercent > b.cpuPercent
            case .energy:
                return a.energyImpactScore > b.energyImpactScore
            case .diskWrite:
                if abs(a.diskWriteBytesPerSec - b.diskWriteBytesPerSec) > 512 {
                    return a.diskWriteBytesPerSec > b.diskWriteBytesPerSec
                }
                return a.totalDiskWriteBytes > b.totalDiskWriteBytes
            case .network:
                let aNet = a.netRxBytesPerSec + a.netTxBytesPerSec
                let bNet = b.netRxBytesPerSec + b.netTxBytesPerSec
                if abs(aNet - bNet) > 512 {
                    return aNet > bNet
                }
                return (a.totalNetRxBytes + a.totalNetTxBytes) > (b.totalNetRxBytes + b.totalNetTxBytes)
            }
        }
    }
}

@MainActor
public final class AppIconCache {
    public static let shared = AppIconCache()
    private var cache: [String: NSImage] = [:]

    private init() {}

    public func icon(for proc: ProcessMetrics) -> NSImage? {
        if let bundlePath = ProcessGroupingService.appBundlePath(for: proc.executablePath) {
            if let cached = cache[bundlePath] {
                return cached
            }
            let img = NSWorkspace.shared.icon(forFile: bundlePath)
            cache[bundlePath] = img
            return img
        }

        let key = proc.executablePath.isEmpty ? "pid:\(proc.pid)" : proc.executablePath
        if let cached = cache[key] {
            return cached
        }

        if let runningIcon = NSRunningApplication(processIdentifier: proc.pid)?.icon {
            cache[key] = runningIcon
            return runningIcon
        }

        if !proc.executablePath.isEmpty,
           FileManager.default.fileExists(atPath: proc.executablePath),
           proc.executablePath.hasPrefix("/Applications") || proc.executablePath.hasPrefix("/System/Applications") {
            let img = NSWorkspace.shared.icon(forFile: proc.executablePath)
            cache[key] = img
            return img
        }

        return nil
    }

    public func icon(for group: ProcessGroup) -> NSImage? {
        if let bundlePath = group.bundlePath {
            if let cached = cache[bundlePath] {
                return cached
            }
            let img = NSWorkspace.shared.icon(forFile: bundlePath)
            cache[bundlePath] = img
            return img
        }
        return icon(for: group.primaryProcess)
    }
}
