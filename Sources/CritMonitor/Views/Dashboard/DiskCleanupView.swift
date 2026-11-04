import SwiftUI
import AppKit

public struct DiskCleanupView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var cleanupManager: CleanupManager

    public init(appState: AppState, cleanupManager: CleanupManager) {
        self.appState = appState
        self.cleanupManager = cleanupManager
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("macOS Disk Cleanup & Cache Purge", systemImage: "trash.slash.fill")
                        .font(.title2.bold())
                    Text("Reclaim disk space by scanning and purging installer archives, developer caches, and diagnostic logs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    cleanupManager.scan()
                } label: {
                    Label(cleanupManager.isScanning ? "Scanning..." : "Scan Disk", systemImage: "magnifyingglass.circle.fill")
                }
                .buttonStyle(.bordered)
                .disabled(cleanupManager.isScanning || cleanupManager.isCleaning)

                Button {
                    cleanupManager.cleanSelected {
                        await appState.refreshNow()
                        appState.showFeedback("Disk cleanup finished. Storage metrics refreshed.")
                    }
                } label: {
                    Label("Clean Selected (\(CleanupManager.formatBytes(cleanupManager.totalSelectedBytes)))", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(cleanupManager.isScanning || cleanupManager.isCleaning || cleanupManager.totalSelectedBytes == 0)
            }

            // Summary KPI Bar
            LazyVGrid(columns: [
                GridItem(.flexible()),
                GridItem(.flexible()),
                GridItem(.flexible())
            ], spacing: 12) {
                summaryTile(
                    title: "Current Free Disk Space",
                    value: appState.currentSnapshot.map { String(format: "%.1f GB (%.1f%%)", $0.storage.availableGB, $0.storage.freePercentage) } ?? "—",
                    subtitle: appState.currentSnapshot?.storage.volumeName ?? "Macintosh HD",
                    icon: "internaldrive.fill",
                    color: .teal
                )
                summaryTile(
                    title: "Total Reclaimable Found",
                    value: CleanupManager.formatBytes(cleanupManager.totalScannedBytes),
                    subtitle: cleanupManager.hasScannedOnce ? "Across \(cleanupManager.categories.count) categories" : "Click Scan Disk to calculate",
                    icon: "chart.pie.fill",
                    color: .blue
                )
                summaryTile(
                    title: "Selected to Purge",
                    value: CleanupManager.formatBytes(cleanupManager.totalSelectedBytes),
                    subtitle: cleanupManager.statusMessage,
                    icon: "trash.fill",
                    color: cleanupManager.totalSelectedBytes > 0 ? .red : .secondary
                )
            }

            // Categories List
            VStack(spacing: 0) {
                HStack {
                    Text("Cleanup Categories")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Select Safe Defaults") {
                        for idx in cleanupManager.categories.indices {
                            let id = cleanupManager.categories[idx].id
                            cleanupManager.categories[idx].isSelected = (id != "system_caches" && id != "system_tmp")
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)

                    Text("•").foregroundStyle(.secondary)

                    Button("Deselect All") {
                        for idx in cleanupManager.categories.indices {
                            cleanupManager.categories[idx].isSelected = false
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.03))

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach($cleanupManager.categories) { $cat in
                            HStack(spacing: 12) {
                                Toggle("", isOn: $cat.isSelected)
                                    .labelsHidden()
                                    .disabled(cleanupManager.isScanning || cleanupManager.isCleaning)

                                Image(systemName: cat.icon)
                                    .font(.title3)
                                    .foregroundStyle(cat.isSelected ? Color.accentColor : Color.secondary)
                                    .frame(width: 26)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(cat.name)
                                            .font(.callout.bold())
                                        if cat.id == "system_caches" || cat.id == "system_tmp" {
                                            Text("System")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.orange.opacity(0.2))
                                                .foregroundStyle(.orange)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text(cat.description)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(cat.paths.joined(separator: " • "))
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary.opacity(0.8))
                                }

                                Spacer()

                                if let firstPath = cat.paths.first {
                                    Button {
                                        let expanded = NSString(string: firstPath).expandingTildeInPath
                                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: expanded)
                                    } label: {
                                        Image(systemName: "folder")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .help("Open folder in Finder")
                                }

                                Text(CleanupManager.formatBytes(cat.sizeBytes))
                                    .font(.system(.callout, design: .monospaced).bold())
                                    .foregroundStyle(cat.sizeBytes > 0 && cat.isSelected ? Color.primary : Color.secondary)
                                    .frame(width: 95, alignment: .trailing)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            Divider()
                        }
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Console Log Output
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Cleanup Activity Log", systemImage: "terminal")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if cleanupManager.isScanning || cleanupManager.isCleaning {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                ScrollView {
                    Text(cleanupManager.logs.isEmpty ? "Click 'Scan Disk' to analyze reclaimable caches, logs, and installers." : cleanupManager.logs)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 110)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(20)
        .onAppear {
            if !cleanupManager.hasScannedOnce && !cleanupManager.isScanning {
                cleanupManager.scan()
            }
        }
    }

    private func summaryTile(
        title: String,
        value: String,
        subtitle: String,
        icon: String,
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(color)
                Text(title)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(.title3, design: .rounded).bold())
                .lineLimit(1)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
