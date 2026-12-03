import Foundation

/// Runs the TeX compiler and the SyncTeX helper inside a macOS sandbox (Seatbelt, via
/// /usr/bin/sandbox-exec) that denies everything by default.
///
/// Why: TeX is a programming language, and a document, or any package it loads, is code. Tectonic's
/// --untrusted mode and TeX Live's -no-shell-escape only stop shell commands. They do not stop
/// \input or \openin reading any file (e.g. ~/.ssh) into the PDF, or \openout writing anywhere
/// (e.g. ~/Library/LaunchAgents) (CVE-2026-105744, CVE-2026-85618, CVE-2025-26525). TeX Live 2026
/// also dropped openin_any. LuaTeX before 1.17 let Lua run shell commands even with shell escape
/// off (CVE-2023-32700). Text filters on the source are bypassed by ^^ escapes and \csname, so
/// the boundary has to be the operating system's.
///
/// The profile starts from (deny default) and adds back only what a build needs:
/// - read: system folders, the compiler's own folder, the project, the output folder, the
///   package cache and folder, fonts, and (TeX Live) its installation and per-user TeX folders.
///   Nothing else in the home folder or on other volumes.
/// - write: the output folder, the temporary folder, and the compiler's cache (built-in) or
///   TeX Live's per-user cache (TEXMFVAR). Never the project, the home folder or startup items.
/// - run: only the compiler and, for TeX Live, its own programs, sh and perl (latexmk).
/// - network: none, except a built-in build after a click on Install (Tectonic downloads).
/// - no Launch Services, Apple Events or other system services beyond the base system profile
///   and the font server, and no mounting (the published escapes from allow-default profiles).
///
/// Paths reach the profile only as parameters (-D), never inside its text, so a folder name
/// can't change the rules. If sandbox-exec is missing the compiler doesn't run (fails closed).
struct Sandbox {
    static let tool = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: tool.path) }

    /// Folders (or files) whose contents may be read.
    var readable: [URL] = []
    /// Folders the process may create, change and delete files in (and read).
    var writable: [URL] = []
    /// Programs that may run: a file, or a folder whose programs may all run.
    var executables: [URL] = []
    /// Interpreters and plain tools a TeX Live build needs: latexmk is a perl script started
    /// through env, and runs the engine through sh.
    var allowScriptInterpreters = false
    var network = false

    /// The real path, as the sandbox sees it (/var → /private/var, symbolic links resolved).
    static func real(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    /// The user's own folders a TeX installation reads: fonts, personal TeX trees and settings.
    static var userTeXFolders: [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        var folders = ["Library/Fonts", "Library/texmf", "Library/texlive", "texmf", ".latexmkrc", ".config/latexmk"].map { home.appendingPathComponent($0) }
        // TeX Live's per-user trees outside MacTeX: ~/.texlive2026 and so on.
        let dots = ((try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []).filter { $0.hasPrefix(".texlive") }
        folders += dots.map { home.appendingPathComponent($0) }
        return folders
    }

    /// The profile text. It holds no paths: each one is a numbered parameter.
    func profile() -> (text: String, parameters: [String]) {
        var parameters: [String] = []
        func params(_ urls: [URL], _ make: (String) -> String) -> String {
            urls.map { url -> String in
                parameters.append(Sandbox.real(url))
                return make("(param \"P\(parameters.count - 1)\")")
            }.joined(separator: " ")
        }
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        var lines = [
            "(version 1)",
            "(deny default)",
            "(import \"system.sb\")",
            "(allow process-fork)",
            "(allow signal (target same-sandbox))",
            // stat() anywhere (names and sizes only, not contents or listings), for path lookups.
            "(allow file-read-metadata)",
            "(allow file-read* (subpath \"/usr\") (subpath \"/bin\") (subpath \"/Library/Fonts\") (subpath \"/private/etc\"))",
            // CoreText (XeTeX font lookup) asks the font server.
            "(allow mach-lookup (global-name \"com.apple.fonts\") (global-name \"com.apple.FontObjectsServer\"))",
            "(allow file-read* file-write* \(params([tmp]) { "(subpath \($0))" }))",
        ]
        if !readable.isEmpty { lines.append("(allow file-read* \(params(readable) { "(subpath \($0))" }))") }
        if !writable.isEmpty { lines.append("(allow file-read* file-write* \(params(writable) { "(subpath \($0))" }))") }
        if !executables.isEmpty {
            lines.append("(allow process-exec file-map-executable file-read* \(params(executables) { "(subpath \($0))" }))")
        }
        if allowScriptInterpreters {
            // Plain Unix tools latexmk and TeX Live scripts call; they get the same file and
            // network limits. Not open, osascript, launchctl or curl.
            let tools = ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/cat", "/bin/cp", "/bin/mv", "/bin/rm", "/bin/mkdir", "/bin/ls", "/bin/echo", "/bin/test", "/bin/expr", "/bin/date",
                         "/usr/bin/env", "/usr/bin/basename", "/usr/bin/dirname", "/usr/bin/grep", "/usr/bin/egrep", "/usr/bin/sed", "/usr/bin/awk", "/usr/bin/tr",
                         "/usr/bin/head", "/usr/bin/tail", "/usr/bin/sort", "/usr/bin/uniq", "/usr/bin/wc", "/usr/bin/uname", "/usr/bin/which", "/usr/bin/touch", "/usr/bin/cmp", "/usr/bin/diff"]
            lines.append("(allow process-exec " + tools.map { "(literal \"\($0)\")" }.joined(separator: " ") + ##" (regex "^/usr/bin/perl[0-9.]*$"))"##)
        }
        if network {
            lines += [
                "(system-network)",
                "(allow network-outbound (remote tcp) (literal \"/private/var/run/mDNSResponder\"))",
                "(allow file-read* (subpath \"/Library/Keychains\") (subpath \"/private/var/db/mds\") (subpath \"/Library/Security\"))",
            ]
        }
        return (lines.joined(separator: "\n"), parameters)
    }

    /// sandbox-exec's path and arguments that run `executable args` inside this sandbox.
    func wrap(_ executable: URL, _ arguments: [String]) -> (URL, [String]) {
        let (text, parameters) = profile()
        var args = ["-p", text]
        for (i, value) in parameters.enumerated() { args += ["-D", "P\(i)=\(value)"] }
        return (Sandbox.tool, args + [executable.path] + arguments)
    }

    /// The environment for a sandboxed tool: the app's, without variables that change where
    /// TeX, Lua, Perl, the shell or the dynamic linker look for code or settings.
    static func cleanEnvironment(_ env: [String: String]) -> [String: String] {
        let prefixes = ["DYLD_", "TEXMF", "TECTONIC_", "LUA_", "PERL5", "KPATHSEA"]
        let names: Set<String> = ["TEXINPUTS", "TEXFONTS", "OSFONTDIR", "BIBINPUTS", "BSTINPUTS", "LUAINPUTS", "TEXFORMATS",
                                  "PERLLIB", "BASH_ENV", "ENV", "SHELLOPTS", "LATEXMKRCSYS", "SYNCTEX_VIEWER", "SYNCTEX_EDITOR", "shell_escape", "openout_any", "openin_any"]
        return env.filter { key, _ in !names.contains(key) && !prefixes.contains(where: { key.hasPrefix($0) }) }
    }
}
