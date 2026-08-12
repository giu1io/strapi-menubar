import Foundation
import AppKit

/// Opens a project directory in the user's preferred IDE, and URLs in the browser.
enum IDEService {

    /// Runs the configured IDE command for `path`.
    ///
    /// `template` is something like `code {path}` or `open -a "Sublime Text" {path}`.
    /// `{path}` is substituted with the (quoted) project path. If the template has
    /// no `{path}` token, the path is appended as a final argument.
    static func open(path: String, template rawTemplate: String) {
        let template = rawTemplate.trimmingCharacters(in: .whitespaces)
        guard !template.isEmpty else {
            openInFinder(path: path)
            return
        }

        // Substitute {path} (shell-quoted) or append it as a final quoted arg.
        let quotedPath = singleQuote(path)
        let command: String
        if template.contains("{path}") {
            command = template.replacingOccurrences(of: "{path}", with: quotedPath)
        } else {
            command = template + " " + quotedPath
        }

        // Run through the user's login shell, explicitly sourcing their
        // interactive rc, so it resolves the IDE launcher exactly as a terminal
        // would. Menu-bar apps inherit only a minimal PATH, and IDE CLI shims
        // (VS Code's `code`, JetBrains' `idea`, etc.) install into per-user dirs
        // our augmented PATH can't enumerate — so `Shell.run("code", …)` fails
        // in the released .app and we'd wrongly fall back to Finder.
        //
        // We must NOT use an interactive shell (`-i`). PATH edits commonly live
        // in the interactive rc (`.zshrc`/`.bashrc`), which a login shell alone
        // doesn't source — but a GUI app launched from Finder has no controlling
        // tty, and an interactive zsh deadlocks on line-editor/job-control setup
        // in that state. Instead we run a non-interactive login shell and
        // `source` the rc ourselves: that executes the rc's straight-line PATH
        // exports without the interactive machinery that hangs. The source is
        // best-effort (`2>/dev/null || true`) so a missing/erroring rc can't
        // block the launch.
        //
        // `Shell.run` blocks on `waitUntilExit`, so this MUST run off the main
        // thread or clicking a row beachballs the UI. The Finder fallback is
        // dispatched back to the main actor since NSWorkspace UI must run there.
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let rc = interactiveRC(for: shell)
        let fullCommand = rc.map { "source \(singleQuote($0)) >/dev/null 2>&1 || true; \(command)" } ?? command
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Shell.run(shell, ["-l", "-c", fullCommand], timeout: 10)

            // If the launcher still isn't found, fall back to revealing the
            // folder so the click still does something.
            if !result.ok {
                DispatchQueue.main.async { openInFinder(path: path) }
            }
        }
    }

    /// Path to the interactive rc file for a given login shell, if it exists.
    /// PATH edits for IDE CLIs (`code`, `idea`, …) commonly live here rather than
    /// in the login profile, and a non-interactive login shell won't source it on
    /// its own — so we source it explicitly. Returns nil when the shell is
    /// unrecognised or the file is absent (nothing to source).
    static func interactiveRC(for shell: String,
                              home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String? {
        let name = (shell as NSString).lastPathComponent
        let candidate: String?
        switch name {
        case "zsh":  candidate = "\(home)/.zshrc"
        case "bash": candidate = "\(home)/.bashrc"
        default:     candidate = nil
        }
        guard let candidate, FileManager.default.fileExists(atPath: candidate) else { return nil }
        return candidate
    }

    /// Wraps `s` in single quotes for safe use in a shell command line,
    /// escaping any embedded single quotes.
    static func singleQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func openInFinder(path: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    static func openURL(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}
