import AppKit
import ServiceManagement

enum LoginItemState: Equatable {
    case off, on, needsApproval, unavailable
}

enum LoginItemAction: Equatable {
    case enable, disable
}

/// The operating system is authoritative. Never cache a desired preference or
/// attempt registration simply because the IME starts.
struct LoginItemPresentation {
    let state: LoginItemState

    var title: String {
        switch state {
        case .off, .on: return "Launch at Login"
        case .needsApproval: return "Launch at Login (Approval Required)"
        case .unavailable: return "Launch at Login (Unavailable)"
        }
    }

    var checkmark: NSControl.StateValue {
        switch state {
        case .on: return .on
        case .needsApproval: return .mixed
        case .off, .unavailable: return .off
        }
    }

    var action: LoginItemAction? {
        switch state {
        case .off: return .enable
        case .on, .needsApproval: return .disable
        case .unavailable: return nil
        }
    }

    var showSettings: Bool { state == .needsApproval || state == .unavailable }
}

protocol LoginItemService {
    var state: LoginItemState { get }
    func register() throws
    func unregister() throws
}

enum LoginItemResult: Equatable {
    case success, needsApproval, unavailable, failed(String)
}

/// Only called by explicit commands from the server's text input menu. A stale
/// enable/disable command must not invert a newer System Settings decision.
enum LoginItemChange {
    static func apply(_ action: LoginItemAction, to service: LoginItemService) -> LoginItemResult {
        let before = service.state
        guard before != .unavailable else { return .unavailable }
        do {
            switch (action, before) {
            case (.enable, .off): try service.register()
            case (.disable, .on), (.disable, .needsApproval): try service.unregister()
            default: break
            }
        } catch {
            // The setting may have changed concurrently or registration may
            // have succeeded but requires the user's consent.
            let after = service.state
            if action == .enable && after == .needsApproval { return .needsApproval }
            if (action == .enable && after == .on) || (action == .disable && after == .off) { return .success }
            return .failed(error.localizedDescription)
        }
        switch (action, service.state) {
        case (.enable, .on), (.disable, .off): return .success
        case (.enable, .needsApproval): return .needsApproval
        case (_, .unavailable): return .unavailable
        default: return .failed("macOS did not confirm the requested change.")
        }
    }
}

struct SystemLoginItemService: LoginItemService {
    // Do not register build artifacts or a copied/renamed app. Setup and
    // Homebrew's input_method stanza install to one of these canonical paths.
    static func isInstalled(bundle: URL, home: URL, identifier: String?, userID: uid_t) -> Bool {
        guard userID != 0, identifier == "local.inputmethod.Imemodoki" else { return false }
        let allowed = [home, URL(fileURLWithPath: "/")].map {
            $0.appendingPathComponent("Library/Input Methods/Imemodoki.app").standardizedFileURL.path
        }
        return allowed.contains(bundle.standardizedFileURL.path)
    }

    private var installed: Bool {
        Self.isInstalled(bundle: Bundle.main.bundleURL, home: URL.homeDirectory,
                         identifier: Bundle.main.bundleIdentifier, userID: getuid())
    }

    var state: LoginItemState {
        guard installed else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .notRegistered: return .off
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        case .notFound: return .unavailable
        @unknown default: return .unavailable
        }
    }

    func register() throws {
        guard installed else { throw CocoaError(.fileNoSuchFile) }
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        guard installed else { throw CocoaError(.fileNoSuchFile) }
        try SMAppService.mainApp.unregister()
    }
}

@MainActor enum LaunchAtLogin {
    static var presentation: LoginItemPresentation {
        LoginItemPresentation(state: SystemLoginItemService().state)
    }

    static func set(_ action: LoginItemAction) {
        switch LoginItemChange.apply(action, to: SystemLoginItemService()) {
        case .success:
            return
        case .needsApproval:
            explain("Approval Required", detail: "Allow Imemodoki in Login Items & Extensions. You can still select the input source normally.")
        case .unavailable:
            explain("Launch at Login Unavailable", detail: "macOS did not recognize this installed input method as a login item. Check Login Items & Extensions.")
        case .failed(let detail):
            explain("Couldn’t Change Launch at Login", detail: detail)
        }
    }

    static func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func explain(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Open Login Items Settings")
        alert.addButton(withTitle: "Not Now")
        // This runs only after the user's menu command, never at login.
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { openSettings() }
    }
}
