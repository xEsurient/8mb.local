// 8mb.local menu bar app: supervises the bundled Python daemon and shows its status.
//
// - LSUIElement app (no Dock icon). The daemon runs with the bundled standalone
//   (non-framework) Python, so no "Python" rocket ever appears in the Dock.
// - The daemon is a child process in its own process group; quitting the app stops
//   it and any running ffmpeg. Crashes are restarted with backoff (2 s .. 60 s).
// - Config: ~/.8mb.local-daemon/.env (literal KEY=VALUE, written by install.sh).
// - Logs:   ~/Library/Logs/8mb.local/
// - macOS privacy prompts are attributed to this app (the responsible process),
//   so approvals stick as long as the app's signing identity stays the same.

import AppKit
import Darwin
import ServiceManagement

// MARK: - Paths

let home = FileManager.default.homeDirectoryForCurrentUser
let configDir = home.appendingPathComponent(".8mb.local-daemon")
let envURL = configDir.appendingPathComponent(".env")
let pidURL = configDir.appendingPathComponent("daemon.pid")
let logDir = home.appendingPathComponent("Library/Logs/8mb.local")
let outLog = logDir.appendingPathComponent("daemon.out.log")
let errLog = logDir.appendingPathComponent("daemon.err.log")
let bundledPython = Bundle.main.resourceURL!.appendingPathComponent("python/bin/python3").path
let daemonDir = Bundle.main.resourceURL!.appendingPathComponent("daemon").path

// MARK: - Config

struct AppError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

struct Config {
    var env: [String: String]
    var port: Int
    var key: String
}

func isDirectory(_ path: String) -> Bool {
    var isDir: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
}

func loadConfig() throws -> Config {
    guard let text = try? String(contentsOf: envURL, encoding: .utf8) else {
        throw AppError("Not configured: \(envURL.path) is missing. Run daemon/install.sh.")
    }
    var env: [String: String] = [:]
    for raw in text.components(separatedBy: "\n") {
        let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        if line.trimmingCharacters(in: .whitespaces).hasPrefix("#") { continue }
        guard let eq = line.firstIndex(of: "=") else { continue }
        let key = line[..<eq].trimmingCharacters(in: .whitespaces)
        if !key.isEmpty { env[key] = String(line[line.index(after: eq)...]) }
    }
    guard let p = env["DAEMON_PORT"], let port = Int(p), (1024...65535).contains(port) else {
        throw AppError("Invalid DAEMON_PORT in \(envURL.path)")
    }
    guard let key = env["DAEMON_API_KEY"], !key.isEmpty else {
        throw AppError("DAEMON_API_KEY is empty in \(envURL.path)")
    }
    for name in ["DAEMON_INPUT_ROOT", "DAEMON_OUTPUT_ROOT"] {
        guard let dir = env[name], isDirectory(dir) else {
            throw AppError("\(name) is not an existing folder (\(env[name] ?? "unset"))")
        }
    }
    return Config(env: env, port: port, key: key)
}

func lastLines(of url: URL, count: Int) -> [String] {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: size > 8192 ? size - 8192 : 0)
    let data = (try? handle.readToEnd()) ?? Data()
    let lines = String(decoding: data, as: UTF8.self)
        .components(separatedBy: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    return Array(lines.suffix(count))
}

/// Keep logs bounded: empty them on (re)start once they exceed 5 MB.
func trimLogs() {
    for url in [outLog, errLog] {
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
           size > 5 * 1024 * 1024 {
            try? Data().write(to: url)
        }
    }
}

// MARK: - Daemon supervisor

@MainActor
final class Supervisor {
    enum State: Equatable {
        case stopped
        case starting
        case running
        case waitingToRestart(Date)
        case failed(String)
    }

    private(set) var state: State = .stopped
    private(set) var config: Config?
    private(set) var pid: pid_t = 0
    private var startedAt = Date.distantPast
    private var restartDelay: TimeInterval = 2
    private var restartTimer: Timer?
    private var wantRunning = false
    var onChange: @MainActor () -> Void = {}

    func start() {
        wantRunning = true
        restartTimer?.invalidate()
        restartTimer = nil
        guard pid == 0 else { return }
        killStaleDaemon()

        let cfg: Config
        do { cfg = try loadConfig() } catch {
            // Configuration problems are not retried: fix the config and press Start.
            config = nil
            setState(.failed("\(error)"))
            return
        }
        config = cfg
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        trimLogs()

        var env = ProcessInfo.processInfo.environment
        for (k, v) in cfg.env { env[k] = v }
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PYTHONDONTWRITEBYTECODE"] = "1"  // never modify the signed bundle
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONNOUSERSITE"] = "1"
        env.removeValue(forKey: "PYTHONPATH")
        env.removeValue(forKey: "PYTHONHOME")

        let args = [bundledPython, "-m", "uvicorn", "daemon_app:app", "--app-dir", daemonDir,
                    "--host", "127.0.0.1", "--port", String(cfg.port), "--no-access-log"]

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, outLog.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_addopen(&actions, 2, errLog.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Own process group (so stop() also reaches ffmpeg), close all other fds.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)

        let argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var newPid: pid_t = 0
        let rc = posix_spawn(&newPid, bundledPython, &actions, &attr, argv, envp)
        guard rc == 0 else {
            setState(.failed("Could not start Python: \(String(cString: strerror(rc)))"))
            return
        }
        pid = newPid
        startedAt = Date()
        try? "\(newPid)\n".write(to: pidURL, atomically: true, encoding: .utf8)
        appendErrLog("app: started daemon pid \(newPid) on 127.0.0.1:\(cfg.port)")
        setState(.starting)
    }

    func stop(wait: Bool = false) {
        wantRunning = false
        restartTimer?.invalidate()
        restartTimer = nil
        guard pid > 0 else {
            if case .failed = state { return }
            setState(.stopped)
            return
        }
        let group = pid
        killpg(group, SIGTERM)
        if wait {
            // Used on quit: give uvicorn/ffmpeg up to 5 s, then force.
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if reap() { break }
                usleep(100_000)
            }
            if pid > 0 { killpg(group, SIGKILL); usleep(200_000); _ = reap() }
            killpg(group, SIGKILL)  // leftover ffmpeg children, if any
        } else {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if self.pid == group { killpg(group, SIGKILL) }
            }
        }
    }

    func restart() {
        if pid > 0 {
            stop(wait: true)
        }
        restartDelay = 2
        start()
    }

    /// Called by the app on every poll. Returns true if the child has exited.
    @discardableResult
    func reap() -> Bool {
        guard pid > 0 else { return false }
        var status: Int32 = 0
        guard waitpid(pid, &status, WNOHANG) == pid else { return false }
        let group = pid
        pid = 0
        killpg(group, SIGTERM)  // orphaned ffmpeg from a crashed daemon
        try? FileManager.default.removeItem(at: pidURL)

        let signal = status & 0x7f
        let reason = signal == 0 ? "exit code \((status >> 8) & 0xff)" : "signal \(signal)"
        appendErrLog("app: daemon exited (\(reason))")

        guard wantRunning else {
            setState(.stopped)
            return true
        }
        if Date().timeIntervalSince(startedAt) > 60 { restartDelay = 2 }
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, 60)
        setState(.waitingToRestart(Date().addingTimeInterval(delay)))
        restartTimer = Timer.scheduledTimer(timeInterval: delay, target: self,
                                            selector: #selector(restartTimerFired),
                                            userInfo: nil, repeats: false)
        return true
    }

    @objc private func restartTimerFired() {
        restartTimer = nil
        if wantRunning { start() }
    }

    func markHealthy(_ healthy: Bool) {
        guard pid > 0 else { return }
        if healthy {
            if state != .running { setState(.running) }
        } else if state == .running {
            setState(.starting)
        }
    }

    var lastError: String? { lastLines(of: errLog, count: 1).first }

    private func setState(_ s: State) {
        state = s
        onChange()
    }

    private func appendErrLog(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        guard let data = "\(stamp) \(message)\n".data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: errLog) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
            try? h.close()
        } else {
            try? data.write(to: errLog)
        }
    }

    /// A daemon left over from a crashed/killed app instance would hold the port.
    private func killStaleDaemon() {
        guard let text = try? String(contentsOf: pidURL, encoding: .utf8),
              let old = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), old > 1 else { return }
        try? FileManager.default.removeItem(at: pidURL)
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(old, &buf, UInt32(buf.count)) > 0 else { return }
        let path = String(cString: buf)
        // Only kill our own bundled Python (pid may have been reused by something else).
        guard path.contains("/Contents/Resources/python/") else { return }
        killpg(old, SIGTERM)
        usleep(1_000_000)
        killpg(old, SIGKILL)
    }
}

// MARK: - Status model (from GET /status)

struct Job {
    let name: String
    let codec: String
    let progress: Double?
    let speed: Double?
}

struct DaemonStatus {
    var ok = false
    var codecs: [String] = []
    var active: [Job] = []
    var queued: [Job] = []
}

func parseJobs(_ value: Any?) -> [Job] {
    guard let list = value as? [[String: Any]] else { return [] }
    return list.map {
        Job(name: $0["name"] as? String ?? "?",
            codec: $0["video_codec"] as? String ?? "",
            progress: $0["progress"] as? Double,
            speed: $0["speed_x"] as? Double)
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let supervisor = Supervisor()
    var statusItem: NSStatusItem!
    var status = DaemonStatus()
    var lastHealthyAt = Date.distantPast
    var pollTimer: Timer?
    var sigtermSource: DispatchSourceSignal?
    lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2
        return URLSession(configuration: cfg)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Single instance.
        let me = NSRunningApplication.current
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != me }) {
            NSApp.terminate(nil)
            return
        }

        // `pkill`/installer upgrades send SIGTERM: shut the daemon down cleanly.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { Task { @MainActor in NSApp.terminate(nil) } }
        src.resume()
        sigtermSource = src

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        registerLoginItemOnFirstRun()

        supervisor.onChange = { [weak self] in self?.refreshIcon() }
        supervisor.start()
        refreshIcon()

        pollTimer = Timer.scheduledTimer(timeInterval: 2, target: self, selector: #selector(poll),
                                         userInfo: nil, repeats: true)
        poll()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        supervisor.stop(wait: true)
        return .terminateNow
    }

    // MARK: Polling

    @objc func poll() {
        supervisor.reap()
        guard supervisor.pid > 0, let cfg = supervisor.config,
              let url = URL(string: "http://127.0.0.1:\(cfg.port)/status") else {
            status = DaemonStatus()
            refreshIcon()
            return
        }
        var req = URLRequest(url: url)
        req.setValue(cfg.key, forHTTPHeaderField: "X-API-Key")
        session.dataTask(with: req) { data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            var parsed: DaemonStatus?
            if code == 200, let data = data,
               let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                var s = DaemonStatus()
                s.ok = (json["status"] as? String) == "ok"
                s.codecs = json["codecs"] as? [String] ?? []
                s.active = parseJobs(json["active"])
                s.queued = parseJobs(json["queued"])
                parsed = s
            }
            Task { @MainActor in self.applyStatus(parsed) }
        }.resume()
    }

    func applyStatus(_ parsed: DaemonStatus?) {
        if let s = parsed {
            status = s
            lastHealthyAt = Date()
            supervisor.markHealthy(true)
        } else {
            status = DaemonStatus()
            supervisor.markHealthy(false)
        }
        refreshIcon()
    }

    // MARK: Icon

    func refreshIcon() {
        guard let button = statusItem?.button else { return }
        var symbol = "bolt.circle"
        var title = ""
        switch supervisor.state {
        case .stopped: symbol = "pause.circle"
        case .starting, .waitingToRestart: symbol = "hourglass"
        case .failed: symbol = "exclamationmark.triangle"
        case .running:
            if !status.ok {
                symbol = "exclamationmark.triangle"
            } else if !status.active.isEmpty {
                symbol = "bolt.circle.fill"
                let pcts = status.active.compactMap { $0.progress }
                if !pcts.isEmpty {
                    title = " \(Int(pcts.reduce(0, +) / Double(pcts.count)))%"
                }
            }
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "8mb.local")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeft
        button.title = title
        button.toolTip = statusLine()
        if let menu = statusItem.menu, menu.numberOfItems > 0 { rebuild(menu) }  // live update while open
    }

    func statusLine() -> String {
        let port = supervisor.config.map { "127.0.0.1:\($0.port)" } ?? ""
        switch supervisor.state {
        case .stopped: return "Stopped"
        case .starting: return "Starting on \(port)…"
        case .waitingToRestart(let at):
            return "Crashed, restarting in \(max(0, Int(at.timeIntervalSinceNow.rounded()))) s…"
        case .failed(let msg): return "Error: \(msg)"
        case .running:
            if !status.ok { return "Running on \(port), but no VideoToolbox encoders found" }
            if status.active.isEmpty && status.queued.isEmpty { return "Running on \(port), idle" }
            var s = "Encoding \(status.active.count) job\(status.active.count == 1 ? "" : "s")"
            if !status.queued.isEmpty { s += ", \(status.queued.count) queued" }
            return s
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild(menu) }

    func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ text: String, indent: Int = 0) {
            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.indentationLevel = indent
            menu.addItem(item)
        }
        func action(_ title: String, _ sel: Selector, key: String = "", enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
            return item
        }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        info("8mb.local VideoToolbox daemon (v\(version))")
        info(statusLine())
        for job in status.active {
            var line = job.name
            if let p = job.progress { line += " · \(Int(p))%" }
            if let s = job.speed, s > 0 { line += String(format: " · %.1f×", s) }
            if !job.codec.isEmpty { line += " · \(job.codec.replacingOccurrences(of: "_videotoolbox", with: ""))" }
            info(line, indent: 1)
        }
        for job in status.queued { info("\(job.name) · queued", indent: 1) }
        if case .running = supervisor.state, !status.codecs.isEmpty {
            info("Encoders: \(status.codecs.joined(separator: ", "))", indent: 1)
        }
        switch supervisor.state {
        case .failed, .waitingToRestart:
            if let err = supervisor.lastError {
                info(String(err.prefix(90)), indent: 1)
            }
        default: break
        }

        menu.addItem(.separator())
        let running = supervisor.pid > 0
        if running {
            _ = action("Stop Daemon", #selector(stopDaemon))
        } else {
            _ = action("Start Daemon", #selector(startDaemon))
        }
        _ = action("Restart Daemon", #selector(restartDaemon), enabled: running)

        menu.addItem(.separator())
        _ = action("Copy Docker .env Settings", #selector(copySettings), enabled: supervisor.config != nil)
        _ = action("Open Error Log", #selector(openErrorLog))
        _ = action("Open Logs Folder", #selector(openLogs))
        _ = action("Open Config Folder", #selector(openConfig))

        menu.addItem(.separator())
        let login = action("Open at Login", #selector(toggleLoginItem))
        switch SMAppService.mainApp.status {
        case .enabled: login.state = .on
        case .requiresApproval:
            login.state = .mixed
            login.title = "Open at Login (needs approval in System Settings)"
        default: login.state = .off
        }

        menu.addItem(.separator())
        _ = action("Quit 8mb.local (stops the daemon)", #selector(quit), key: "q")
    }

    // MARK: Actions

    @objc func startDaemon() { supervisor.start(); poll() }
    @objc func stopDaemon() { supervisor.stop() }
    @objc func restartDaemon() { supervisor.restart(); poll() }
    @objc func quit() { NSApp.terminate(nil) }

    @objc func copySettings() {
        guard let cfg = supervisor.config else { return }
        let text = "DAEMON_URL=http://host.docker.internal:\(cfg.port)\nDAEMON_API_KEY=\(cfg.key)\n"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func openErrorLog() {
        if FileManager.default.fileExists(atPath: errLog.path) {
            NSWorkspace.shared.open(errLog)
        } else {
            openLogs()
        }
    }

    @objc func openLogs() {
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(logDir)
    }

    @objc func openConfig() { NSWorkspace.shared.open(configDir) }

    @objc func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not change Open at Login"
            alert.informativeText = "\(error.localizedDescription)\n\nYou can add 8mb.local manually in System Settings > General > Login Items."
            alert.runModal()
        }
    }

    /// Enable "Open at Login" once; respect the user's choice afterwards.
    func registerLoginItemOnFirstRun() {
        let key = "didOfferLoginItem"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        if SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()
        }
    }
}

@main
enum EightMBApp {
    @MainActor static func main() {
        // Used by install.sh --headless / uninstall.sh before deleting the app.
        if CommandLine.arguments.contains("--unregister-login-item") {
            try? SMAppService.mainApp.unregister()
            exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate  // weak reference: keep `delegate` alive for the app's lifetime
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
