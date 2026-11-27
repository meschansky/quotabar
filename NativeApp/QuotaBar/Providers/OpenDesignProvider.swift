import Darwin
import Foundation

struct OpenDesignProvider: UsageProvider {
    let id = ProviderID.opendesign

    func detect() async -> ConnectionState {
        guard VelaCLI.executable() != nil else { return .notInstalled }
        guard VelaCLI.hasLocalSession() else {
            return .needsLogin("sign in with vela login")
        }
        return .connected
    }

    func fetchUsage(now: Date) async throws -> UsageSnapshot {
        guard let executable = VelaCLI.executable() else {
            throw ProviderError.notInstalled("Vela CLI is missing")
        }
        guard VelaCLI.hasLocalSession() else {
            throw ProviderError.needsLogin("sign in with vela login")
        }

        let directory = try await VelaCLI.run(executable, ["team-projects", "list"])
        let workspace = try? JSONDecoder().decode(Workspace.self, from: directory)
        guard let workspace, !workspace.workspaceId.isEmpty else {
            throw ProviderError.invalidPayload("Vela did not return a workspace")
        }

        try Task.checkCancellation()
        let data = try await VelaCLI.run(executable, [
            "billing", "preflight", "--workspace-id", workspace.workspaceId,
            "--format", "json",
        ])
        return UsageSnapshot(provider: id, windows: try Self.parseUsage(data),
                             status: .ok, fetchedAt: now)
    }

    static func parseUsage(_ data: Data) throws -> [UsageWindow] {
        guard let response = try? JSONDecoder().decode(Preflight.self, from: data) else {
            throw ProviderError.invalidPayload("Vela billing response format changed")
        }
        guard let plan = response.codingPlan, plan.eligible else {
            throw ProviderError.unavailable("No Coding Plan for this workspace")
        }

        let windows = try [(18_000, "5h"), (604_800, "week")].compactMap {
            duration, label -> UsageWindow? in
            guard let window = plan.windows?.first(where: {
                $0.durationSeconds == duration
            }) else { return nil }
            let percent = (window.usedCredits.value / window.limitCredits.value) * 100
            let resetsAt = window.resetsAt.flatMap(ISO8601.date(from:))
            guard window.limitCredits.value > 0, percent.isFinite, percent >= 0,
                  window.resetsAt == nil || resetsAt != nil else {
                throw ProviderError.invalidPayload("Vela returned an invalid quota window")
            }
            return UsageWindow(label: label, usedPercent: min(percent, 100),
                               resetsAt: resetsAt, approximate: false)
        }
        guard !windows.isEmpty else {
            throw ProviderError.unavailable("No Coding Plan quota windows")
        }
        return windows
    }

    private struct Workspace: Decodable {
        let workspaceId: String
    }

    private struct Preflight: Decodable {
        let codingPlan: Plan?
    }

    private struct Plan: Decodable {
        let eligible: Bool
        let windows: [Window]?
    }

    private struct Window: Decodable {
        let durationSeconds: Int
        let usedCredits: Credits
        let limitCredits: Credits
        let resetsAt: String?
    }

    private struct Credits: Decodable {
        let value: Double

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Double.self) {
                value = number
            } else if let number = Double(try container.decode(String.self)) {
                value = number
            } else {
                throw DecodingError.dataCorruptedError(in: container,
                                                       debugDescription: "Invalid credits")
            }
        }
    }
}

enum VelaCLI {
    static func hasLocalSession(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        FileManager.default.isReadableFile(atPath: home.appendingPathComponent(
            ".amr/config.json").path)
    }

    static func executable(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        path: String = ProcessInfo.processInfo.environment["PATH"] ?? ""
    ) -> URL? {
        let directories = path.split(separator: ":").map(String.init)
            + [home.appendingPathComponent(".local/bin").path,
               home.appendingPathComponent(".local/share/vela/bin").path,
               "/opt/homebrew/bin", "/usr/local/bin"]
        for directory in directories where directory.hasPrefix("/") {
            let launcher = URL(fileURLWithPath: directory).appendingPathComponent("vela")
            guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
                continue
            }
            return nativeNPMBinary(for: launcher) ?? launcher
        }
        return nil
    }

    // The npm launcher requires Node on PATH, which Finder-launched apps may lack.
    // Prefer the native binary from the same package when it is installed.
    private static func nativeNPMBinary(for launcher: URL) -> URL? {
        let resolved = launcher.resolvingSymlinksInPath()
        guard resolved.path.hasSuffix("/@powerformer/vela-cli/bin/vela.cjs") else {
            return nil
        }
        #if arch(arm64)
        let package = "vela-cli-darwin-arm64"
        #else
        let package = "vela-cli-darwin-x64"
        #endif
        let root = resolved.deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            root.appendingPathComponent("node_modules/@powerformer/\(package)/bin/vela"),
            root.deletingLastPathComponent().appendingPathComponent("\(package)/bin/vela"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func run(_ executable: URL, _ arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try execute(executable, arguments) })
            }
        }
    }

    private static func execute(_ executable: URL, _ arguments: [String]) throws -> Data {
        let process = Process()
        let output = Pipe()
        let reader = output.fileHandleForReading
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else {
            throw ProviderError.unavailable("Could not read Vela output")
        }

        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ProviderError.unavailable("Could not launch Vela")
        }

        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }

        // Bound the wait and drain while Vela is running so a large result
        // cannot fill the pipe and block the subprocess.
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(3_500)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8_192)
        var reachedEOF = false
        while clock.now < deadline {
            if reachedEOF {
                if !process.isRunning {
                    guard process.terminationStatus == 0 else {
                        throw ProviderError.unavailable("Vela request failed")
                    }
                    return data
                }
            } else {
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    data.append(contentsOf: buffer.prefix(count))
                    guard data.count <= 8 * 1_024 * 1_024 else {
                        throw ProviderError.invalidPayload("Vela response is too large")
                    }
                    continue
                }
                if count == 0 {
                    reachedEOF = true
                    continue
                }
                guard errno == EAGAIN || errno == EINTR else {
                    throw ProviderError.unavailable("Could not read Vela output")
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw ProviderError.timedOut
    }
}
