// Claude Personas — menu-bar app for running several Claude accounts side by side.
// See SPEC.md. AppKit only, no SwiftUI.

import AppKit
import ServiceManagement

// MARK: - Model

struct Profile: Codable {
    var id: String
    var name: String
    var isDefault: Bool?
    var desktopDataDir: String?
    var claudeConfigDir: String?

    var isDefaultProfile: Bool { isDefault == true }
    var expandedDataDir: String? { desktopDataDir.map(expand) }
    var expandedConfigDir: String? { claudeConfigDir.map(expand) }
}

struct Config: Codable {
    var claudeAppPath: String?
    var terminalApp: String?
    var recentFolders: [String]?
    var profiles: [Profile]

    static let initial = Config(
        claudeAppPath: "/Applications/Claude.app",
        terminalApp: "/System/Applications/Utilities/Terminal.app",
        recentFolders: [],
        profiles: [
            Profile(id: "personal", name: "Personal", isDefault: true,
                    desktopDataDir: nil, claudeConfigDir: nil),
            Profile(id: "work", name: "Work", isDefault: nil,
                    desktopDataDir: "~/ClaudePersonas/work",
                    claudeConfigDir: "~/.claude-work"),
        ])
}

func expand(_ path: String) -> String {
    let p = (path as NSString).expandingTildeInPath
    return (p as NSString).standardizingPath
}

func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}

// MARK: - Paths

enum Paths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Claude Personas", isDirectory: true)
        // Before the rename the app was "Claude Profiles": carry its settings over once.
        let old = base.appendingPathComponent("Claude Profiles", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) && fm.fileExists(atPath: old.path) {
            try? fm.moveItem(at: old, to: dir)
        }
        return dir
    }()
    static let config = support.appendingPathComponent("profiles.json")
    static let launchers = support.appendingPathComponent("launchers", isDirectory: true)
}

// MARK: - Config store

final class ConfigStore {
    private(set) var config: Config = .initial

    /// Loads the config. Returns an error message if the file is invalid
    /// (the previous good config is kept and the file is not touched).
    @discardableResult
    func load() -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        guard fm.fileExists(atPath: Paths.config.path) else {
            config = .initial
            save()
            return nil
        }
        do {
            let data = try Data(contentsOf: Paths.config)
            let decoded = try JSONDecoder().decode(Config.self, from: data)
            if let problem = validate(decoded) { return problem }
            config = decoded
            return nil
        } catch {
            return "Could not read \(abbreviate(Paths.config.path)):\n\(error)"
        }
    }

    private func validate(_ c: Config) -> String? {
        let defaults = c.profiles.filter { $0.isDefaultProfile }
        if defaults.count != 1 { return "Exactly one profile must have \"isDefault\": true (found \(defaults.count))." }
        let ids = c.profiles.map { $0.id }
        for p in c.profiles where p.id.range(of: "^[a-z0-9-]+$", options: .regularExpression) == nil {
            return "Profile \"\(p.name)\": id must use only a-z, 0-9 and -."
        }
        if Set(ids).count != ids.count { return "Profile ids must be unique." }
        for p in c.profiles where !p.isDefaultProfile {
            guard let d = p.desktopDataDir, let cfg = p.claudeConfigDir, !d.isEmpty, !cfg.isEmpty else {
                return "Profile \"\(p.name)\" needs desktopDataDir and claudeConfigDir."
            }
            if !expand(d).hasPrefix("/") || !expand(cfg).hasPrefix("/") {
                return "Profile \"\(p.name)\": paths must be absolute or start with ~."
            }
        }
        return nil
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(config) {
            try? data.write(to: Paths.config, options: .atomic)
        }
    }

    /// Re-reads the file first, so hand edits are picked up rather than overwritten.
    /// Returns an error message, and changes nothing, if the file is invalid.
    @discardableResult
    func update(_ change: (inout Config) -> Void) -> String? {
        if FileManager.default.fileExists(atPath: Paths.config.path), let problem = load() { return problem }
        change(&config)
        save()
        return nil
    }
}

/// Lower-case ASCII id (`[a-z0-9-]`) for a profile name, not clashing with `existing`.
func profileID(for name: String, existing: Set<String>) -> String {
    let latin = name.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? name
    var base = latin.lowercased()
        .map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined()
    base = base.split(separator: "-").joined(separator: "-")
    if base.isEmpty { base = "profile" }
    var id = base
    var n = 2
    while existing.contains(id) { id = "\(base)-\(n)"; n += 1 }
    return id
}

/// The environment handed to a new Claude Desktop instance. Claude variables inherited
/// from whatever started this app (a Claude Code shell, say) are dropped, so one
/// profile's account or endpoint settings never leak into another.
func desktopEnvironment(from inherited: [String: String], configDir: String?) -> [String: String] {
    var env = inherited.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC_") }
    if let configDir { env["CLAUDE_CONFIG_DIR"] = configDir }
    return env
}

// MARK: - Claude Desktop instances

struct RunningInstance {
    let pid: pid_t
    let dataDir: String?   // nil = default instance
}

enum ClaudeDesktop {
    static let bundleID = "com.anthropic.claudefordesktop"

    static func appURL(configPath: String?) -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { return url }
        let path = expand(configPath ?? "/Applications/Claude.app")
        return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
    }

    /// Main (non-helper) Claude Desktop processes, with their --user-data-dir.
    static func runningInstances(appURL: URL) -> [RunningInstance] {
        let executable = Bundle(url: appURL)?.executableURL?.path
            ?? appURL.appendingPathComponent("Contents/MacOS/Claude").path
        guard let output = run("/bin/ps", ["-xww", "-U", String(getuid()), "-o", "pid=,command="]) else { return [] }
        var result: [RunningInstance] = []
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(of: " "), let pid = pid_t(line[..<space]) else { continue }
            let command = line[line.index(after: space)...].trimmingCharacters(in: .whitespaces)
            guard command == executable || command.hasPrefix(executable + " ") else { continue }
            guard !command.contains("--type=") else { continue }
            result.append(RunningInstance(pid: pid, dataDir: userDataDir(in: command)))
        }
        return result
    }

    /// True while Claude's installer (Squirrel's ShipIt) is waiting to install an update
    /// or installing one. It starts installing only once every Claude instance has quit.
    static func updaterIsRunning() -> Bool {
        guard let output = run("/bin/ps", ["-xww", "-U", String(getuid()), "-o", "command="]) else { return false }
        return output.contains("/Squirrel.framework/Resources/ShipIt \(bundleID).ShipIt")
    }

    private static func userDataDir(in command: String) -> String? {
        guard let range = command.range(of: "--user-data-dir=") else { return nil }
        var rest = command[range.upperBound...]
        // Our launcher never quotes; stop at the next " --" flag if any.
        if let next = rest.range(of: " --") { rest = rest[..<next.lowerBound] }
        let value = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        return expand(value)
    }

    static func instance(for profile: Profile, in instances: [RunningInstance]) -> RunningInstance? {
        if profile.isDefaultProfile { return instances.first { $0.dataDir == nil } }
        guard let dir = profile.expandedDataDir else { return nil }
        return instances.first { $0.dataDir == dir }
    }

    static func run(_ tool: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Menu-bar icon

/// The app icon's two overlapping accounts, as a template image so macOS tints it
/// for light and dark menu bars.
func menuBarIcon() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect {
            CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
        }
        func avatar(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            context.setBlendMode(.normal)
            context.fillEllipse(in: circle(x, y, r))
            context.saveGState()
            context.addEllipse(in: circle(x, y, r))
            context.clip()
            context.setBlendMode(.clear)   // cut the silhouette out of the disc
            context.fillEllipse(in: circle(x, y + r * 0.24, r * 0.36))
            context.fillEllipse(in: CGRect(x: x - r * 0.68, y: y - r * 1.18, width: r * 1.36, height: r * 1.08))
            context.restoreGState()
        }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(NSColor.black.cgColor)
        avatar(6.4, 11.6, 5.8)
        context.setBlendMode(.clear)       // gap between the two discs
        context.fillEllipse(in: circle(11.4, 6.6, 7.4))
        avatar(11.4, 6.6, 6.2)
        context.endTransparencyLayer()
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Claude Personas"
    return image
}

// MARK: - App delegate / menu

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let store = ConfigStore()
    private let menu = NSMenu()
    private var isUpdating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = menuBarIcon()
            button.toolTip = "Claude Personas"
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        if let error = store.load() { showAlert("Profiles file has a problem", error) }
        rebuildMenu()
    }

    // Rebuild each time the menu opens so running state is current.
    func menuNeedsUpdate(_ menu: NSMenu) { rebuildMenu() }

    private func rebuildMenu() {
        menu.removeAllItems()
        let config = store.config
        let appURL = ClaudeDesktop.appURL(configPath: config.claudeAppPath)
        let running = appURL.map { ClaudeDesktop.runningInstances(appURL: $0) } ?? []

        let header = NSMenuItem(title: "Claude Personas", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if appURL == nil {
            let warn = NSMenuItem(title: "⚠︎ Claude Desktop not found", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }
        menu.addItem(.separator())

        for profile in config.profiles {
            let instance = ClaudeDesktop.instance(for: profile, in: running)
            let title = profile.name + (profile.isDefaultProfile ? " (default)" : "")
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.image = statusDot(running: instance != nil)
            item.submenu = profileMenu(profile, instance: instance, desktopAvailable: appURL != nil)
            menu.addItem(item)
        }

        if isUpdating {
            menu.addItem(.separator())
            let busy = NSMenuItem(title: "Updating Claude…", action: nil, keyEquivalent: "")
            busy.isEnabled = false
            menu.addItem(busy)
        } else if !running.isEmpty && ClaudeDesktop.updaterIsRunning() {
            menu.addItem(.separator())
            menu.addItem(action("Restart All to Update Claude…", #selector(restartAllToUpdate)))
        }

        menu.addItem(.separator())
        menu.addItem(action("Add Profile…", #selector(addProfile)))
        menu.addItem(action("Edit profiles.json", #selector(editConfig)))
        menu.addItem(action("Reload Profiles", #selector(reloadConfig)))
        menu.addItem(.separator())
        let login = action("Launch at Login", #selector(toggleLaunchAtLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(action("About Claude Personas", #selector(about)))
        let quit = NSMenuItem(title: "Quit Claude Personas", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func profileMenu(_ profile: Profile, instance: RunningInstance?, desktopAvailable: Bool) -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false

        let open = action(instance == nil ? "Open Claude Desktop" : "Focus Claude Desktop",
                          #selector(openDesktop(_:)), profile.id)
        open.isEnabled = desktopAvailable && !isUpdating
        sub.addItem(open)
        sub.addItem(action("Claude Code in Terminal", #selector(openTerminalHome(_:)), profile.id))
        sub.addItem(action("Claude Code in Folder…", #selector(openTerminalInFolder(_:)), profile.id))

        let recents = (store.config.recentFolders ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        if !recents.isEmpty {
            let recentItem = NSMenuItem(title: "Recent Folders", action: nil, keyEquivalent: "")
            let recentMenu = NSMenu()
            for folder in recents {
                let i = action(abbreviate(folder), #selector(openTerminalRecent(_:)), "\(profile.id)\n\(folder)")
                recentMenu.addItem(i)
            }
            recentItem.submenu = recentMenu
            sub.addItem(recentItem)
        }

        sub.addItem(.separator())
        if instance != nil {
            sub.addItem(action("Quit Claude Desktop", #selector(quitDesktop(_:)), profile.id))
        }
        sub.addItem(action("Show Config Folders in Finder", #selector(revealFolders(_:)), profile.id))
        if !profile.isDefaultProfile {
            sub.addItem(action("Remove Profile…", #selector(removeProfile(_:)), profile.id))
        }
        return sub
    }

    private func action(_ title: String, _ selector: Selector, _ represented: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.representedObject = represented
        return item
    }

    private func statusDot(running: Bool) -> NSImage {
        let size = NSSize(width: 10, height: 10)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            if running {
                NSColor.systemGreen.setFill(); path.fill()
            } else {
                NSColor.tertiaryLabelColor.setStroke(); path.lineWidth = 1.2; path.stroke()
            }
            return true
        }
        return image
    }

    private func profile(from sender: Any?) -> Profile? {
        guard let id = (sender as? NSMenuItem)?.representedObject as? String else { return nil }
        let key = id.split(separator: "\n").first.map(String.init) ?? id
        return store.config.profiles.first { $0.id == key }
    }

    // MARK: Desktop actions

    @objc private func openDesktop(_ sender: Any?) {
        guard let profile = profile(from: sender) else { return }
        guard let appURL = ClaudeDesktop.appURL(configPath: store.config.claudeAppPath) else {
            showAlert("Claude Desktop not found", "Looked for bundle \(ClaudeDesktop.bundleID) and \(store.config.claudeAppPath ?? "/Applications/Claude.app").")
            return
        }
        let running = ClaudeDesktop.runningInstances(appURL: appURL)
        if let instance = ClaudeDesktop.instance(for: profile, in: running),
           let app = NSRunningApplication(processIdentifier: instance.pid) {
            app.activate(options: [.activateAllWindows])
            return
        }
        launchDesktop(profile, appURL: appURL)
    }

    private func launchDesktop(_ profile: Profile, appURL: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        var profileConfigDir: String?
        if !profile.isDefaultProfile, let dataDir = profile.expandedDataDir, let configDir = profile.expandedConfigDir {
            ensureDirectory(dataDir)
            ensureDirectory(configDir)
            configuration.arguments = ["--user-data-dir=\(dataDir)"]
            profileConfigDir = configDir
        }
        configuration.environment = desktopEnvironment(from: ProcessInfo.processInfo.environment,
                                                       configDir: profileConfigDir)
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
            if let error {
                DispatchQueue.main.async { self.showAlert("Could not open Claude Desktop", error.localizedDescription) }
            }
        }
    }

    @objc private func quitDesktop(_ sender: Any?) {
        guard let profile = profile(from: sender),
              let appURL = ClaudeDesktop.appURL(configPath: store.config.claudeAppPath),
              let instance = ClaudeDesktop.instance(for: profile, in: ClaudeDesktop.runningInstances(appURL: appURL)),
              let app = NSRunningApplication(processIdentifier: instance.pid) else { return }
        app.terminate()
    }

    // MARK: Update

    /// Claude's installer waits until every instance has quit, so with several profiles
    /// open an update never installs. Quit them all, let it install, then reopen them.
    @objc private func restartAllToUpdate() {
        guard !isUpdating, let appURL = ClaudeDesktop.appURL(configPath: store.config.claudeAppPath) else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Restart all Claude windows to update?"
        alert.informativeText = "Every open profile quits, the update installs, and the same profiles open again.\n\nClaude Code sessions running in Claude Desktop will stop. Claude Code in Terminal is not affected."
        alert.addButton(withTitle: "Restart All")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // Read the running instances after the dialog: they may have changed meanwhile.
        let running = ClaudeDesktop.runningInstances(appURL: appURL)
        let toReopen = store.config.profiles.filter { ClaudeDesktop.instance(for: $0, in: running) != nil }
        let known = Set(toReopen.compactMap { ClaudeDesktop.instance(for: $0, in: running)?.pid })
        guard running.allSatisfy({ known.contains($0.pid) }) else {
            showAlert("Could not restart Claude", "A Claude window that doesn't belong to any profile is open. Quit it, then try again.")
            return
        }

        isUpdating = true
        running.forEach { NSRunningApplication(processIdentifier: $0.pid)?.terminate() }
        poll(timeout: 60, until: { ClaudeDesktop.runningInstances(appURL: appURL).isEmpty }) { allQuit in
            guard allQuit else {
                self.finishUpdate(reopening: toReopen,
                                  problem: "Not every Claude window quit, so the update was not installed.")
                return
            }
            // The installer hands over to a second process when it finishes, so only
            // count it as done once it has been gone for a few checks in a row.
            var quietChecks = 0
            self.poll(timeout: 180, until: {
                quietChecks = ClaudeDesktop.updaterIsRunning() ? 0 : quietChecks + 1
                return quietChecks >= 4
            }) { installed in
                self.finishUpdate(reopening: toReopen,
                                  problem: installed ? nil : "The update did not finish installing in time.")
            }
        }
    }

    /// Opens the given profiles unless they are already running (the installer may have
    /// reopened the default one itself).
    private func finishUpdate(reopening profiles: [Profile], problem: String?) {
        isUpdating = false
        if let appURL = ClaudeDesktop.appURL(configPath: store.config.claudeAppPath) {
            let running = ClaudeDesktop.runningInstances(appURL: appURL)
            for profile in profiles where ClaudeDesktop.instance(for: profile, in: running) == nil {
                launchDesktop(profile, appURL: appURL)
            }
        }
        if let problem { showAlert("Claude was not updated", problem) }
    }

    /// Checks `condition` twice a second; calls `completion` with false on timeout.
    private func poll(timeout: TimeInterval, until condition: @escaping () -> Bool,
                      completion: @escaping (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        let timer = Timer(timeInterval: 0.5, repeats: true) { timer in
            let met = condition()
            guard met || Date() > deadline else { return }
            timer.invalidate()
            completion(met)
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: Terminal actions

    @objc private func openTerminalHome(_ sender: Any?) {
        guard let profile = profile(from: sender) else { return }
        openTerminal(profile, folder: NSHomeDirectory())
    }

    @objc private func openTerminalInFolder(_ sender: Any?) {
        guard let profile = profile(from: sender) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open in Claude Code"
        panel.message = "Choose a folder to start Claude Code in (\(profile.name) profile)"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        rememberFolder(url.path)
        openTerminal(profile, folder: url.path)
    }

    @objc private func openTerminalRecent(_ sender: Any?) {
        guard let profile = profile(from: sender),
              let payload = (sender as? NSMenuItem)?.representedObject as? String else { return }
        let parts = payload.split(separator: "\n", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        rememberFolder(parts[1])
        openTerminal(profile, folder: parts[1])
    }

    private func rememberFolder(_ path: String) {
        store.update { c in
            var list = (c.recentFolders ?? []).filter { $0 != path && FileManager.default.fileExists(atPath: $0) }
            list.insert(path, at: 0)
            c.recentFolders = Array(list.prefix(8))
        }
    }

    private func openTerminal(_ profile: Profile, folder: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.launchers, withIntermediateDirectories: true)
        // Drop inherited Claude variables (including CLAUDE_CONFIG_DIR); the login shell
        // started below sets again whatever the user's own startup files define.
        var lines = ["#!/bin/zsh", "unset -m 'CLAUDE*' 'ANTHROPIC_*'"]
        // The login shell re-reads the user's startup files, which could override
        // CLAUDE_CONFIG_DIR, so a private copy is re-applied right before `claude` runs.
        var inner = "claude; exec /bin/zsh -il"
        if !profile.isDefaultProfile, let configDir = profile.expandedConfigDir {
            ensureDirectory(configDir)
            lines.append("export CLAUDE_PERSONAS_CONFIG_DIR=\(shellQuote(configDir))")
            lines.append("export CLAUDE_CONFIG_DIR=\"$CLAUDE_PERSONAS_CONFIG_DIR\"")
            inner = "if [[ $CLAUDE_CONFIG_DIR != \"$CLAUDE_PERSONAS_CONFIG_DIR\" ]]; then "
                + "print -u2 \"Warning: a shell startup file changed CLAUDE_CONFIG_DIR; using the profile setting for claude.\"; fi; "
                + "export CLAUDE_CONFIG_DIR=$CLAUDE_PERSONAS_CONFIG_DIR; " + inner
        }
        lines.append("export CLAUDE_PROFILE=\(shellQuote(profile.name))")
        lines.append("cd \(shellQuote(folder)) || cd ~")
        lines.append("printf '\\033]0;Claude Code — %s\\007' \"$CLAUDE_PROFILE\"")
        lines.append("echo \"Claude Code — $CLAUDE_PROFILE profile (config: ${CLAUDE_CONFIG_DIR:-~/.claude})\"")
        lines.append("exec /bin/zsh -il -c '\(inner)'")
        let script = Paths.launchers.appendingPathComponent("\(profile.id).command")
        do {
            try (lines.joined(separator: "\n") + "\n").write(to: script, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        } catch {
            showAlert("Could not write launcher", error.localizedDescription)
            return
        }
        let terminal = URL(fileURLWithPath: expand(store.config.terminalApp ?? "/System/Applications/Utilities/Terminal.app"))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: configuration) { _, error in
            if let error {
                DispatchQueue.main.async { self.showAlert("Could not open the terminal", error.localizedDescription) }
            }
        }
    }

    // MARK: Profile management

    @objc private func addProfile() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Add Profile"
        alert.informativeText = "Name the profile (for example \"Client X\"). It gets its own Claude Desktop data folder and Claude Code config folder.\n\nTip: when the new Claude window asks you to sign in, use a private browser window so you don't reuse the browser's current Claude login."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Profile name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }

        var added: Profile?
        let problem = store.update { c in
            let id = profileID(for: name, existing: Set(c.profiles.map { $0.id }))
            let profile = Profile(id: id, name: name, isDefault: nil,
                                  desktopDataDir: "~/ClaudePersonas/\(id)",
                                  claudeConfigDir: "~/.claude-\(id)")
            c.profiles.append(profile)
            added = profile
        }
        if let problem { showNotSaved(problem); return }
        if let dir = added?.expandedDataDir { ensureDirectory(dir) }
        if let dir = added?.expandedConfigDir { ensureDirectory(dir) }
        rebuildMenu()
    }

    @objc private func removeProfile(_ sender: Any?) {
        guard let profile = profile(from: sender), !profile.isDefaultProfile else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Remove \"\(profile.name)\"?"
        alert.informativeText = "This only removes it from the menu. Its folders stay on disk:\n\(abbreviate(profile.expandedDataDir ?? ""))\n\(abbreviate(profile.expandedConfigDir ?? ""))"
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let problem = store.update({ $0.profiles.removeAll { $0.id == profile.id } }) { showNotSaved(problem) }
        rebuildMenu()
    }

    @objc private func revealFolders(_ sender: Any?) {
        guard let profile = profile(from: sender) else { return }
        var urls: [URL] = []
        if profile.isDefaultProfile {
            urls.append(URL(fileURLWithPath: expand("~/.claude")))
            urls.append(URL(fileURLWithPath: expand("~/Library/Application Support/Claude")))
        } else {
            if let d = profile.expandedDataDir { ensureDirectory(d); urls.append(URL(fileURLWithPath: d)) }
            if let c = profile.expandedConfigDir { ensureDirectory(c); urls.append(URL(fileURLWithPath: c)) }
        }
        NSWorkspace.shared.activateFileViewerSelecting(urls.filter { FileManager.default.fileExists(atPath: $0.path) })
    }

    @objc private func editConfig() {
        NSWorkspace.shared.open([Paths.config],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func reloadConfig() {
        if let error = store.load() { showAlert("Profiles file has a problem", error + "\n\nKeeping the previous profiles.") }
        rebuildMenu()
    }

    // MARK: Misc

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            showAlert("Launch at Login", error.localizedDescription)
        }
        rebuildMenu()
    }

    @objc private func about() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "Run several Claude accounts side by side.\nProfiles: \(abbreviate(Paths.config.path))")
        ])
    }

    private func ensureDirectory(_ path: String) {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    private func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func showNotSaved(_ problem: String) {
        showAlert("Change not saved", problem + "\n\nFix profiles.json, then try again.")
    }

    private func showAlert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
