import AppKit

private final class FakeService: LoginItemService {
    var state: LoginItemState
    var afterRegister: LoginItemState = .on
    var afterUnregister: LoginItemState = .off
    var shouldThrow = false
    var calls: [LoginItemAction] = []

    init(_ state: LoginItemState) { self.state = state }
    func register() throws {
        calls.append(.enable)
        if shouldThrow { throw CocoaError(.fileWriteUnknown) }
        state = afterRegister
    }
    func unregister() throws {
        calls.append(.disable)
        if shouldThrow { throw CocoaError(.fileWriteUnknown) }
        state = afterUnregister
    }
}

@main struct LaunchAtLoginTests {
    static func main() {
        func presentation(_ state: LoginItemState, _ action: LoginItemAction?, _ mark: NSControl.StateValue, _ settings: Bool) {
            let status = LoginItemPresentation(state: state)
            precondition(status.action == action && status.checkmark == mark && status.showSettings == settings)
        }
        presentation(.off, .enable, .off, false)
        presentation(.on, .disable, .on, false)
        presentation(.needsApproval, .disable, .mixed, true)
        presentation(.unavailable, nil, .off, true)
        let service = FakeService(.off)
        precondition(service.calls.isEmpty)
        precondition(LoginItemChange.apply(.enable, to: service) == .success)
        precondition(service.calls == [.enable] && service.state == .on)
        precondition(LoginItemChange.apply(.enable, to: service) == .success)
        precondition(service.calls == [.enable]) // stale menu action does not undo newer state
        precondition(LoginItemChange.apply(.disable, to: service) == .success)
        precondition(LoginItemChange.apply(.disable, to: service) == .success)
        precondition(service.calls == [.enable, .disable])
        service.afterRegister = .needsApproval
        precondition(LoginItemChange.apply(.enable, to: service) == .needsApproval)
        precondition(LoginItemChange.apply(.enable, to: service) == .needsApproval)
        precondition(service.calls == [.enable, .disable, .enable]) // no repeated registration on denied approval
        precondition(LoginItemChange.apply(.disable, to: service) == .success)
        service.shouldThrow = true
        guard case .failed = LoginItemChange.apply(.enable, to: service) else { fatalError("Expected visible error") }
        service.state = .unavailable
        let count = service.calls.count
        precondition(LoginItemChange.apply(.enable, to: service) == .unavailable)
        precondition(service.calls.count == count)
        let home = URL(fileURLWithPath: "/home/test")
        let userBundle = home.appendingPathComponent("Library/Input Methods/Imemodoki.app")
        let systemBundle = URL(fileURLWithPath: "/Library/Input Methods/Imemodoki.app")
        let bundleID = "local.inputmethod.Imemodoki"
        precondition(SystemLoginItemService.isInstalled(bundle: userBundle, home: home, identifier: bundleID, userID: 501))
        precondition(SystemLoginItemService.isInstalled(bundle: systemBundle, home: home, identifier: bundleID, userID: 501))
        precondition(!SystemLoginItemService.isInstalled(bundle: userBundle, home: home, identifier: bundleID, userID: 0))
        precondition(!SystemLoginItemService.isInstalled(bundle: userBundle, home: home, identifier: "foreign", userID: 501))
        precondition(!SystemLoginItemService.isInstalled(bundle: URL(fileURLWithPath: "/tmp/Imemodoki.app"), home: home, identifier: bundleID, userID: 501))
        print("PASS login item UI state, explicit operations, stale commands, approval, errors, canonical installed path (mock service)")
    }
}
