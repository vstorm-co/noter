import AppKit
import SwiftTerm
import SwiftUI

/// A command-line tool Noter knows how to offer.
struct Tool: Identifiable, Hashable {
    let name: String
    let command: String
    let logo: String?
    var id: String { command }

    static var shell: Tool { Tool(name: tr("Plain terminal"), command: "zsh", logo: nil) }
    private static let agents = [
        Tool(name: "Claude Code", command: "claude", logo: "claudecode-color"),
        Tool(name: "Codex", command: "codex", logo: "codex-color"),
        Tool(name: "Gemini CLI", command: "gemini", logo: "geminicli-color"),
    ]

    static let notesServer = "Contents/Helpers/noter-mcp"

    /// The command that lets this tool use the notes; nil for a plain terminal.
    func notesCommand(vault: URL, readOnly: Bool) -> String? {
        let quoted = { (url: URL) in "'" + url.path(percentEncoded: false).replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let server = quoted(Bundle.main.bundleURL.appending(path: Self.notesServer))
        let start: String? = switch command {
        case "claude": "claude mcp add -s user noter -- \(server)"
        case "codex": "codex mcp add noter -- \(server)"
        case "gemini": "gemini mcp add -s user noter \(server) --"
        default: nil
        }
        return start.map { "\($0)\(readOnly ? " --read-only" : "") \(quoted(vault))" }
    }

    var image: NSImage? {
        logo.flatMap { Bundle.main.url(forResource: $0, withExtension: "svg") }.flatMap(NSImage.init(contentsOf:))
    }

    static var userShell: String { ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh" }

    /// Asks the user's own shell: an app started from Finder does not get the PATH from `.zshrc`.
    static func installed() async -> [Tool] {
        let script = agents.map { "command -v \($0.command) >/dev/null 2>&1 && echo noter:\($0.command)" }.joined(separator: "; ")
        let output = await output(of: userShell, ["-l", "-i", "-c", script])
        let lines = Set(output.split(whereSeparator: \.isNewline).map(String.init))
        return agents.filter { lines.contains("noter:\($0.command)") } + [shell]
    }

    @concurrent private static func output(of executable: String, _ arguments: [String]) async -> String {
        let (process, pipe) = (Process(), Pipe())
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        // A shell profile may wait for input; the plain terminal must still be offered.
        let stop = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: stop)
        defer { stop.cancel() }
        return String(decoding: (try? pipe.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
    }
}

@Observable
final class TerminalSession: Identifiable {
    let id = UUID()
    let tool: Tool
    private(set) var running = true
    @ObservationIgnored let view: LocalProcessTerminalView
    @ObservationIgnored private var delegate: Delegate?

    init(tool: Tool, folder: URL) {
        self.tool = tool
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 420, height: 600))
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.nativeForegroundColor = Theme.text
        view.nativeBackgroundColor = Theme.panel
        view.caretColor = Theme.accent
        delegate = Delegate { [weak self] in self?.running = false }
        view.processDelegate = delegate
        let start = tool.logo == nil ? ["-l"] : ["-l", "-i", "-c", "exec \(tool.command)"]
        view.startProcess(executable: Tool.userShell, args: start, environment: Self.environment, currentDirectory: folder.path(percentEncoded: false))
    }

    func stop() { if running { view.terminate() } }

    private static var environment: [String] {
        var values = ProcessInfo.processInfo.environment
        values["TERM"] = "xterm-256color"
        values["COLORTERM"] = "truecolor"
        values["LANG"] = values["LANG"] ?? "en_US.UTF-8"
        return values.map { "\($0.key)=\($0.value)" }
    }

    private final class Delegate: NSObject, LocalProcessTerminalViewDelegate {
        let onEnd: () -> Void
        init(onEnd: @escaping () -> Void) { self.onEnd = onEnd }
        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func processTerminated(source: TerminalView, exitCode: Int32?) { onEnd() }
    }
}

struct TerminalScreen: NSViewRepresentable {
    let session: TerminalSession
    func makeNSView(context: Context) -> LocalProcessTerminalView {
        DispatchQueue.main.async { session.view.window?.makeFirstResponder(session.view) }
        return session.view
    }
    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {}
}

struct ToolLogo: View {
    let tool: Tool
    let size: CGFloat
    var body: some View {
        Group {
            if let image = tool.image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "terminal").font(.system(size: size * 0.62))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
