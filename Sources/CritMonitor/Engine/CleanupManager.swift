import Foundation
import SwiftUI
import Combine

public struct CleanupItemPreview: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let sizeBytes: Int64
    public let isDirectory: Bool

    public init(
        id: String,
        name: String,
        path: String,
        sizeBytes: Int64,
        isDirectory: Bool
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.isDirectory = isDirectory
    }
}

public struct CleanupCategory: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let icon: String
    public let paths: [String]
    public let excludedSubpaths: [String]
    public var sizeBytes: Int64 = 0
    public var topItems: [CleanupItemPreview] = []
    public var isSelected: Bool = true
    public var isInstallersOnly: Bool = false
    public let isOptInByDefault: Bool

    public init(
        id: String,
        name: String,
        description: String,
        icon: String,
        paths: [String],
        excludedSubpaths: [String] = [],
        sizeBytes: Int64 = 0,
        topItems: [CleanupItemPreview] = [],
        isSelected: Bool = true,
        isInstallersOnly: Bool = false,
        isOptInByDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.icon = icon
        self.paths = paths
        self.excludedSubpaths = excludedSubpaths
        self.sizeBytes = sizeBytes
        self.topItems = topItems
        self.isSelected = isSelected
        self.isInstallersOnly = isInstallersOnly
        self.isOptInByDefault = isOptInByDefault
    }
}

private struct WeakCleanupRef: @unchecked Sendable {
    weak var value: CleanupManager?
}

@MainActor
public final class CleanupManager: ObservableObject {
    private static let moveDownloadsToTrashKey = "CritMonitor.Cleanup.MoveDownloadsToTrash"

    @Published public var categories: [CleanupCategory] = [
        CleanupCategory(
            id: "downloads_installers",
            name: "Downloads & Installers",
            description: "Installer archives (.dmg, .pkg, .zip, .tar.gz, .tgz, .iso) in ~/Downloads",
            icon: "arrow.down.doc.fill",
            paths: ["~/Downloads"],
            isSelected: true,
            isInstallersOnly: true,
            isOptInByDefault: false
        ),
        CleanupCategory(
            id: "user_caches",
            name: "User Application Caches",
            description: "General application caches in ~/Library/Caches (excluding specialized caches below)",
            icon: "folder.fill.badge.gearshape",
            paths: ["~/Library/Caches"],
            excludedSubpaths: [
                "~/Library/Caches/Homebrew",
                "~/Library/Caches/pip",
                "~/Library/Caches/uv",
                "~/Library/Caches/pnpm",
                "~/Library/Caches/Yarn",
                "~/Library/Caches/com.docker.docker",
                "~/Library/Caches/dev.orbstack.OrbStack"
            ]
        ),
        CleanupCategory(
            id: "package_manager_caches",
            name: "Package Manager Caches",
            description: "Caches for Homebrew, pip, uv, npm, pnpm, Yarn, and Cargo",
            icon: "shippingbox.fill",
            paths: [
                "~/Library/Caches/Homebrew",
                "~/Library/Caches/pip",
                "~/.cache/pip",
                "~/.cache/uv",
                "~/Library/Caches/uv",
                "~/.npm/_cacache",
                "~/Library/Caches/pnpm",
                "~/.pnpm-store",
                "~/Library/Caches/Yarn",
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
            id: "jvm_build_caches",
            name: "Gradle & Maven Caches",
            description: "Downloaded JVM dependencies and build caches in ~/.gradle and ~/.m2",
            icon: "cup.and.saucer.fill",
            paths: ["~/.gradle/caches", "~/.m2/repository"],
            isSelected: false,
            isOptInByDefault: true
        ),
        CleanupCategory(
            id: "xcode_simulators",
            name: "iOS / Xcode Simulator Caches",
            description: "Simulator dyld caches and runtime logs in CoreSimulator",
            icon: "iphone.gen3",
            paths: [
                "~/Library/Developer/CoreSimulator/Caches",
                "~/Library/Logs/CoreSimulator"
            ],
            isSelected: false,
            isOptInByDefault: true
        ),
        CleanupCategory(
            id: "docker_caches",
            name: "Docker & OrbStack Caches",
            description: "Container runtime caches and logs (does not delete active volumes)",
            icon: "shippingbox.and.arrow.backward.fill",
            paths: [
                "~/Library/Caches/com.docker.docker",
                "~/Library/Containers/com.docker.docker/Data/log",
                "~/.docker/buildx/activity",
                "~/Library/Caches/dev.orbstack.OrbStack"
            ],
            isSelected: false,
            isOptInByDefault: true
        ),
        CleanupCategory(
            id: "macos_trash",
            name: "macOS Trash",
            description: "Items currently sitting in ~/.Trash",
            icon: "trash.fill",
            paths: ["~/.Trash"],
            isSelected: false,
            isOptInByDefault: true
        ),
        CleanupCategory(
            id: "system_caches",
            name: "System Caches",
            description: "System-wide application caches in /Library/Caches",
            icon: "internaldrive.fill",
            paths: ["/Library/Caches"],
            isSelected: false,
            isOptInByDefault: true
        ),
        CleanupCategory(
            id: "system_tmp",
            name: "System Temp Directory",
            description: "Temporary user files in /tmp",
            icon: "clock.arrow.circlepath",
            paths: ["/tmp"],
            isSelected: false,
            isOptInByDefault: true
        )
    ]

    @Published public var isScanning: Bool = false
    @Published public var isCleaning: Bool = false
    @Published public var hasScannedOnce: Bool = false
    @Published public var statusMessage: String = "Ready to scan reclaimable disk space."
    @Published public var logs: String = ""
    @Published public var lastReclaimedBytes: Int64 = 0
    @Published public var expandedCategoryIDs: Set<String> = []
    @Published public var moveDownloadsToTrash: Bool {
        didSet {
            UserDefaults.standard.set(moveDownloadsToTrash, forKey: Self.moveDownloadsToTrashKey)
        }
    }

    nonisolated private static let installerExtensions: Set<String> = ["dmg", "pkg", "zip", "tar", "gz", "tgz", "iso"]

    public init() {
        self.moveDownloadsToTrash = (UserDefaults.standard.object(forKey: Self.moveDownloadsToTrashKey) as? Bool) ?? true
    }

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
        let weakRef = WeakCleanupRef(value: self)

        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default

            for cat in snapshotCategories {
                let excludedURLs = Self.effectiveExcludedURLs(for: cat, allCategories: snapshotCategories)
                var catSize: Int64 = 0
                var allPreviews: [CleanupItemPreview] = []

                for pathStr in cat.paths {
                    let expanded = NSString(string: pathStr).expandingTildeInPath
                    let url = URL(fileURLWithPath: expanded).standardizedFileURL
                    let (pathSize, previews) = Self.scanCategoryItems(
                        at: url,
                        isInstallersOnly: cat.isInstallersOnly,
                        excludedURLs: excludedURLs,
                        maxPreviewItems: 15,
                        fm: fm
                    )
                    catSize += pathSize
                    allPreviews.append(contentsOf: previews)
                }

                let topPreviews = Array(allPreviews.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(15))
                let capturedSize = catSize
                await MainActor.run {
                    guard let strongSelf = weakRef.value else { return }
                    if let idx = strongSelf.categories.firstIndex(where: { $0.id == cat.id }) {
                        strongSelf.categories[idx].sizeBytes = capturedSize
                        strongSelf.categories[idx].topItems = topPreviews
                    }
                    strongSelf.appendLog("Scanned \(cat.name): \(Self.formatBytes(capturedSize)) (\(topPreviews.count) previewed)")
                }
            }

            await MainActor.run {
                guard let strongSelf = weakRef.value else { return }
                strongSelf.isScanning = false
                strongSelf.hasScannedOnce = true
                let totalStr = Self.formatBytes(strongSelf.totalScannedBytes)
                strongSelf.statusMessage = "Scan complete — \(totalStr) reclaimable."
                strongSelf.appendLog("Scan finished. Total reclaimable space found: \(totalStr).")
            }
        }
    }

    public func cleanSelected(onComplete: (@MainActor () async -> Void)? = nil) {
        guard !isScanning && !isCleaning else { return }
        let selectedCategories = categories.filter { $0.isSelected && $0.sizeBytes > 0 }
        guard !selectedCategories.isEmpty else { return }

        let allCategories = categories
        let useTrash = moveDownloadsToTrash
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
                let excludedURLs = Self.effectiveExcludedURLs(for: cat, allCategories: allCategories)
                await MainActor.run {
                    weakRef.value?.appendLog("Cleaning category: \(cat.name)...")
                }

                for pathStr in cat.paths {
                    let expanded = NSString(string: pathStr).expandingTildeInPath
                    let url = URL(fileURLWithPath: expanded).standardizedFileURL

                    if cat.isInstallersOnly {
                        let (removed, errs) = await Self.cleanInstallers(in: url, moveToTrash: useTrash, fm: fm) { msg in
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

                // Re-measure remaining size & previews after cleanup
                var remainingSize: Int64 = 0
                var remainingPreviews: [CleanupItemPreview] = []
                for pathStr in cat.paths {
                    let expanded = NSString(string: pathStr).expandingTildeInPath
                    let url = URL(fileURLWithPath: expanded).standardizedFileURL
                    let (sz, previews) = Self.scanCategoryItems(
                        at: url,
                        isInstallersOnly: cat.isInstallersOnly,
                        excludedURLs: excludedURLs,
                        maxPreviewItems: 15,
                        fm: fm
                    )
                    remainingSize += sz
                    remainingPreviews.append(contentsOf: previews)
                }
                let finalRemaining = remainingSize
                let finalPreviews = Array(remainingPreviews.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(15))

                await MainActor.run {
                    guard let strongSelf = weakRef.value else { return }
                    if let idx = strongSelf.categories.firstIndex(where: { $0.id == cat.id }) {
                        strongSelf.categories[idx].sizeBytes = finalRemaining
                        strongSelf.categories[idx].topItems = finalPreviews
                    }
                }
            }

            let finalDeletedCount = deletedFilesCount
            let finalErrorCount = errorCount

            await MainActor.run {
                guard let strongSelf = weakRef.value else { return }
                strongSelf.isCleaning = false
                strongSelf.lastReclaimedBytes = expectedBytes
                strongSelf.statusMessage = "Cleanup complete — processed \(finalDeletedCount) items."
                strongSelf.appendLog("Cleanup complete: \(finalDeletedCount) items processed (\(finalErrorCount) protected/skipped items).")
            }

            if let onComplete {
                await onComplete()
            }
        }
    }

    public func removeSingleItem(
        _ item: CleanupItemPreview,
        inCategory categoryID: String,
        onComplete: (@MainActor () async -> Void)? = nil
    ) {
        guard !isScanning && !isCleaning else { return }
        guard let cat = categories.first(where: { $0.id == categoryID }) else { return }

        let allCategories = categories
        let useTrash = cat.isInstallersOnly && moveDownloadsToTrash
        let itemURL = URL(fileURLWithPath: item.path).standardizedFileURL
        let allowedRoots = Self.resolvedURLs(from: cat.paths)
        let excludedURLs = Self.effectiveExcludedURLs(for: cat, allCategories: allCategories)

        // Safety check: item must be strictly inside one of the category's roots and not excluded
        let isInsideRoot = allowedRoots.contains { root in
            itemURL.path.hasPrefix(root.path + "/")
        }
        guard isInsideRoot, !Self.isPathExcluded(itemURL, excludedURLs: excludedURLs) else {
            appendLog("Blocked unsafe removal path: \(item.path)")
            return
        }

        let weakRef = WeakCleanupRef(value: self)
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var didRemove = false

            do {
                _ = try Self.trashOrRemoveItem(at: itemURL, moveToTrash: useTrash, fm: fm)
                didRemove = true
                await MainActor.run {
                    weakRef.value?.appendLog("\(useTrash ? "Moved to Trash" : "Deleted"): \(item.name)")
                }
            } catch {
                await MainActor.run {
                    weakRef.value?.appendLog("Skipped \(item.name): \(error.localizedDescription)")
                }
            }

            if didRemove {
                var remainingSize: Int64 = 0
                var remainingPreviews: [CleanupItemPreview] = []
                for root in allowedRoots {
                    let (sz, previews) = Self.scanCategoryItems(
                        at: root,
                        isInstallersOnly: cat.isInstallersOnly,
                        excludedURLs: excludedURLs,
                        maxPreviewItems: 15,
                        fm: fm
                    )
                    remainingSize += sz
                    remainingPreviews.append(contentsOf: previews)
                }
                let finalRemaining = remainingSize
                let finalPreviews = Array(remainingPreviews.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(15))

                await MainActor.run {
                    guard let strongSelf = weakRef.value else { return }
                    if let idx = strongSelf.categories.firstIndex(where: { $0.id == categoryID }) {
                        strongSelf.categories[idx].sizeBytes = finalRemaining
                        strongSelf.categories[idx].topItems = finalPreviews
                    }
                    strongSelf.statusMessage = "\(useTrash ? "Moved" : "Deleted") '\(item.name)'."
                }

                if let onComplete {
                    await onComplete()
                }
            }
        }
    }

    // MARK: - Path Resolution, Scanning & Safe Removal Helpers

    nonisolated public static func resolvedURLs(from paths: [String]) -> [URL] {
        paths.map { pathStr in
            let expanded = NSString(string: pathStr).expandingTildeInPath
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
    }

    nonisolated public static func effectiveExcludedURLs(
        for category: CleanupCategory,
        allCategories: [CleanupCategory]
    ) -> [URL] {
        var combined = resolvedURLs(from: category.excludedSubpaths)
        let catRoots = resolvedURLs(from: category.paths)

        for other in allCategories where other.id != category.id {
            for otherRoot in resolvedURLs(from: other.paths) {
                let isChildOfCategory = catRoots.contains { catRoot in
                    otherRoot.path.hasPrefix(catRoot.path + "/")
                }
                if isChildOfCategory {
                    combined.append(otherRoot)
                }
            }
        }

        var seen = Set<String>()
        return combined.filter { seen.insert($0.path).inserted }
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

    @discardableResult
    nonisolated public static func trashOrRemoveItem(
        at url: URL,
        moveToTrash: Bool,
        fm: FileManager = .default
    ) throws -> URL? {
        if moveToTrash {
            var resultingURL: NSURL?
            try fm.trashItem(at: url, resultingItemURL: &resultingURL)
            return resultingURL as URL?
        } else {
            try fm.removeItem(at: url)
            return nil
        }
    }

    nonisolated public static func scanCategoryItems(
        at url: URL,
        isInstallersOnly: Bool,
        excludedURLs: [URL] = [],
        maxPreviewItems: Int = 15,
        fm: FileManager = .default
    ) -> (totalSize: Int64, topItems: [CleanupItemPreview]) {
        if isPathExcluded(url, excludedURLs: excludedURLs) {
            return (0, [])
        }

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return (0, [])
        }

        if !isDir.boolValue {
            if isInstallersOnly && !isInstallerFile(url) { return (0, []) }
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let sz = (attrs?[.size] as? Int64) ?? 0
            let preview = CleanupItemPreview(
                id: url.standardizedFileURL.path,
                name: url.lastPathComponent,
                path: url.standardizedFileURL.path,
                sizeBytes: sz,
                isDirectory: false
            )
            return (sz, sz > 0 ? [preview] : [])
        }

        guard let children = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (0, [])
        }

        var totalSize: Int64 = 0
        var previews: [CleanupItemPreview] = []

        for child in children {
            let stdChild = child.standardizedFileURL
            if isPathExcluded(stdChild, excludedURLs: excludedURLs) {
                continue
            }
            if isInstallersOnly && !isInstallerFile(stdChild) {
                continue
            }

            let childSize = calculateSize(
                of: stdChild,
                isInstallersOnly: false,
                excludedURLs: excludedURLs,
                fm: fm
            )
            totalSize += childSize

            if childSize > 0 || isInstallersOnly {
                let isChildDir = (try? stdChild.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                previews.append(CleanupItemPreview(
                    id: stdChild.path,
                    name: stdChild.lastPathComponent,
                    path: stdChild.path,
                    sizeBytes: childSize,
                    isDirectory: isChildDir
                ))
            }
        }

        previews.sort { $0.sizeBytes > $1.sizeBytes }
        return (totalSize, Array(previews.prefix(maxPreviewItems)))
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

    nonisolated public static func cleanInstallers(
        in url: URL,
        moveToTrash: Bool = true,
        fm: FileManager = .default,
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
                _ = try trashOrRemoveItem(at: item, moveToTrash: moveToTrash, fm: fm)
                removed += 1
                log("\(moveToTrash ? "Moved installer to Trash" : "Deleted installer"): \(item.lastPathComponent)")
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
