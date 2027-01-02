import Foundation

@main struct ServerRunLockTests {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count == 2 && args[0] == "--hold" {
            guard let lock = try ServerRunLock.acquire(in: URL(fileURLWithPath: args[1])) else { fatalError("Unexpected held lock") }
            withExtendedLifetime(lock) {
                print("held")
                fflush(stdout)
                _ = readLine()
            }
            return
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let task = Process()
        let input = Pipe()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        task.arguments = ["--hold", base.path]
        task.standardInput = input
        task.standardOutput = output
        try task.run()
        defer {
            if task.isRunning {
                task.terminate()
                task.waitUntilExit()
            }
        }
        let ready = try output.fileHandleForReading.read(upToCount: 5)
        precondition(ready == Data("held\n".utf8))
        let competing = try ServerRunLock.acquire(in: base)
        precondition(competing == nil)
        // SIGTERM emulates normal process exit/forced termination; the kernel
        // releases the lock without requiring application-specific cleanup.
        task.terminate()
        task.waitUntilExit()
        let successor = try ServerRunLock.acquire(in: base)
        precondition(successor != nil)
        withExtendedLifetime(successor) {
            let attrs = try? FileManager.default.attributesOfItem(atPath: base.appendingPathComponent("server.lock").path)
            precondition((attrs?[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
        let other = base.appendingPathComponent("symlink")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: other.appendingPathComponent("server.lock"), withDestinationURL: base.appendingPathComponent("server.lock"))
        do {
            _ = try ServerRunLock.acquire(in: other)
            fatalError("Accepted symlink")
        } catch { }
        print("PASS cross-process contention, kernel release after termination, permissions, symlink refusal")
    }
}
