import Foundation
import ServiceManagement

public enum LoginItemService {
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public static var statusLabel: String {
        switch SMAppService.mainApp.status {
        case .enabled:
            return "Enabled"
        case .requiresApproval:
            return "Requires Approval in System Settings"
        case .notRegistered:
            return "Off"
        case .notFound:
            return "Unavailable (run from CritMonitor.app)"
        @unknown default:
            return "Unknown"
        }
    }

    public static func setEnabled(_ enabled: Bool) -> Result<String, Error> {
        do {
            if enabled {
                try SMAppService.mainApp.register()
                return .success("CritMonitor registered to launch at login.")
            } else {
                try SMAppService.mainApp.unregister()
                return .success("CritMonitor removed from Login Items.")
            }
        } catch {
            return .failure(error)
        }
    }
}
