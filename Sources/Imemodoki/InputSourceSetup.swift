import AppKit
import Carbon

/// A short-lived helper, invoked after the bundle has been installed.
/// Keep this separate from the server so it can also replace an older running version.
@MainActor enum InputSourceSetup {
    static let identifier = "local.inputmethod.Imemodoki"
    private static let bundle = Bundle.main.bundleURL.standardizedFileURL
    private static let executable = bundle.appendingPathComponent("Contents/MacOS/Imemodoki").path

    private static func property(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let value = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    private static func currentID() -> String? {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return property(current, kTISPropertyInputSourceID)
    }

    private static func sources(enabledOnly: Bool) -> [TISInputSource] {
        let query = [kTISPropertyBundleID as String:identifier] as CFDictionary
        return TISCreateInputSourceList(query, !enabledOnly)?.takeRetainedValue() as? [TISInputSource] ?? []
    }

    // All three roles have the same bundle ID. Only the server runs without arguments.
    private static func isServer(_ app: NSRunningApplication) -> Bool {
        guard app.processIdentifier != getpid(), app.processIdentifier > 0, !app.isTerminated else { return false }
        let ps = Process()
        let pipe = Pipe()
        ps.executableURL = URL(fileURLWithPath:"/bin/ps")
        ps.arguments = ["-ww", "-p", String(app.processIdentifier), "-o", "command="]
        ps.standardOutput = pipe
        do { try ps.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        let command = String(decoding:data,as:UTF8.self).trimmingCharacters(in:.newlines)
        return ps.terminationStatus == 0 && command == executable
    }

    private static func servers() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier:identifier).filter(isServer)
    }

    private static func wait(_ seconds: Double, until condition: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if condition() { return true }
            RunLoop.current.run(until:Date().addingTimeInterval(0.1))
        } while ProcessInfo.processInfo.systemUptime < end
        return condition()
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data(("Imemodoki: " + message + "\n").utf8))
        return 1
    }

    // A process which queried TIS before a bundle replacement may retain an
    // empty list. Register first, then check the result in another process.
    private static func checkRegistration(repair: Bool) -> Bool {
        let helper = Process()
        helper.executableURL = Bundle.main.executableURL
        helper.arguments = [repair ? "--register-input-source" : "--check-input-source"]
        do { try helper.run(); helper.waitUntilExit() } catch { return false }
        return helper.terminationStatus == 0
    }

    static func run(mode: String) -> Int32 {
        let allowed = [URL.homeDirectory, URL(fileURLWithPath:"/")].map {
            $0.appendingPathComponent("Library/Input Methods/Imemodoki.app").standardizedFileURL.path
        }
        guard getuid() != 0, allowed.contains(bundle.path), Bundle.main.bundleIdentifier == identifier else {
            return fail("ログイン中のユーザーで Input Methods に配置済みのアプリから実行してください。")
        }
        if mode == "--check-input-source" {
            return sources(enabledOnly:true).isEmpty ? 1 : 0
        }
        if mode == "--register-input-source" {
            guard TISRegisterInputSource(bundle as CFURL) == noErr else { return 1 }
            let available = sources(enabledOnly:false)
            guard !available.isEmpty else { return 1 }
            return available.allSatisfy { TISEnableInputSource($0) == noErr } ? 0 : 1
        }
        let lockDir = URL.homeDirectory.appendingPathComponent("Library/Application Support/Imemodoki")
        do { try FileManager.default.createDirectory(at:lockDir,withIntermediateDirectories:true) }
        catch { return fail("設定フォルダを作成できません。") }
        let fd = open(lockDir.appendingPathComponent("setup.lock").path,O_CREAT | O_RDWR,0o600)
        guard fd >= 0 else { return fail("更新ロックを開けません。") }
        defer { close(fd) }
        guard flock(fd,LOCK_EX | LOCK_NB) == 0 else { return fail("別のセットアップが動作中です。") }

        let original = currentID()
        let selected = original == identifier || sources(enabledOnly:false).contains {
            original != nil && property($0,kTISPropertyInputSourceID) == original
        }
        var temporary: String?
        if selected {
            guard let layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
                  let id = property(layout,kTISPropertyInputSourceID), id != original,
                  TISSelectInputSource(layout) == noErr, wait(2,until:{ currentID() == id }) else {
                return fail("英字入力に切り替えてから再実行してください。")
            }
            temporary = id
            // Give the current client time to commit any marked text on deactivation.
            RunLoop.current.run(until:Date().addingTimeInterval(0.3))
        }
        func restore() -> Bool {
            guard let temporary, currentID() == temporary else { return true }
            guard let source = sources(enabledOnly:true).first(where:{
                property($0,kTISPropertyInputSourceID) == original
            }) else { return false }
            return TISSelectInputSource(source) == noErr && wait(2,until:{ currentID() == original })
        }
        // Register while the old server is still available. If this fails,
        // leave it running and restore the previous input source.
        let status = TISRegisterInputSource(bundle as CFURL)
        guard status == noErr else {
            _ = restore()
            return fail("入力ソースの登録に失敗しました (\(status))。")
        }
        let old = servers()
        for app in old where !app.isTerminated { _ = app.terminate() }
        guard wait(4,until:{ old.allSatisfy { $0.isTerminated } }) else {
            _ = restore()
            return fail("旧版が終了しませんでした。入力を確定して再実行してください。")
        }

        if servers().isEmpty {
            let launch = Process()
            launch.executableURL = URL(fileURLWithPath:"/usr/bin/open")
            launch.arguments = ["-gn",bundle.path]
            do { try launch.run(); launch.waitUntilExit() } catch { return fail("アプリを起動できません。") }
            guard launch.terminationStatus == 0 else { return fail("macOS の起動許可を確認してください。") }
        }
        guard wait(6,until:{ servers().contains { $0.isFinishedLaunching } }) else {
            return fail("IME 本体の起動を確認できません。")
        }
        // File-system notifications from an upgrade may invalidate the first registration.
        var consecutiveChecks = 0
        _ = checkRegistration(repair:true)
        for _ in 0..<12 {
            RunLoop.current.run(until:Date().addingTimeInterval(1))
            if checkRegistration(repair:false) {
                consecutiveChecks += 1
                if consecutiveChecks >= 5 { break }
            } else {
                consecutiveChecks = 0
                _ = checkRegistration(repair:true)
            }
        }
        guard consecutiveChecks >= 5, servers().contains(where: { $0.isFinishedLaunching }) else {
            return fail("入力ソースを有効にできません。システム設定から追加してください。")
        }
        guard restore() else { return fail("起動しました。入力メニューから Imemodoki を選択してください。") }
        print("Imemodoki: 登録・有効化・起動を確認しました。")
        return 0
    }
}
