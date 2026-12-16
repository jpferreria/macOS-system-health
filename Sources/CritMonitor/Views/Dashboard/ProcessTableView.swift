import SwiftUI
import CritMonitorCore

public struct ProcessTableView: View {
    @ObservedObject var appState: AppState

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Filter & Sort Toolbar
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search process, PID, or user...", text: $appState.searchQuery)
                        .textFieldStyle(.plain)
                    if !appState.searchQuery.isEmpty {
                        Button {
                            appState.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(minWidth: 160, maxWidth: 230)

                Picker("Sort", selection: $appState.selectedProcessSort) {
                    ForEach(ProcessSortField.allCases) { field in
                        Text(field.rawValue).tag(field)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 380)

                Toggle("Group by App", isOn: $appState.groupProcessesByApp)
                    .toggleStyle(.checkbox)
                    .font(.caption.weight(.medium))
                    .fixedSize()

                Spacer(minLength: 4)

                Text(
                    appState.groupProcessesByApp
                        ? "\(groupedProcesses.count) Apps (\(filteredAndSortedProcesses.count) PIDs)"
                        : "\(filteredAndSortedProcesses.count) Processes"
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
            }

            if let banner = appState.actionFeedbackBanner {
                HStack {
                    Image(systemName: "bolt.shield.fill")
                        .foregroundStyle(.blue)
                    Text(banner)
                        .font(.caption.bold())
                    Spacer()
                }
                .padding(8)
                .background(Color.blue.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // Table Container
            VStack(spacing: 0) {
                // Table Header
                HStack(spacing: 8) {
                    Text(appState.groupProcessesByApp ? "Application / Process" : "Process Name")
                        .frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
                    Text("PID")
                        .frame(width: 50, alignment: .trailing)
                    Text("User")
                        .frame(width: 62, alignment: .leading)
                    Text("Memory")
                        .frame(width: 76, alignment: .trailing)
                    Text("CPU %")
                        .frame(width: 56, alignment: .trailing)
                    Text("Energy")
                        .frame(width: 54, alignment: .trailing)
                    Text("Disk W/s")
                        .frame(width: 72, alignment: .trailing)
                    Text("Net I/O")
                        .frame(width: 72, alignment: .trailing)
                    Text("Remediation")
                        .frame(width: 172, alignment: .trailing)
                }
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.primary.opacity(0.03))

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        if appState.groupProcessesByApp {
                            ForEach(groupedProcesses) { group in
                                groupRow(group)
                                Divider()
                                if appState.expandedAppGroupIDs.contains(group.id) {
                                    ForEach(group.processes) { proc in
                                        processRow(proc, indented: true)
                                        Divider()
                                    }
                                }
                            }
                        } else {
                            ForEach(filteredAndSortedProcesses) { proc in
                                processRow(proc, indented: false)
                                Divider()
                            }
                        }
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
    }

    @ViewBuilder
    private func groupRow(_ group: ProcessGroup) -> some View {
        let isExpanded = appState.expandedAppGroupIDs.contains(group.id)
        let hasMultiple = group.processes.count > 1

        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if hasMultiple {
                    Button {
                        if isExpanded {
                            appState.expandedAppGroupIDs.remove(group.id)
                        } else {
                            appState.expandedAppGroupIDs.insert(group.id)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 14)
                }

                if let appIcon = AppIconCache.shared.icon(for: group) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                } else {
                    Image(systemName: group.isAllSystemCritical ? "lock.shield.fill" : "app.fill")
                        .foregroundStyle(group.isAllSystemCritical ? Color.secondary : Color.blue)
                        .frame(width: 16, height: 16)
                }

                Text(group.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if hasMultiple {
                    Text("\(group.processes.count)")
                        .font(.caption2.bold().monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.1))
                        .clipShape(Capsule())
                }
            }
            .frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)

            Text(hasMultiple ? "—" : "\(group.primaryProcess.pid)")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 50, alignment: .trailing)

            Text(group.primaryProcess.user)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 62, alignment: .leading)

            Text(String(format: "%.1f MB", group.totalMemoryMB))
                .font(.system(.caption, design: .monospaced).bold())
                .foregroundStyle(group.totalMemoryMB >= appState.config.processMemoryCriticalMB ? Color.red : Color.primary)
                .frame(width: 76, alignment: .trailing)

            Text(String(format: "%.1f%%", group.totalCPUPercent))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(group.totalCPUPercent >= 100 ? Color.orange : Color.primary)
                .frame(width: 56, alignment: .trailing)

            Text(String(format: "%.1f", group.totalEnergyImpact))
                .font(.system(.caption, design: .monospaced))
                .frame(width: 54, alignment: .trailing)

            Text(String(format: "%.2f MB/s", group.totalDiskWriteMBps))
                .font(.system(.caption, design: .monospaced))
                .frame(width: 72, alignment: .trailing)

            Text(String(format: "%.2f MB/s", group.totalNetMBps))
                .font(.system(.caption, design: .monospaced))
                .frame(width: 72, alignment: .trailing)

            HStack(spacing: 4) {
                Button("Inspect") {
                    appState.inspectProcess(group.primaryProcess)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                if let bundlePath = group.bundlePath ?? (group.primaryProcess.executablePath.isEmpty ? nil : group.primaryProcess.executablePath) {
                    Button {
                        ProcessActionService.revealInFinder(executablePath: bundlePath)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Reveal App in Finder")
                }

                Button("Quit") {
                    appState.terminateGroup(group, force: false)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .controlSize(.mini)
                .disabled(group.isAllSystemCritical)

                Button("Kill") {
                    appState.terminateGroup(group, force: true)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.mini)
                .disabled(group.isAllSystemCritical)
            }
            .frame(width: 172, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            guard hasMultiple else { return }
            if isExpanded {
                appState.expandedAppGroupIDs.remove(group.id)
            } else {
                appState.expandedAppGroupIDs.insert(group.id)
            }
        }
    }

    @ViewBuilder
    private func processRow(_ proc: ProcessMetrics, indented: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if indented {
                    Spacer().frame(width: 22)
                }
                if let appIcon = AppIconCache.shared.icon(for: proc) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                } else {
                    Image(systemName: proc.isSystemCritical ? "lock.shield.fill" : "terminal.fill")
                        .foregroundStyle(proc.isSystemCritical ? Color.secondary : Color.blue)
                        .help(proc.isSystemCritical ? "System-protected process" : "User process")
                        .frame(width: 16, height: 16)
                }
                Text(proc.name)
                    .font(indented ? .caption : .callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)

            Text("\(proc.pid)")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 50, alignment: .trailing)

            Text(proc.user)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 62, alignment: .leading)

            Text(String(format: "%.1f MB", proc.memoryMB))
                .font(.system(.caption, design: .monospaced).bold())
                .foregroundStyle(proc.memoryMB >= appState.config.processMemoryCriticalMB ? Color.red : Color.primary)
                .frame(width: 76, alignment: .trailing)

            Text(String(format: "%.1f%%", proc.cpuPercent))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(proc.cpuPercent >= 100 ? Color.orange : Color.primary)
                .frame(width: 56, alignment: .trailing)

            Text(String(format: "%.1f", proc.energyImpactScore))
                .font(.system(.caption, design: .monospaced))
                .frame(width: 54, alignment: .trailing)

            Text(String(format: "%.2f MB/s", proc.diskWriteMBps))
                .font(.system(.caption, design: .monospaced))
                .frame(width: 72, alignment: .trailing)

            Text(String(format: "%.2f MB/s", proc.netRxMBps + proc.netTxMBps))
                .font(.system(.caption, design: .monospaced))
                .frame(width: 72, alignment: .trailing)

            HStack(spacing: 4) {
                Button("Inspect") {
                    appState.inspectProcess(proc)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                if !proc.executablePath.isEmpty {
                    Button {
                        ProcessActionService.revealInFinder(executablePath: proc.executablePath)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Reveal Binary in Finder")
                }

                Button("Quit") {
                    appState.terminateProcess(proc, force: false)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .controlSize(.mini)
                .disabled(proc.isSystemCritical)

                Button("Kill") {
                    appState.requestForceKillProcess(proc)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.mini)
                .disabled(proc.isSystemCritical)
            }
            .frame(width: 172, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(indented ? Color.primary.opacity(0.025) : Color.clear)
    }

    private var filteredProcesses: [ProcessMetrics] {
        guard let all = appState.currentSnapshot?.processes else { return [] }
        let query = appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return query.isEmpty ? all : all.filter { proc in
            proc.name.lowercased().contains(query)
                || "\(proc.pid)".contains(query)
                || proc.user.lowercased().contains(query)
                || proc.executablePath.lowercased().contains(query)
        }
    }

    private var filteredAndSortedProcesses: [ProcessMetrics] {
        ProcessGroupingService.sortProcesses(filteredProcesses, by: appState.selectedProcessSort)
    }

    private var groupedProcesses: [ProcessGroup] {
        ProcessGroupingService.groupProcesses(filteredProcesses, sortBy: appState.selectedProcessSort)
    }
}
