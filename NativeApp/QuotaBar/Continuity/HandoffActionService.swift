import AppKit
import Foundation

@MainActor
protocol ClipboardWriting {
    @discardableResult func replace(with text: String) -> Bool
}

@MainActor
protocol ApplicationOpening {
    @discardableResult func openApplication(at url: URL) -> Bool
}

@MainActor
struct PasteboardClipboard: ClipboardWriting {
    func replace(with text: String) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }
}

@MainActor
struct WorkspaceApplicationOpener: ApplicationOpening {
    func openApplication(at url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }
}

/// Explicit clipboard and Terminal actions for Continuity handoffs.
///
/// Never combines copy with execution. Never injects a command into Terminal.
@MainActor
final class HandoffActionService {
    static let terminalAppURL = URL(
        fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

    private let clipboard: any ClipboardWriting
    private let applications: any ApplicationOpening

    enum OpenTerminalResult: Equatable {
        case opened
        case notFound
        case failed
    }

    init(clipboard: any ClipboardWriting = PasteboardClipboard(),
         applications: any ApplicationOpening = WorkspaceApplicationOpener()) {
        self.clipboard = clipboard
        self.applications = applications
    }

    @discardableResult
    func copyHandoff(_ pack: HandoffPack) -> Bool {
        clipboard.replace(with: pack.markdown)
    }

    @discardableResult
    func copyLaunchCommand(_ pack: HandoffPack) -> Bool {
        clipboard.replace(with: pack.launchCommand)
    }

    func openTerminal() -> OpenTerminalResult {
        let url = Self.terminalAppURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              isDir.boolValue else {
            return .notFound
        }
        return applications.openApplication(at: url) ? .opened : .failed
    }

    static let terminalMissingMessage =
        "Terminal.app was not found. Copy the launch command instead."
}
