import Foundation
import SwiftUI
import Combine

public struct CleanupCategory: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let icon: String
    public let paths: [String]
    public let excludedSubpaths: [String]
    public var sizeBytes: Int64 = 0
    public var isSelected: Bool = true
    public var isInstallersOnly: Bool = false

    public init(
        id: String,
        name: String,
        description: String,
        icon: String,
        paths: [String],
        excludedSubpaths: [String] = [],
        sizeBytes: Int64 = 0,
        isSelected: Bool = true,
        isInstallersOnly: Bool = false
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.icon = icon
        self.paths = paths
        self.excludedSubpaths = excludedSubpaths
        self.sizeBytes = sizeBytes
        self.isSelected = isSelected
        self.isInstallersOnly = isInstallersOnly
    }
}

private struct WeakCleanupRef: @unchecked Sendable {
    weak var value: CleanupManager?
}

@MainActor
public final class CleanupManager: ObservableObject {
    @Published public var categories: [CleanupCategory] = [
        CleanupCategory(
            id: "downloads_installers",
            name: "Downloads & Installers",
            description: "Installer archives (.dmg, .pkg, .zip, .tar.gz, .tgz) in ~/Downloads",
            icon: "arrow.down.doc.fill",
            paths: ["~/Downloads"],
            isInstallersOnly: true
        ),
        CleanupCategory(
            id: "user_caches",
            name: "User Application Caches",
            description: "General application caches in ~/Library/Caches (excluding package manager caches)",
            icon: "folder.fill.badge.gearshape",
            paths: ["~/Library/Caches"],
            excludedSubpaths: ["~/Library/Caches/Homebrew", "~/Library/Caches/pip"]
        ),
        CleanupCategory(
            id: "package_manager_caches",
            name: "Package Manager Caches",
            description: "Caches for Homebrew, pip, npm, and cargo",
            icon: "shippingbox.fill",
            paths: [
                "~/Library/Caches/Homebrew",
                "~/Library/Caches/pip",
                "~/.cache/pip",
                "~/.npm/_cacache",
                "~/.cargo/registry/cache"
            ]
        ),
        CleanupCategory(
            id: "xcode_derived_data",
            name: "Xcode Derived Data",
            description: "Build artifacts and intermediate indexes in ~/Library/Developer/Xcode/DerivedData",
            icon: "hammer.fill",
            paths: ["~/Library/Developer/Xcode/DerivedData"]
        ),
        CleanupCategory(
            id: "user_logs",
            name: "User & Diagnostic Logs",
            description: "Application and diagnostic logs in ~/Library/Logs",
            icon: "doc.text.fill",
            paths: ["~/Library/Logs"]
        ),
        CleanupCategory(
            id: "system_caches",
            name: "System Caches",
            description: "System-wide application caches in /Library/Caches",
            icon: "internaldrive.fill",
            paths: ["/Library/Caches"],
            isSelected: false
        ),
        CleanupCategory(
            id: "system_tmp",
            name: "System Temp Directory",
            description: "Temporary user files in /tmp",
            icon: "clock.arrow.circlepath",
            paths: ["/tmp"],
            isSelected: false
        )
    ]

    @Published public var isScanning: Bool = false
    @Published public var isCleaning: Bool = false
    @Published public var hasScannedOnce: Bool = false
    @Published public var statusMessage: String = "Ready to scan reclaimable disk space."
    @Published public var logs: String = ""
    @Published public var lastReclaimedBytes: Int64 = 0

    nonisolated private static let installerExtensions: Set<String> = ["dmg", "pkg", "zip", "tar", "gz", "tgz", "iso"]

    public init() {}

    public var totalSelectedBytes: Int64 {
        categories.filter(\.isSelected).reduce(0) { $0 + $1.sizeBytes }
    }

    public var totalScannedBytes: Int64 {
        categories.reduce(0) { $0 + $1.sizeBytes }
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    public func appendLog(_ message: String) {
        let timestamp = Date().formatted(date: .omitted, time: .standard)
        logs += "[\(timestamp)] \(message)\n"
    }

    public func scan() {
        guard !isScanning && !isCleaning else { return }
        isScanning = true
        statusMessage = "Scanning disk categories..."
        logs = ""
        appendLog("Starting disk cleanup scan across \(categories.count) categories...")

        let snapshotCategories = categories

        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var updatedSizes: [String: Int64] = [:]

            for cat in snapshotCategories {
                let excludedURLs = Self.resolvedURLs(from: cat.excludedSubpaths)
                var catSize: Int64 = 0
                for pathStr in cat.paths {
                    let expanded = NSString(string: pathStr).expandingTildeInPath
                    let url = URL(fileURLWithPath: expanded).standardizedFileURL
                    catSize += Self.calculateSize(
                        of: url,
                        isInstallersOnly: cat.isInstallersOnly,
                        excludedURLs: excludedURLs,
                        fm: fm
                    )
                }
                updatedSizes[cat.id] = catSize
                let capturedSize = catSize
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if let idx = self.categories.firstIndex(where: { $0.id == cat.id }) {
                        self.categories[idx].sizeBytes = capturedSize
                    }
                    self.appendLog("Scanned \(cat.name): \(Self.formatBytes(capturedSize))")
                }
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isScanning = false
                self.hasScannedOnce = true
                let totalStr = Self.formatBytes(self.totalScannedBytes)
                self.statusMessage = "Scan complete — \(totalStr) reclaimable."
                self.appendLog("Scan finished. Total reclaimable space found: \(totalStr).")
            }
        }
    }

    public func cleanSelected(onComplete: (@MainActor () async -> Void)? = nil) {
        guard !isScanning && !isCleaning else { return }
        let selectedCategories = categories.filter { $0.isSelected && $0.sizeBytes > 0 }
        guard !selectedCategories.isEmpty else { return }

        isCleaning = true
        let expectedBytes = totalSelectedBytes
        statusMessage = "Cleaning \(selectedCategories.count) selected categories..."
        appendLog("Starting cleanup of \(selectedCategories.count) categories (\(Self.formatBytes(expectedBytes)))...")

        let weakRef = WeakCleanupRef(value: self)
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var deletedFilesCount = 0
            var errorCount = 0

            for cat in selectedCategories {
                let excludedURLs = Self.resolvedURLs(from: cat.excludedSubpaths)
                await MainActor.run {
                    weakRef.value?.appendLog("Cleaning category: \(cat.name)...")
                }

                for pathStr in cat.paths {
                    let expanded = NSString(string: pathStr).expandingTildeInPath
                    let url = URL(fileURLWithPath: expanded).standardizedFileURL

                    if cat.isInstallersOnly {
                        let (removed, errs) = await Self.cleanInstallers(in: url, fm: fm) { msg in
                            Task { @MainActor in
                                weakRef.value?.appendLog(msg)
                            }
                        }
                        deletedFilesCount += removed
                        errorCount += errs
                    } else {
                        let (removed, errs) = await Self.cleanDirectoryContents(
                            at: url,
                            excludedURLs: excludedURLs,
                            fm: fm
                        ) { msg in
                            Task { @MainActor in
                                weakRef.value?.appendLog(msg)
                            }
                        }
                        deletedFilesCount += removed
                        errorCount += errs
                    }
                }

                // Re-measure remaining size after cleanup
                var remainingSize: Int64 = 0
                for pathStr in cat.paths {
                    let expanded = NSString(string: pathStr).expandingTildeInPath
                    let url = URL(fileURLWithPath: expanded).standardizedFileURL
                    remainingSize += Self.calculateSize(
                        of: url,
                        isInstallersOnly: cat.isInstallersOnly,
                        excludedURLs: excludedURLs,
                        fm: fm
                    )
                }
                let finalRemaining = remainingSize

                await MainActor.run {
                    guard let strongSelf = weakRef.value else { return }
                    if let idx = strongSelf.categories.firstIndex(where: { $0.id == cat.id }) {
                        strongSelf.categories[idx].sizeBytes = finalRemaining
                    }
                }
            }

            let finalDeletedCount = deletedFilesCount
            let finalErrorCount = errorCount

            await MainActor.run {
                guard let strongSelf = weakRef.value else { return }
                strongSelf.isCleaning = false
                strongSelf.lastReclaimedBytes = expectedBytes
                strongSelf.statusMessage = "Cleanup complete — removed \(finalDeletedCount) items."
                strongSelf.appendLog("Cleanup complete: \(finalDeletedCount) items removed (\(finalErrorCount) protected/skipped items).")
            }

            if let onComplete {
                await onComplete()
            }
        }
    }

    nonisolated private static func resolvedURLs(from paths: [String]) -> [URL] {
        paths.map { pathStr in
            let expanded = NSString(string: pathStr).expandingTildeInPath
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
    }

    nonisolated public static func isPathExcluded(_ candidateURL: URL, excludedURLs: [URL]) -> Bool {
        let candidatePath = candidateURL.standardizedFileURL.path
        return excludedURLs.contains { ex in
            let exPath = ex.standardizedFileURL.path
            return candidatePath == exPath || candidatePath.hasPrefix(exPath + "/")
        }
    }

    nonisolated private static func isAncestorOfExcluded(_ candidateURL: URL, excludedURLs: [URL]) -> Bool {
        let candidatePath = candidateURL.standardizedFileURL.path
        return excludedURLs.contains { ex in
            let exPath = ex.standardizedFileURL.path
            return exPath.hasPrefix(candidatePath + "/")
        }
    }

    nonisolated private static func isInstallerFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".tar.gz") { return true }
        let ext = url.pathExtension.lowercased()
        return installerExtensions.contains(ext)
    }

    nonisolated public static func calculateSize(
        of url: URL,
        isInstallersOnly: Bool,
        excludedURLs: [URL] = [],
        fm: FileManager = .default
    ) -> Int64 {
        if isPathExcluded(url, excludedURLs: excludedURLs) { return 0 }

        var total: Int64 = 0
        var isDir: ObjCBool = false

        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }

        if !isDir.boolValue {
            if isInstallersOnly && !isInstallerFile(url) { return 0 }
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? Int64) ?? 0
        }

        if isInstallersOnly {
            // Only inspect top-level installer archives in ~/Downloads
            guard let items = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.fileSizeKey, .totalFileAllocatedSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { return 0 }

            for item in items where isInstallerFile(item) && !isPathExcluded(item, excludedURLs: excludedURLs) {
                let attrs = try? fm.attributesOfItem(atPath: item.path)
                total += (attrs?[.size] as? Int64) ?? 0
            }
            return total
        }

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        for case let fileURL as URL in enumerator {
            if isPathExcluded(fileURL, excludedURLs: excludedURLs) {
                enumerator.skipDescendants()
                continue
            }
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
            total += (attrs?[.size] as? Int64) ?? 0
        }
        return total
    }

    nonisolated private static func cleanInstallers(
        in url: URL,
        fm: FileManager,
        log: @Sendable (String) -> Void
    ) async -> (removed: Int, errors: Int) {
        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return (0, 0) }

        var removed = 0
        var errors = 0

        for item in contents where isInstallerFile(item) {
            do {
                try fm.removeItem(at: item)
                removed += 1
                log("Deleted installer: \(item.lastPathComponent)")
            } catch {
                errors += 1
                log("Skipped \(item.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (removed, errors)
    }

    nonisolated public static func cleanDirectoryContents(
        at url: URL,
        excludedURLs: [URL] = [],
        fm: FileManager = .default,
        log: @Sendable (String) -> Void
    ) async -> (removed: Int, errors: Int) {
        if isPathExcluded(url, excludedURLs: excludedURLs) { return (0, 0) }
        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return (0, 0) }

        var removed = 0
        var errors = 0
        let currentUID = getuid()

        for item in contents {
            if isPathExcluded(item, excludedURLs: excludedURLs) {
                continue
            }
            if isAncestorOfExcluded(item, excludedURLs: excludedURLs) {
                let (subRemoved, subErrors) = await cleanDirectoryContents(
                    at: item,
                    excludedURLs: excludedURLs,
                    fm: fm,
                    log: log
                )
                removed += subRemoved
                errors += subErrors
                continue
            }
            // In /tmp or /private/tmp, only remove files owned by the current user
            if url.path == "/tmp" || url.path == "/private/tmp" {
                if let attrs = try? fm.attributesOfItem(atPath: item.path),
                   let ownerID = attrs[.ownerAccountID] as? NSNumber,
                   ownerID.uint32Value != currentUID {
                    continue
                }
            }
            do {
                try fm.removeItem(at: item)
                removed += 1
                log("Removed: \(item.path)")
            } catch {
                errors += 1
            }
        }
        return (removed, errors)
    }
}
