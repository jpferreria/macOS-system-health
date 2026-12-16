import Foundation
import SwiftUI
import AppKit
import Combine
import CritMonitorCore

public enum NavigationDestination: Hashable, Identifiable {
    case overview
    case subsystem(SubsystemType)
    case processes
    case diskCleanup
    case incidentLog
    case settings

    public var id: String {
        switch self {
        case .overview: return "overview"
        case .subsystem(let sub): return "sub.\(sub.rawValue)"
        case .processes: return "processes"
        case .diskCleanup: return "diskCleanup"
        case .incidentLog: return "incidentLog"
        case .settings: return "settings"
        }
    }
}

public enum PendingDestructiveAction: Identifiable {
    case forceKillProcess(pid: pid_t, name: String, isSystemCritical: Bool)
    case forceKillGroup(name: String, targets: [(pid: pid_t, name: String, isSystemCritical: Bool)])
    case cleanSelectedDisk(categoryCount: Int, formattedSize: String, movesDownloadsToTrash: Bool)

    public var id: String {
        switch self {
        case .forceKillProcess(let pid, _, _): return "kill.\(pid)"
        case .forceKillGroup(let name, _): return "killgroup.\(name)"
        case .cleanSelectedDisk(let count, let size, _): return "cleanup.\(count).\(size)"
        }
    }

    public var title: String {
        switch self {
        case .forceKillProcess(_, let name, _):
            return "Force Quit '\(name)'?"
        case .forceKillGroup(let name, let targets):
            return "Force Quit \(targets.count) processes in '\(name)'?"
        case .cleanSelectedDisk:
            return "Confirm Disk Cleanup?"
        }
    }

    public var message: String {
        switch self {
        case .forceKillProcess(let pid, let name, _):
            return "Sending SIGKILL to '\(name)' (PID \(pid)) terminates it immediately without saving unsaved state."
        case .forceKillGroup(let name, let targets):
            return "Sending SIGKILL to \(targets.count) non-system process(es) belonging to '\(name)' will terminate them immediately without saving unsaved state."
        case .cleanSelectedDisk(let categoryCount, let formattedSize, let movesDownloadsToTrash):
            if movesDownloadsToTrash {
                return "This will process \(categoryCount) selected categor\(categoryCount == 1 ? "y" : "ies") (\(formattedSize)). Downloads installers will be moved to macOS Trash; other selected caches and logs will be permanently deleted."
            } else {
                return "This will permanently delete files across \(categoryCount) selected cleanup categor\(categoryCount == 1 ? "y" : "ies") (\(formattedSize))."
            }
        }
    }

    public var confirmButtonTitle: String {
        switch self {
        case .forceKillProcess, .forceKillGroup:
            return "Force Quit (SIGKILL)"
        case .cleanSelectedDisk:
            return "Purge Selected Files"
        }
    }
}

@MainActor
public final class AppState: ObservableObject {
    public let cleanupManager = CleanupManager()
    @Published public var columnVisibility: NavigationSplitViewVisibility = .all
    @Published public var selectedDestination: NavigationDestination = .overview
    @Published public var currentSnapshot: SystemSnapshot?
    @Published public var activeIssues: [CriticalIssue] = []
    @Published public var incidentHistory: [CriticalIssue] = []
    @Published public var chartPoints: [TimeSeriesPoint] = []
    @Published public var chartWindowSeconds: TimeInterval = 300 // Default 5m

    @Published public var config: ThresholdConfig = ThresholdConfig.load() {
        didSet {
            config.save()
            if !config.hideDockWhenClosed {
                NSApplication.shared.setActivationPolicy(.regular)
            }
        }
    }

    @Published public var searchQuery: String = ""
    @Published public var selectedProcessSort: ProcessSortField = .memory
    @Published public var groupProcessesByApp: Bool = false
    @Published public var expandedAppGroupIDs: Set<String> = []
    @Published public var hoveredChartDate: Date? = nil
    @Published public var pendingConfirmation: PendingDestructiveAction? = nil
    @Published public var newIgnoredProcessInput: String = ""
    @Published public var isLaunchAtLoginEnabled: Bool = false
    @Published public var launchAtLoginStatus: String = "Off"

    @Published public var inspectedProcess: ProcessMetrics?
    @Published public var inspectedConnections: [ProcessOpenConnection] = []
    @Published public var isInspectingConnections: Bool = false
    @Published public var actionFeedbackBanner: String?
    @Published public var isMonitoringPaused: Bool = false

    private let historyStore: HistoryStore
    private let issueDetector = IssueDetector()
    private let nettopStream: NettopStreamCollector?
    private let telemetryEngine: TelemetryEngine
    private var pollingTask: Task<Void, Never>?
    private var terminationObserver: NSObjectProtocol?
    private var windowCloseObserver: NSObjectProtocol?
    private var signalSources: [DispatchSourceSignal] = []
    private var lastHistorySave: Date = Date()

    public init() {
        let isCLI = CommandLine.arguments.contains("--cli-check") || CommandLine.arguments.contains("--self-test")
        let store = HistoryStore(persistenceURL: isCLI ? nil : HistoryStore.defaultPersistenceURL)
        self.historyStore = store

        if !isCLI {
            store.loadFromDisk()
            self.chartPoints = store.recentPoints(lastSeconds: 300)
            self.isLaunchAtLoginEnabled = LoginItemService.isEnabled
            self.launchAtLoginStatus = LoginItemService.statusLabel

            let stream = NettopStreamCollector(sampleIntervalSeconds: 2)
            stream.start()
            self.nettopStream = stream
            self.telemetryEngine = TelemetryEngine(
                historyStore: store,
                issueDetector: issueDetector,
                nettopStream: stream
            )
            NotificationManager.shared.configureIfPossible()
            NotificationManager.shared.onActionTriggered = { [weak self] message in
                Task { @MainActor in
                    self?.showFeedback(message)
                    await self?.refreshNow()
                }
            }
            self.terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                stream.stop()
                store.saveToDisk()
                Task { @MainActor in
                    self?.pollingTask?.cancel()
                }
            }
            self.windowCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let closedWindow = notification.object as? NSWindow,
                      closedWindow.canBecomeMain else { return }
                let closedWindowNumber = closedWindow.windowNumber
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    guard let self, self.config.hideDockWhenClosed else { return }
                    let hasVisibleMainWindow = NSApp.windows.contains {
                        $0.windowNumber != closedWindowNumber && $0.isVisible && $0.canBecomeMain
                    }
                    if !hasVisibleMainWindow {
                        NSApp.setActivationPolicy(.accessory)
                    }
                }
            }
            let sigQueue = DispatchQueue.global(qos: .userInitiated)
            self.signalSources = [SIGTERM, SIGINT].map { sig in
                Darwin.signal(sig, SIG_IGN)
                let src = DispatchSource.makeSignalSource(signal: sig, queue: sigQueue)
                src.setEventHandler { [weak self] in
                    stream.stop()
                    store.saveToDisk()
                    Task { @MainActor in
                        self?.pollingTask?.cancel()
                    }
                    Foundation.exit(0)
                }
                src.resume()
                return src
            }
            startMonitoringLoop()
        } else {
            self.nettopStream = nil
            self.telemetryEngine = TelemetryEngine(historyStore: store, issueDetector: issueDetector)
        }
    }

    deinit {
        nettopStream?.stop()
    }

    public func activateDashboardWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    public func startMonitoringLoop() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshNow()
            try? await Task.sleep(for: .milliseconds(900))
            await self.refreshNow()

            while !Task.isCancelled {
                let interval = max(1.0, self.config.pollingIntervalSeconds)
                try? await Task.sleep(for: .seconds(interval))
                if !Task.isCancelled && !self.isMonitoringPaused {
                    await self.refreshNow()
                }
            }
        }
    }

    public func refreshNow() async {
        var currentConfig = self.config
        currentConfig.pruneExpiredSnoozes()
        if currentConfig.snoozedRules.count != self.config.snoozedRules.count {
            self.config.snoozedRules = currentConfig.snoozedRules
        }

        let (snapshot, detectedIssues) = await telemetryEngine.collectSnapshotAndEvaluate(config: currentConfig)

        self.currentSnapshot = snapshot
        self.activeIssues = detectedIssues
        self.chartPoints = historyStore.recentPoints(lastSeconds: chartWindowSeconds)

        if Date().timeIntervalSince(lastHistorySave) >= 60 {
            lastHistorySave = Date()
            let store = self.historyStore
            Task.detached(priority: .utility) {
                store.saveToDisk()
            }
        }

        for issue in detectedIssues {
            if !incidentHistory.contains(where: {
                $0.ruleId == issue.ruleId && abs($0.timestamp.timeIntervalSince(issue.timestamp)) < 60
            }) {
                incidentHistory.insert(issue, at: 0)
                if incidentHistory.count > 200 {
                    incidentHistory.removeLast()
                }
            }
        }

        if let currentInspected = inspectedProcess,
           let updated = snapshot.processes.first(where: { $0.pid == currentInspected.pid }) {
            self.inspectedProcess = updated
        }

        NotificationManager.shared.dispatchIfNeeded(issues: detectedIssues, config: currentConfig)
    }

    public func updateChartWindow(_ seconds: TimeInterval) {
        self.chartWindowSeconds = seconds
        self.chartPoints = historyStore.recentPoints(lastSeconds: seconds)
    }

    // MARK: - Allowlist, Snoozes & Login Item

    public func ignoreProcess(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !config.isProcessIgnored(trimmed) {
            config.ignoredProcessNames.append(trimmed)
            showFeedback("Added '\(trimmed)' to alert allowlist.")
        }
        activeIssues.removeAll { issue in
            issue.ruleId.hasPrefix("proc.")
                && (issue.offendingProcessName?.lowercased() == trimmed.lowercased())
        }
    }

    public func unignoreProcess(name: String) {
        let lower = name.lowercased()
        config.ignoredProcessNames.removeAll { $0.lowercased() == lower }
        showFeedback("Removed '\(name)' from alert allowlist.")
        Task { await refreshNow() }
    }

    public func snoozeIssue(_ issue: CriticalIssue, durationSeconds: TimeInterval = 3600) {
        let expiry = Date().addingTimeInterval(durationSeconds)
        config.snoozedRules[issue.ruleId] = expiry
        activeIssues.removeAll { $0.ruleId == issue.ruleId }
        showFeedback("Snoozed '\(issue.title)' for 1 hour.")
    }

    public func clearAllSnoozes() {
        config.snoozedRules.removeAll()
        showFeedback("Cleared all snoozed alerts.")
        Task { await refreshNow() }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        let result = LoginItemService.setEnabled(enabled)
        self.isLaunchAtLoginEnabled = LoginItemService.isEnabled
        self.launchAtLoginStatus = LoginItemService.statusLabel
        switch result {
        case .success(let msg):
            showFeedback(msg)
        case .failure(let err):
            showFeedback("Login Item error: \(err.localizedDescription)")
        }
    }

    // MARK: - Process Termination & Confirmation Flows

    public func terminateProcess(_ proc: ProcessMetrics, force: Bool) {
        let result = force
            ? ProcessActionService.forceQuit(pid: proc.pid, name: proc.name, isSystemCritical: proc.isSystemCritical)
            : ProcessActionService.terminateGracefully(pid: proc.pid, name: proc.name, isSystemCritical: proc.isSystemCritical)

        switch result {
        case .success(let msg),
             .blockedProtectedProcess(let msg),
             .permissionDenied(let msg),
             .processNotFound(let msg):
            showFeedback(msg)
        }

        Task {
            try? await Task.sleep(for: .milliseconds(500))
            await refreshNow()
        }
    }

    public func terminateIssueOffender(_ issue: CriticalIssue, force: Bool = false) {
        guard let pid = issue.offendingPID, let name = issue.offendingProcessName else { return }
        let result = force
            ? ProcessActionService.forceQuit(pid: pid, name: name, isSystemCritical: issue.isSystemProtectedProcess)
            : ProcessActionService.terminateGracefully(pid: pid, name: name, isSystemCritical: issue.isSystemProtectedProcess)

        switch result {
        case .success(let msg),
             .blockedProtectedProcess(let msg),
             .permissionDenied(let msg),
             .processNotFound(let msg):
            showFeedback(msg)
        }

        Task {
            try? await Task.sleep(for: .milliseconds(500))
            await refreshNow()
        }
    }

    public func requestForceKillProcess(_ proc: ProcessMetrics) {
        if config.confirmDestructiveActions {
            pendingConfirmation = .forceKillProcess(pid: proc.pid, name: proc.name, isSystemCritical: proc.isSystemCritical)
        } else {
            terminateProcess(proc, force: true)
        }
    }

    public func requestForceKillIssueOffender(_ issue: CriticalIssue) {
        guard let pid = issue.offendingPID, let name = issue.offendingProcessName else { return }
        if config.confirmDestructiveActions {
            pendingConfirmation = .forceKillProcess(pid: pid, name: name, isSystemCritical: issue.isSystemProtectedProcess)
        } else {
            terminateIssueOffender(issue, force: true)
        }
    }

    public func terminateGroup(_ group: ProcessGroup, force: Bool) {
        let targets = group.processes
            .filter { !$0.isSystemCritical }
            .map { (pid: $0.pid, name: $0.name, isSystemCritical: $0.isSystemCritical) }

        guard !targets.isEmpty else {
            showFeedback("All processes in '\(group.name)' are system-protected.")
            return
        }

        if force && config.confirmDestructiveActions {
            pendingConfirmation = .forceKillGroup(name: group.name, targets: targets)
        } else {
            executeGroupTermination(groupName: group.name, targets: targets, force: force)
        }
    }

    private func executeGroupTermination(
        groupName: String,
        targets: [(pid: pid_t, name: String, isSystemCritical: Bool)],
        force: Bool
    ) {
        var signaledCount = 0
        for target in targets {
            let res = force
                ? ProcessActionService.forceQuit(pid: target.pid, name: target.name, isSystemCritical: target.isSystemCritical)
                : ProcessActionService.terminateGracefully(pid: target.pid, name: target.name, isSystemCritical: target.isSystemCritical)
            if case .success = res {
                signaledCount += 1
            }
        }
        showFeedback("\(force ? "Force-killed" : "Sent quit to") \(signaledCount) process(es) in '\(groupName)'.")
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            await refreshNow()
        }
    }

    public func requestDiskCleanup() {
        let selectedCount = cleanupManager.categories.filter { $0.isSelected && $0.sizeBytes > 0 }.count
        guard selectedCount > 0 else { return }
        let formatted = CleanupManager.formatBytes(cleanupManager.totalSelectedBytes)
        let movesDownloads = cleanupManager.moveDownloadsToTrash
            && cleanupManager.categories.contains { $0.id == "downloads_installers" && $0.isSelected && $0.sizeBytes > 0 }

        if config.confirmDestructiveActions {
            pendingConfirmation = .cleanSelectedDisk(
                categoryCount: selectedCount,
                formattedSize: formatted,
                movesDownloadsToTrash: movesDownloads
            )
        } else {
            cleanupManager.cleanSelected { [weak self] in
                await self?.refreshNow()
                self?.showFeedback("Disk cleanup finished. Storage metrics refreshed.")
            }
        }
    }

    public func executeConfirmedAction() {
        guard let action = pendingConfirmation else { return }
        pendingConfirmation = nil

        switch action {
        case .forceKillProcess(let pid, let name, let isSystemCritical):
            let res = ProcessActionService.forceQuit(pid: pid, name: name, isSystemCritical: isSystemCritical)
            switch res {
            case .success(let msg),
                 .blockedProtectedProcess(let msg),
                 .permissionDenied(let msg),
                 .processNotFound(let msg):
                showFeedback(msg)
            }
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                await refreshNow()
            }

        case .forceKillGroup(let name, let targets):
            executeGroupTermination(groupName: name, targets: targets, force: true)

        case .cleanSelectedDisk:
            cleanupManager.cleanSelected { [weak self] in
                await self?.refreshNow()
                self?.showFeedback("Disk cleanup finished. Storage metrics refreshed.")
            }
        }
    }

    // MARK: - Inspector & Chart Helpers

    public func inspectProcess(_ proc: ProcessMetrics) {
        self.inspectedProcess = proc
        self.inspectedConnections = []
        self.isInspectingConnections = true

        Task {
            let conns = await ProcessActionService.inspectOpenConnections(pid: proc.pid)
            self.inspectedConnections = conns
            self.isInspectingConnections = false
        }
    }

    public func nearestChartPoint(to date: Date) -> TimeSeriesPoint? {
        guard !chartPoints.isEmpty else { return nil }
        return chartPoints.min {
            abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date))
        }
    }

    public func criticalIncidentTimestamps(for subsystem: SubsystemType? = nil) -> [Date] {
        let cutoff = Date().addingTimeInterval(-chartWindowSeconds)
        return incidentHistory
            .filter { issue in
                issue.severity == .critical
                    && issue.timestamp >= cutoff
                    && (subsystem == nil || issue.subsystem == subsystem)
            }
            .map(\.timestamp)
    }

    public func showFeedback(_ message: String) {
        self.actionFeedbackBanner = message
        Task {
            try? await Task.sleep(for: .seconds(5))
            if self.actionFeedbackBanner == message {
                self.actionFeedbackBanner = nil
            }
        }
    }

    public var overallHealthStatus: (label: String, icon: String, color: Color) {
        if activeIssues.contains(where: { $0.severity == .critical }) {
            return ("Critical Issue Detected", "exclamationmark.triangle.fill", .red)
        } else if !activeIssues.isEmpty {
            return ("Warning", "exclamationmark.circle.fill", .orange)
        } else {
            return ("System Nominal", "checkmark.shield.fill", .green)
        }
    }

    public func issues(for subsystem: SubsystemType) -> [CriticalIssue] {
        activeIssues.filter { $0.subsystem == subsystem }
    }
}
