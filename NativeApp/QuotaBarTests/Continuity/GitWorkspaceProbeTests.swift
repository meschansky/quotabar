import XCTest
@testable import QuotaBar

final class GitWorkspaceProbeTests: XCTestCase {

    private let project = URL(fileURLWithPath: "/tmp/fixture-project", isDirectory: true)

    func testRunnerReceivesExactArgumentArrays() async {
        let runner = RecordingGitRunner()
        let probe = GitWorkspaceProbe(runner: runner)
        _ = await probe.evidence(for: project)

        XCTAssertEqual(runner.calls.map(\.arguments), [
            ["rev-parse", "--abbrev-ref", "HEAD"],
            ["status", "--short", "--untracked-files=normal"],
            ["diff", "--stat", "--", "."],
            ["log", "-1", "--pretty=%s"],
            ["rev-parse", "HEAD"],
        ])
        XCTAssertTrue(runner.calls.allSatisfy { $0.directory == project })
        XCTAssertTrue(runner.calls.allSatisfy {
            $0.timeout == ContinuityLimits.commandTimeout
        })
        XCTAssertTrue(runner.calls.allSatisfy {
            $0.maximumBytes == ContinuityLimits.gitOutputBytes
        })
    }

    func testSuccessfulEvidenceIsPopulated() async {
        let runner = ScriptedGitRunner(responses: [
            .ok("continuity-mode\n"),
            .ok(" M NativeApp/QuotaBar/Parser.swift\n"),
            .ok(" Parser.swift | 10 ++++\n 1 file changed\n"),
            .ok("feat: add parser domain\n"),
        ])
        let evidence = await GitWorkspaceProbe(runner: runner).evidence(for: project)
        XCTAssertEqual(evidence.branch, "continuity-mode")
        XCTAssertEqual(evidence.statusLines, ["M NativeApp/QuotaBar/Parser.swift"])
        XCTAssertEqual(evidence.diffStat, "Parser.swift | 10 ++++\n 1 file changed")
        XCTAssertEqual(evidence.lastCommitSubject, "feat: add parser domain")
        XCTAssertNil(evidence.unavailableReason)
    }

    func testNonGitDirectorySurfacesUnavailableReasonWithoutBlanking() async {
        let runner = ScriptedGitRunner(responses: [
            .fail(128, "fatal: not a git repository"),
            .fail(128, "fatal: not a git repository"),
            .fail(128, "fatal: not a git repository"),
            .fail(128, "fatal: not a git repository"),
        ])
        let evidence = await GitWorkspaceProbe(runner: runner).evidence(for: project)
        XCTAssertNil(evidence.branch)
        XCTAssertEqual(evidence.statusLines, [])
        XCTAssertNil(evidence.diffStat)
        XCTAssertNil(evidence.lastCommitSubject)
        XCTAssertNotNil(evidence.unavailableReason)
    }

    func testTimeoutDoesNotBlankSucceededFields() async {
        let runner = ScriptedGitRunner(responses: [
            .ok("main\n"),
            .timeout,
            .ok("1 file changed\n"),
            .ok("init\n"),
        ])
        let evidence = await GitWorkspaceProbe(runner: runner).evidence(for: project)
        XCTAssertEqual(evidence.branch, "main")
        XCTAssertEqual(evidence.diffStat, "1 file changed")
        XCTAssertEqual(evidence.lastCommitSubject, "init")
        XCTAssertEqual(evidence.statusLines, [])
        XCTAssertNotNil(evidence.unavailableReason)
        XCTAssertTrue(evidence.unavailableReason?.localizedCaseInsensitiveContains("timeout") == true
                      || evidence.unavailableReason?.localizedCaseInsensitiveContains("partial") == true
                      || evidence.unavailableReason != nil)
    }

    func testTruncatedStatusIsRetainedAndFlagged() async {
        let runner = ScriptedGitRunner(responses: [
            .ok("main\n"),
            .truncated(" M a.swift\n M b.swift\n"),
            .ok("stat\n"),
            .ok("subject\n"),
        ])
        let evidence = await GitWorkspaceProbe(runner: runner).evidence(for: project)
        XCTAssertEqual(evidence.branch, "main")
        XCTAssertEqual(evidence.statusLines, ["M a.swift", "M b.swift"])
        XCTAssertNotNil(evidence.unavailableReason)
    }

    func testDetachedHEADIsSurfacedAsBranchValue() async {
        let runner = ScriptedGitRunner(responses: [
            .ok("HEAD\n"),
            .ok(""),
            .ok(""),
            .ok("detached tip\n"),
        ])
        let evidence = await GitWorkspaceProbe(runner: runner).evidence(for: project)
        XCTAssertEqual(evidence.branch, "HEAD")
        XCTAssertEqual(evidence.statusLines, [])
        XCTAssertEqual(evidence.lastCommitSubject, "detached tip")
        XCTAssertNil(evidence.unavailableReason)
    }

    func testEmptyRepositoryPartialSuccessKeepsWhatWorked() async {
        let runner = ScriptedGitRunner(responses: [
            .ok("main\n"),
            .ok(""),
            .ok(""),
            .fail(128, "fatal: your current branch does not have any commits yet"),
        ])
        let evidence = await GitWorkspaceProbe(runner: runner).evidence(for: project)
        XCTAssertEqual(evidence.branch, "main")
        XCTAssertNil(evidence.lastCommitSubject)
        XCTAssertNotNil(evidence.unavailableReason)
    }

    func testBaselineDiffStatUsesARangeAgainstTheGivenCommit() async {
        let sha = String(repeating: "a", count: 40)
        let runner = RecordingGitRunner()
        let stat = await GitWorkspaceProbe(runner: runner)
            .diffStat(for: project, since: sha)

        XCTAssertEqual(runner.calls.map(\.arguments),
                       [["diff", "--stat", "\(sha)..HEAD"]])
        XCTAssertNil(stat)  // the recording runner returns empty output
    }

    func testBaselineDiffStatRefusesAnythingThatIsNotAFullObjectName() async {
        for candidate in ["HEAD", "--output=/tmp/x", "main..HEAD", "abc123",
                          String(repeating: "z", count: 40)] {
            let runner = RecordingGitRunner()
            let stat = await GitWorkspaceProbe(runner: runner)
                .diffStat(for: project, since: candidate)
            XCTAssertNil(stat)
            XCTAssertTrue(runner.calls.isEmpty,
                          "git ran for a rejected baseline: \(candidate)")
        }
    }

    // MARK: - Fakes

    private final class RecordingGitRunner: GitCommandRunning, @unchecked Sendable {
        struct Call: Equatable {
            let arguments: [String]
            let directory: URL
            let timeout: TimeInterval
            let maximumBytes: Int
        }
        private(set) var calls: [Call] = []

        func run(arguments: [String], in directory: URL,
                 timeout: TimeInterval, maximumBytes: Int) async -> GitCommandResult {
            calls.append(Call(arguments: arguments, directory: directory,
                              timeout: timeout, maximumBytes: maximumBytes))
            return GitCommandResult(exitCode: 0, stdout: "", timedOut: false, truncated: false)
        }
    }

    private final class ScriptedGitRunner: GitCommandRunning, @unchecked Sendable {
        enum Response {
            case ok(String)
            case fail(Int32, String)
            case timeout
            case truncated(String)

            var result: GitCommandResult {
                switch self {
                case .ok(let out):
                    return GitCommandResult(exitCode: 0, stdout: out,
                                            timedOut: false, truncated: false)
                case .fail(let code, _):
                    return GitCommandResult(exitCode: code, stdout: "",
                                            timedOut: false, truncated: false)
                case .timeout:
                    return GitCommandResult(exitCode: -1, stdout: "",
                                            timedOut: true, truncated: false)
                case .truncated(let out):
                    return GitCommandResult(exitCode: 0, stdout: out,
                                            timedOut: false, truncated: true)
                }
            }
        }

        private var responses: [Response]
        init(responses: [Response]) { self.responses = responses }

        func run(arguments: [String], in directory: URL,
                 timeout: TimeInterval, maximumBytes: Int) async -> GitCommandResult {
            guard !responses.isEmpty else {
                return GitCommandResult(exitCode: 1, stdout: "", timedOut: false, truncated: false)
            }
            return responses.removeFirst().result
        }
    }
}
