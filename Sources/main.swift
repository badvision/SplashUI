import AppKit
import WebKit
import QuartzCore
import Foundation
import Darwin

// MARK: - Configuration

enum Cfg {
    static let host = "127.0.0.1"
    static let logLink = "/tmp/splash-standalone.log"
}

// D9: the SPLASH_* env contract is retired. The engine launch is planned from
// config.json by `planLaunch` (ui_logic.swift); AppDelegate wires it with the
// real FS closures below. Nothing reads the process environment for engine
// configuration.

/// planLaunch's `fileContents`: the file's UTF-8 text, nil when absent.
func fileContents(_ path: String) -> String? {
    guard let d = FileManager.default.contents(atPath: path) else { return nil }
    return String(data: d, encoding: .utf8)
}

/// planLaunch's `listDir`: the dir's entry names, nil when not a directory.
func listDir(_ path: String) -> [String]? {
    (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? nil
}

// MARK: - Process helpers

func serverPids(port: Int) -> [Int32] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    // Bracket, not dot: a dot would also match a *concurrent pgrep's own argv* (the
    // pattern text appears there verbatim), which looks like a phantom server.
    p.arguments = ["-f", "server[.]server.*--port " + String(port)]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return [] }
    p.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let text = String(data: data, encoding: .utf8) ?? ""
    return text.split(separator: "\n").compactMap { Int32($0) }
}

// Is anything listening on the engine port? Ground truth for "a server exists" —
// a raw socket connect: no child process, no pgrep, immune to spawn flakiness.
func portAlive(port: Int, host: String = Cfg.host) -> Bool {
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = UInt16(port).bigEndian
    addr.sin_addr = in_addr(s_addr: inet_addr(host))
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    let ok = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    return ok == 0
}

func processUptime(_ pid: Int32) -> Double {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-o", "etimes=", "-p", String(pid)]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return 0 }
    p.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return Double((String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
}

// MARK: - Server lifecycle

final class ServerProc {
    private(set) var process: Process?
    private(set) var launchedByApp = false
    private(set) var userStopped = false
    private(set) var pendingRestart = false
    private(set) var restartsExhausted = false
    // Launch-failure record (surfaced in the panel + engine log) and retry bookkeeping.
    private(set) var lastLaunchError: LaunchError?
    private(set) var launchFailRetries = 0
    // True once the app has started (or adopted) a server that is serving: the
    // auto-quit policy only applies to a service that actually ran.
    private(set) var everUp = false
    private var launchReady = false
    private var launchDate = Date()
    private var restartDates: [Date] = []
    private var outHandle: FileHandle?
    // D13: the session baseline from the last successful launch or adoption
    // (nil before either). restart_required = current signature != this.
    var lastSuccessfulPlanSignature: String?

    // The launch plan (S4/D9): planned from config.json by planLaunch, consumed
    // here. Re-planned on every launch attempt + each tick so a user fixing the
    // install while the app is running takes effect on the next try.
    var plan: LaunchConfig = LaunchConfig(port: 8123)

    /// The engine port (the config's global; the adopt ground truth reads it).
    var port: Int { plan.port ?? 8123 }

    var pid: Int32? {
        if let p = process, p.isRunning { return p.processIdentifier }
        return serverPids(port: port).first
    }

    func upSeconds() -> Double {
        guard let pid = pid else { return 0 }
        if launchedByApp, let p = process, p.isRunning { return Date().timeIntervalSince(launchDate) }
        return processUptime(pid)
    }

    // App-side adoption of an already-serving engine (e.g. one started by start.sh).
    func adopt() {
        everUp = true
        // An external engine's full argv is unknown. Treat the current config
        // as this session's baseline so later edits still prompt for restart.
        // This is in-memory only, just like a successful launch's signature.
        lastSuccessfulPlanSignature = plan.signature
    }

    // Clear the error state so a user-pressed Start/Restart begins a fresh attempt.
    func clearLaunchError() {
        lastLaunchError = nil
        launchFailRetries = 0
    }

    /// Tag a plan error with the active profile's name (the S3 error style names the
    /// profile + the actionable reason). A profile-less plan error (config parse) is
    /// left untouched.
    private func tag(_ message: String) -> String {
        let name = plan.profileName ?? plan.profileId ?? ""
        return name.isEmpty ? message : "[\(name)] " + message
    }

    func launch() {
        guard pid == nil, !portAlive(port: port, host: loopbackHost(plan.host ?? Cfg.host)) else { return }
        // Fresh engine log + tail symlink on every attempt, before the pre-flight,
        // so even a missing-install failure lands in /tmp (the panel + `tail -f`).
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "")
        let logPath = "/tmp/splash-standalone-\(stamp).log"
        FileManager.default.createFile(atPath: logPath, contents: Data())
        // Re-point the tail's link each launch: createSymbolicLink silently fails
        // when a link from a previous run exists, stranding the new log out of view.
        try? FileManager.default.removeItem(atPath: Cfg.logLink)
        try? FileManager.default.createSymbolicLink(atPath: Cfg.logLink, withDestinationPath: logPath)

        // Pre-flight: a failed plan (no kit / no model / eligibility blocked) —
        // no process is touched, and the app stays up showing the actionable error.
        if let e = plan.error { recordLaunchFailure(tag(e), logPath: logPath); return }
        guard let executable = plan.executable else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        if let dir = plan.workDir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
        p.arguments = plan.engineArgs
        // D9: the API key rides the child env (inherited + the plan's engineEnv),
        // NEVER on argv (the S2a anchor). Everything else is inherited verbatim.
        var env = ProcessInfo.processInfo.environment
        for (k, v) in plan.engineEnv { env[k] = v }
        p.environment = env
        guard let out = FileHandle(forWritingAtPath: logPath) else {
            recordLaunchFailure("cannot write engine log: \(logPath)", logPath: logPath)
            return
        }
        p.standardOutput = out
        p.standardError = out
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                self?.terminated(proc, logPath: logPath)
            }
        }
        launchReady = false
        do { try p.run() } catch {
            out.closeFile()
            recordLaunchFailure(error.localizedDescription, logPath: logPath)
            return
        }
        // Keep the parent-side copy alive while the child runs: Foundation's async
        // task-launch references the fd after run() returns; closing it early throws
        // NSFileHandleOperationException -> uncaught ObjC exception -> SIGABRT.
        outHandle = out
        process = p
        launchedByApp = true
        userStopped = false
        pendingRestart = false
        restartsExhausted = false
        lastLaunchError = nil
        startingPlanSignature = plan.signature
        launchDate = Date()
    }

    private var startingPlanSignature: String?

    func markReady(observedAt: Date) {
        guard !launchReady, let process, process.isRunning, observedAt >= launchDate else { return }
        launchReady = true
        everUp = true
        launchFailRetries = 0
        lastSuccessfulPlanSignature = startingPlanSignature
    }

    // One line to NSLog (Console.app) and an append to the engine log stream, so
    // `tail -f /tmp/splashui.log` shows launch failures alongside engine output.
    private func recordLaunchFailure(_ message: String, logPath: String) {
        userStopped = true
        pendingRestart = false
        lastLaunchError = LaunchError(message: message, attempt: Date())
        launchFailRetries += 1
        let line = "SplashUI launch failed (attempt \(launchFailRetries)): \(message)\n"
        NSLog("%@", line)
        if let h = FileHandle(forWritingAtPath: logPath) {
            h.seekToEndOfFile()
            if let d = line.data(using: .utf8) { h.write(d) }
            h.closeFile()
        }
    }

    func stop() {
        userStopped = true
        pendingRestart = false
        everUp = false
        lastLaunchError = nil
        launchFailRetries = 0
        if let p = process, p.isRunning {
            p.terminationHandler = nil
            kill(p.processIdentifier, SIGTERM)
        }
        outHandle?.closeFile()
        outHandle = nil
        for pid in serverPids(port: port) { kill(pid, SIGTERM) }
        process = nil
    }

    private func terminated(_ proc: Process, logPath: String) {
        guard proc === process else { return }
        process = nil
        outHandle?.closeFile()
        outHandle = nil
        guard !userStopped else { return }
        if !launchReady {
            var output = ""
            if let log = FileHandle(forReadingAtPath: logPath) {
                let end = log.seekToEndOfFile()
                log.seek(toFileOffset: end > 65536 ? end - 65536 : 0)
                output = String(decoding: log.readDataToEndOfFile(), as: UTF8.self)
                log.closeFile()
            }
            pendingRestart = false
            recordLaunchFailure(engineStartupFailure(exitStatus: proc.terminationStatus, output: output), logPath: logPath)
            return
        }
        // backoff: max 3 automatic restarts in 10 minutes
        let cutoff = Date().addingTimeInterval(-600)
        restartDates = restartDates.filter { $0 > cutoff }
        guard restartDates.count < 3 else { restartsExhausted = true; return }
        restartDates.append(Date())
        pendingRestart = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self else { return }
            self.pendingRestart = false
            guard !self.userStopped, self.lastLaunchError == nil, self.pid == nil else { return }
            self.launch()
        }
    }
}

struct LaunchError { let message: String; let attempt: Date }

// MARK: - System memory
// vm.swapusage ABI on this macOS: 32 bytes = {i64 total, i64 avail, i64 used, u32 pagesize, u32 flags}, values in bytes
struct SwapUsage { var total: Int64 = 0; var avail: Int64 = 0; var used: Int64 = 0; var pagesize: UInt32 = 0; var flags: UInt32 = 0 }
func sampleSystem() -> [String: Any] {
    var out: [String: Any] = [:]
    var stats = vm_statistics64_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
        }
    }
    if kr == KERN_SUCCESS {
        let page = Int64(vm_kernel_page_size)
        out["free_bytes"] = Int64(stats.free_count) * page
        out["active_bytes"] = Int64(stats.active_count) * page
        out["inactive_bytes"] = Int64(stats.inactive_count) * page
        out["wired_bytes"] = Int64(stats.wire_count) * page
        out["compressed_bytes"] = Int64(stats.compressor_page_count) * page
    }
    var memsize: Int64 = 0
    var size = MemoryLayout<Int64>.size
    if sysctlbyname("hw.memsize", &memsize, &size, nil, 0) == 0 { out["phys_bytes"] = memsize }
    var swap = SwapUsage()
    size = MemoryLayout<SwapUsage>.size
    if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
        out["swap_total_bytes"] = swap.total
        out["swap_used_bytes"] = swap.used
    }
    return out
}

func engineFootprint(_ pid: Int32) -> Int64? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-o", "rss=", "-p", String(pid)]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return rssBytesFromPsOutput(String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
}

// MARK: - Server log tail (Request / Done lines)

final class LogTail {
    struct ActiveReq {
        var id: Int
        var input: Int
        var start: Date
        var prefillBase: Double?
        var cacheBase: Double?
        var resumeBase: Double?
        var lastDone: Double = 0
        var ageAtLastCommit: Double = 0
    }
    struct DoneReq {
        var id: Int; var input: Int; var cached: Int; var output: Int
        var ttft: Double; var tps: Double?
    }
    private var realPath: String?
    private var offset: UInt64 = 0
    private var pending = ""
    private var nextId = 0
    private var seededIds = false
    var active: [Int: ActiveReq] = [:]
    private(set) var recent: [DoneReq] = []

    // Token-weighted prefix-cache hit rate over the most recent completions. The engine
    // only reports a request's exact prefix match at completion, so in-flight work is
    // estimated from this window.
    var recentHitRate: Double? {
        let ins = recent.reduce(0) { $0 + $1.input }
        guard ins > 0 else { return nil }
        return min(1.0, Double(recent.reduce(0) { $0 + $1.cached }) / Double(ins))
    }

    func poll(completed: Int, cancelled: Int) {
        if !seededIds {
            nextId = max(completed, cancelled)
            seededIds = true
        }
        guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: Cfg.logLink) else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: dest))?[.size] as? UInt64 ?? 0
        if dest != realPath { realPath = dest; offset = 0; pending = "" }
        guard size >= offset, let fh = FileHandle(forReadingAtPath: dest) else {
            if size < offset { offset = 0; pending = "" }
            return
        }
        fh.seek(toFileOffset: offset)
        let chunk = (try? fh.readToEnd()) ?? Data()
        offset = size
        guard !chunk.isEmpty else { return }
        var text = pending + (String(data: chunk, encoding: .utf8) ?? "")
        guard let nl = text.lastIndex(of: "\n") else { pending = text; return }
        pending = String(text[text.index(after: nl)...])
        text = String(text[..<nl])
        for line in text.split(separator: "\n") { handle(String(line)) }
    }

    // "input 179,226" -> "179,226" (trimmed); nil when the label is absent
    private func labeled(_ s: String, _ label: String) -> String? {
        guard s.hasPrefix(label) else { return nil }
        return String(s.dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
    }
    // Int/Double strict parsing fails on leading whitespace — trim first
    private func num(_ s: String) -> Int {
        Int(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")) ?? 0
    }

    private func handle(_ line: String) {
        let parts = line.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
        let first = parts.first ?? ""
        if first.hasSuffix("Request") {
            // "17:08:44 Request · input 183,271 · 14"
            guard let id = Int(parts.last ?? ""), id > 0 else { return }
            var input = 0
            for p in parts { if let v = labeled(p, "input") { input = num(v) } }
            active[id] = ActiveReq(id: id, input: input, start: Date(), prefillBase: nil, cacheBase: nil, resumeBase: nil)
        } else if first.hasSuffix("Done") || first.hasSuffix("Cancelled") {
            var d = DoneReq(id: 0, input: 0, cached: 0, output: 0, ttft: 0, tps: nil)
            var id: Int?
            for p in parts {
                if p.hasPrefix("#") { id = Int(p.dropFirst()) }
                else if let v = labeled(p, "input") { d.input = num(v) }
                else if let v = labeled(p, "cached") { d.cached = num(v) }
                else if let v = labeled(p, "output") { d.output = num(v) }
                else if let v = labeled(p, "TTFT") { d.ttft = Double(v.replacingOccurrences(of: "s", with: "") ) ?? 0 }
                else if p.hasSuffix("tok/s") { d.tps = Double(p.replacingOccurrences(of: "tok/s", with: "").trimmingCharacters(in: .whitespaces)) }
            }
            let row = requestRowId(current: nextId, lineHasId: id)
            d.id = row.id
            nextId = row.next
            if let id = id { active.removeValue(forKey: id) }
            recent.insert(d, at: 0)
            if recent.count > 8 { recent.removeLast() }
        }
    }
}

// MARK: - JSON helpers

func js(_ v: Any?) -> Any {
    guard let v = v else { return NSNull() }
    if let d = v as? Double { return d.isFinite ? d as Any : NSNull() }
    if let n = v as? NSNumber { return n }
    if let s = v as? String { return s }
    if let b = v as? Bool { return b }
    return NSNull()
}

// MARK: - App delegate

// A borderless window will never become key without this override — and the
// WebView only receives mouse events in a key window.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    var statusItem: NSStatusItem!
    var panel: KeyablePanel!
    var webView: WKWebView!
    let server = ServerProc()
    let tail = LogTail()
    private var timer: Timer?
    // The panel's page finished loading: JS evals (tick payloads, config.get /
    // save / validate replies) land on a live page, not a loading one — an eval
    // before load is a silent no-op (the form would render empty forever).
    private var webReady = false
    private var pendingTick: String?
    private var pendingView = "status"
    private var globalMonitor: Any?
    private var presentedLaunchError: String?

    private var lastDecodeOut: Double?
    private var lastDecodeOutAt: Date?
    private var lastDecodeSample: (v: Double, t: Date)?
    private var lastPrefillTok: Double?
    private var lastPrefillWall: Double?
    private var lastPrefillSample: (v: Double, t: Date)?
    private var lastPrefillPayload: (p: [String: Any], t: Date)?
    private var synthesizedRequest: LogTail.ActiveReq?
    private var wasPrefilling = false
    private var metrics: [String: Double] = [:]
    private var statusJSON: [String: Any]?
    private var lastServerSeen = Date.distantPast
    private var downSince: Date?

    // config.json store — the single source of truth for engine/model/profile
    // configuration (D9). Loaded before the first engine launch (D1); the ONLY
    // code path that writes the file (R8 single-writer).
    private var configStore: ConfigStore!
    // Last canonical j.cfg JSON: the change gate (cfg ticks only when it changed).
    private var lastCfgJSON: String?
    // S5: global settings channel (06).
    /// R9 mitigation: a directory picker (browse) may steal focus from the
    /// panel; while it is open the hidePanel observers (window resignKey,
    /// global mouse) must not dismiss the panel behind the sheet.
    private var pickerOpen = false
    /// A browse pick (context + path), stamped by the NSOpenPanel close and
    /// consumed exactly ONE tick into the payload's `picked` dict.
    private var pendingPicked: (context: String, path: String)?
    /// The background folder scanner.
    private let folderScanQueue = DispatchQueue(label: "com.splashui.folderscan", qos: .utility)
    private var folderScanCache: [String: [String: Any]] = [:]
    private var folderScanKey: String?
    private var folderScanInFlight = false
    // MARK: - Smoke hooks (env-gated, dev only)
    // The borderless NSPanel is invisible to AX (no AXWindows, no CDP) and
    // auto-dismisses on focus loss, so an external smoke agent cannot drive it.
    // SPLASHUI_SMOKE=1 (plus SPLASHUI_SMOKE_CHANNEL / SPLASHUI_SMOKE_JS /
    // SPLASHUI_SMOKE_OUT) makes a launch deterministic. Off by default: without
    // these env vars every path here is unreachable and behavior is unchanged.
    let smokeMode = ProcessInfo.processInfo.environment["SPLASHUI_SMOKE"] == "1"
    let smokeChannel = ProcessInfo.processInfo.environment["SPLASHUI_SMOKE_CHANNEL"]
    let smokeJS = ProcessInfo.processInfo.environment["SPLASHUI_SMOKE_JS"]
    let smokeOut = ProcessInfo.processInfo.environment["SPLASHUI_SMOKE_OUT"] ?? "/tmp/splashui_smoke_out.json"

    private let orange = NSColor(red: 0.98, green: 0.54, blue: 0.24, alpha: 1)
    private let teal = NSColor(red: 0.25, green: 0.76, blue: 0.79, alpha: 1)

    func applicationDidFinishLaunching(_ note: Notification) {
        // The config loads first (small file, one synchronous read) — before any
        // engine launch reads the configuration it replaces (D1). If the file was
        // absent, the load SEEDS it (D10): that write happens synchronously here,
        // ahead of the launch/adopt below and of any config command (R10).
        configStore = ConfigStore(home: NSHomeDirectory())
        configStore.doc.globals.modelFolders = existingModelFolders(configStore.doc.globals.modelFolders,
            home: NSHomeDirectory(), isDir: { isDir($0) })
        // D12: pick the startup profile (most-recent last_used_at -> the persisted
        // active id -> first), stamp it (D13), and persist the choice — still before
        // the first launch below. On a fresh seed this re-picks its own "Default"
        // (a no-op write: the seed IS the persistence).
        configStore.activateStartup()
        // S4/D9: the first launch plan comes from config.json (planLaunch) — the
        // env contract is retired. It must be set BEFORE the launch/adopt below:
        // the pid/port probes read it (the adopt ground truth is the configured
        // port).
        server.plan = computePlan()
        setupStatusItem()
        setupMainMenu()
        setupPanel()
        if server.pid == nil {
            // pgrep alone can race the process table — confirm via the port: only
            // launch a server when the port is actually not serving (otherwise adopt).
            get("/status") { [weak self] data in
                guard let self = self else { return }
                if data == nil { self.server.launch() } else { self.server.adopt() }
            }
        } else {
            // An engine is already running (e.g. started by start.sh): it is as much a
            // service "in charge" as one we launched, so it counts as up — 0.3 quit 10 s
            // after such a server died, and this must stay true.
            server.adopt()
        }
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    // MARK: UI setup

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = ""
        statusItem.button?.image = trayImage(color: .systemGray, fill: 0)
        statusItem.button?.action = #selector(togglePanel)
        statusItem.button?.target = self
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func setupPanel() {
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 800),
                             styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = true
        panel.backgroundColor = .black
        panel.hidesOnDeactivate = false

        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(self, name: "cmd")
        cfg.userContentController.add(self, name: "size")
        webView = WKWebView(frame: panel.contentView!.bounds, configuration: cfg)
        webView.navigationDelegate = self
        webView.autoresizingMask = [.width, .height]
        panel.contentView = webView
        if let url = Bundle.main.url(forResource: "panel", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            // Smoke mode reuses the `pickerOpen` guard pattern: both auto-dismiss
            // paths (this resignKey + the R9 global-mouse monitor below) must not
            // close the panel while the smoke agent is driving it.
            guard let self = self, !self.pickerOpen, !self.smokeMode else { return }
            self.hidePanel()
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self, !self.pickerOpen, !self.smokeMode else { return }
            self.hidePanel()
        }
        // S5/D10: a fresh install (the first-run seed ran) auto-shows the
        // panel so the settings modal is the first thing a new user sees.
        if configStore.firstRun { showPanel() }
    }

    @objc private func togglePanel() {
        if NSApp.currentEvent?.type == .rightMouseUp, let button = statusItem.button {
            let menu = NSMenu()
            menu.addItem(withTitle: "Open Status", action: #selector(openStatus), keyEquivalent: "")
            menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit SplashUI", action: #selector(quitApp), keyEquivalent: "q")
            for item in menu.items { item.target = self }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
            return
        }
        if panel.isVisible { hidePanel() }
        else { showPanel() }
    }

    @objc private func openStatus() { showPanel() }
    @objc private func openSettings() { showPanel(view: "settings") }

    private func showPanel(view: String = "status") {
        pendingView = view
        if webReady { webView.evaluateJavaScript("window.showView('\(view)')", completionHandler: nil) }
        if let button = statusItem.button, let win = button.window {
            let f = win.frame
            // The panel opens at the view's own width (820 for settings, 520 for status),
            // right edge anchored 8pt from the tray icon, clamped to the screen.
            let w: CGFloat = view == "settings" ? 820 : 520
            let maxX = (NSScreen.main?.frame.maxX ?? 2000) - w - 8
            panel.setFrame(NSRect(x: min(f.maxX - w - 8, maxX), y: f.minY - panel.frame.height - 8, width: w, height: panel.frame.height),
                           display: false)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func hidePanel() {
        guard panel.isVisible, panel.attachedSheet == nil, !errorModalOpen else { return }
        panel.orderOut(nil)
    }

    private var errorModalOpen = false

    private func presentLaunchFailure(_ message: String) {
        guard webReady, message != presentedLaunchError else { return }
        presentedLaunchError = message
        errorModalOpen = true
        showPanel(view: "settings")
        let data = try! JSONSerialization.data(withJSONObject: [message])
        let args = String(decoding: data, as: UTF8.self)
        webView.evaluateJavaScript("window.showLaunchFailure(...\(args))", completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "size" {
            if let body = message.body as? [String: Any] {
                applyPanelSize(height: body["h"] as? Int, width: (body["w"] as? Int) ?? 520)
            } else if let h = message.body as? Int {
                applyPanelSize(height: h, width: 520)
            }
            return
        }
        // Object-body commands: the JS sends {cmd: "…", …args} (T8 clean cutover —
        // string bodies are no longer accepted).
        guard let body = message.body as? [String: Any] else { return }
        let cmd = body["cmd"] as? String ?? ""
        switch cmd {
        case "error.copy":
            if let text = presentedLaunchError {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        case "provider.copy":
            // Model Provider buttons: the snippet is built from the saved config,
            // so the key never passes through the panel's JS.
            guard let raw = body["target"] as? String, let target = ProviderTarget(rawValue: raw),
                  let id = body["profileId"] as? String,
                  let p = configStore.doc.profiles.first(where: { $0.id == id }),
                  let served = servedModelName(for: p) else { return }
            let g = configStore.doc.globals
            let text = providerSnippet(target: target, profileName: p.name, servedName: served,
                                       host: g.host, port: g.port, apiKey: g.apiKey)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case "webui.open":
            let g = configStore.doc.globals
            guard g.webUI, let url = URL(string: "http://\(loopbackHost(g.host)):\(g.port)/") else { return }
            NSWorkspace.shared.open(url)
        case "error.dismiss": errorModalOpen = false
        case "close": hidePanel()
        case "start": presentedLaunchError = nil; server.clearLaunchError(); server.launch()
        case "stop":
            server.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.quitApp() }
        case "restart":
            presentedLaunchError = nil
            // stop() clears the failure record + retry count, so a fresh attempt
            // starts at attempt 1 with no stale error in the UI.
            server.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.server.launch() }
        case "config.get": respondConfigGet()
        case "config.save": respondConfigSave(body)
        case "config.activate":
            guard let id = body["profileId"] as? String,
                  let obj = body["doc"] as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
            if let candidate = parseConfig(data).doc {
                let errors = modelFolderAdditionErrors(candidate.globals.modelFolders,
                    existing: configStore.doc.globals.modelFolders, isDir: { isDir($0) })
                if !errors.isEmpty {
                    sendConfigResult(ConfigSaveResult(ok: false, errors: errors, warnings: []), to: "window.__cfgSave")
                    return
                }
            }
            sendConfigResult(configStore.activateCandidate(data, profileId: id), to: "window.__cfgSave")
        case "config.validate": respondConfigValidate(body)
        case "config.reveal_key":
            // The eye toggle (S7): the raw key, on explicit user action only.
            // The mask is the passive default; this is the approved exception
            // to D6's "never rendered" (AGENTS.md tension flagged in S7 report).
            let key = configStore.doc.globals.apiKey
            let json = try? JSONSerialization.data(withJSONObject: ["key": key])
            let str = json.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
            evalOnReady("window.__cfgRevealKey(\(str))", oneShot: true)
        case "browse": browse(context: body["context"] as? String ?? "")
        case "config.scan":
            if let id = body["id"] as? String { forceFolderScan(id) }
        case "config.firstRunDone":
            configStore.doc.firstRunShown = true
            _ = configStore.saveCurrent()
        default: break
        }
    }

    // MARK: Config bridge (config.get / config.save / config.validate)

    // Pre-didFinish evals queue here (one-shot) and flush on page load.
    private var pendingConfigEval: String?

    /// JS evals on the webview silently no-op while the page is still loading, so
    /// every one-stage eval is gated on webReady (didFinish): pre-ready evals are
    /// queued (one-shot) and flushed the instant the page lands.
    private func evalOnReady(_ script: String, oneShot: Bool) {
        if webReady {
            webView.evaluateJavaScript(script, completionHandler: nil)
        } else if oneShot || pendingConfigEval == nil {
            pendingConfigEval = script
        }
    }

    /// The whole doc, raw (the edit form needs the unmasked api_key to round-trip
    /// it — the tick payload only ever carries the mask, D6).
    private func respondConfigGet() {
        configStore.doc.globals.modelFolders = existingModelFolders(configStore.doc.globals.modelFolders,
            home: NSHomeDirectory(), isDir: { isDir($0) })
        let data = configData(configStore.doc)
        guard let str = String(data: data, encoding: .utf8) else { return }
        // cfInit marks __cfgReady. The retry is scheduled FIRST so it survives
        // an eval that lands before the page script defines __cfgGet (a direct
        // call there would throw and abort the statement). cfInit no-ops once
        // the draft is set, so the double-call is safe.
        let script = "(function(){ if (!window.__cfgRetryT) { window.__cfgRetryT = 1; setTimeout(function(){ if (!window.__cfgReady) { try { window.webkit.messageHandlers.cmd.postMessage({cmd: \"config.get\"}) } catch(e) {} } }, 500); } if (window.__cfgGet) { window.__cfgGet(\(str)); } })()"
        evalOnReady(script, oneShot: true)
    }

    /// Parse the candidate strictly, validate, write (the single-writer path).
    private func respondConfigSave(_ body: [String: Any]) {
        guard let docObj = body["doc"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: docObj) else { return }
        if let candidate = parseConfig(data).doc {
            let errors = modelFolderAdditionErrors(candidate.globals.modelFolders,
                existing: configStore.doc.globals.modelFolders, isDir: { isDir($0) })
            if !errors.isEmpty {
                sendConfigResult(ConfigSaveResult(ok: false, errors: errors, warnings: []), to: "window.__cfgSave")
                return
            }
        }
        var r = configStore.saveCandidate(data)
        if let candidate = parseConfig(data).doc { r.warnings += profileStates(candidate).compactMap { $0["eligibility_reason"] as? String } }
        sendConfigResult(r, to: "window.__cfgSave")
    }

    /// The same rules, no write (syntax/strict check only — unsupported combos
    /// never block; that is S3's eligibility, D4).
    private func respondConfigValidate(_ body: [String: Any]) {
        guard let docObj = body["doc"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: docObj) else { return }
        var r = configStore.validateCandidate(data)
        if let candidate = parseConfig(data).doc {
            r.errors += modelFolderAdditionErrors(candidate.globals.modelFolders,
                existing: configStore.doc.globals.modelFolders, isDir: { isDir($0) })
            r.ok = r.ok && r.errors.isEmpty
        }
        let states = parseConfig(data).doc.map { profileStates($0) } ?? []
        let candidateVersion = parseConfig(data).doc.map { candidate in
            planLaunch(configData(candidate), home: NSHomeDirectory(), isDir: { isDir($0) },
                       isExecutable: { access($0, X_OK) == 0 }, brewKeg: { findBrewKeg() },
                       kitVersion: { kitVersion($0) }).version
        } ?? server.plan.version
        let res: [String: Any] = ["ok": r.ok, "errors": r.errors, "warnings": r.warnings, "profiles": states,
                                  "option_defs": profileOptionDefinitions(version: candidateVersion),
                                  "validation_id": body["validation_id"] ?? NSNull()]
        if let json = try? JSONSerialization.data(withJSONObject: res), let str = String(data: json, encoding: .utf8) {
            evalOnReady("window.__cfgValidate(\(str))", oneShot: true)
        }
    }

    private func sendConfigResult(_ r: ConfigSaveResult, to fn: String) {
        let res: [String: Any] = ["ok": r.ok, "errors": r.errors, "warnings": r.warnings]
        guard let data = try? JSONSerialization.data(withJSONObject: res),
              let str = String(data: data, encoding: .utf8) else { return }
        evalOnReady("\(fn)(\(str))", oneShot: true)
    }

    /// Same S3 verdict for every profile, including inactive/unsaved candidates.
    private func profileStates(_ doc: ConfigDoc) -> [[String: Any]] {
        return doc.profiles.map { p in
            var model = p.model
            var state_size: Int64? = nil
            let scanned = folderScanCache[model.source]?["models"] as? [[String: Any]]
            if let found = scanned?.first(where: { $0["id"] as? String == model.id }) {
                if let d = found["dir"] as? String { model.dir = d }
                state_size = found["size_bytes"] as? Int64
            }
            var state = modelTickState(model: model, version: server.plan.version,
                                       draftModel: p.options["draft_model"]?.string,
                                       isDir: { isDir($0) },
                                       fileContents: { try? String(contentsOfFile: $0, encoding: .utf8) },
                                       listDir: { listDir($0) })
            state["id"] = p.id
            state["size_bytes"] = state_size ?? NSNull()
            return state
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webReady = true
        webView.evaluateJavaScript("window.showView('\(pendingView)')", completionHandler: nil)
        if let s = pendingConfigEval {
            pendingConfigEval = nil
            webView.evaluateJavaScript(s, completionHandler: nil)
        }
        if let s = pendingTick {
            pendingTick = nil
            webView.evaluateJavaScript(s, completionHandler: nil)
        }
        // Smoke hook: webReady is the go — show + drive the panel here, where the
        // page can actually receive JS (pre-ready evals are silent no-ops).
        if smokeMode { smokeWebReady() }
    }

    // MARK: - Smoke hooks (env-gated, dev only)

    /// Runs once, when the panel's webview is ready. With SPLASHUI_SMOKE=1 this
    /// auto-shows the panel (so the smoke agent finds it), switches to
    /// SPLASHUI_SMOKE_CHANNEL if set (06 selects Settings, other channels select
    /// Status), then executes SPLASHUI_SMOKE_JS and writes the returned value
    /// (stringified) to SPLASHUI_SMOKE_OUT.
    private func smokeWebReady() {
        showPanel()
        if let c = smokeChannel, !c.isEmpty {
            let script = "window.showView('\(c == "06" ? "settings" : "status")'); var s=document.querySelector('section[data-channel=\"\(c)\"]'); if (s) s.scrollIntoView();"
            webView.evaluateJavaScript(script, completionHandler: nil)
        }
        guard let path = smokeJS, let code = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        // callAsyncJavaScript's first argument is a FUNCTION BODY (not an
        // expression): the hook file is a single expression (e.g. bare
        // JSON.stringify(...) or new Promise(...)), often with a trailing ';'.
        // Wrap as `return (<expr>);` — the file's trailing ';' is trimmed first so
        // it can't land inside the parens. evaluateJavaScript would reject a
        // returned Promise (WKErrorDomain 5); callAsyncJavaScript AWAITS it, so
        // both sync and async hook scripts resolve to their value.
        let expr = code.replacingOccurrences(of: "[\\s;]+$", with: "", options: .regularExpression)
        let body = "return (\(expr));"
        webView.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { [weak self] result in
            switch result {
            case .success(let r):
                if let s = r as? String {
                    try? s.data(using: .utf8)?.write(to: URL(fileURLWithPath: self?.smokeOut ?? "/tmp/splashui_smoke_out.json"))
                } else if let data = try? JSONSerialization.data(withJSONObject: r, options: [.fragmentsAllowed]) {
                    try? data.write(to: URL(fileURLWithPath: self?.smokeOut ?? "/tmp/splashui_smoke_out.json"))
                }
            case .failure(let e):
                let error = ["error": "JS evaluation failed: \(e.localizedDescription)"]
                if let data = try? JSONSerialization.data(withJSONObject: error) {
                    try? data.write(to: URL(fileURLWithPath: self?.smokeOut ?? "/tmp/splashui_smoke_out.json"))
                }
            }
        }
    }

    // MARK: S5 — directory picker (browse) + background folder scanner

    /// R9 mitigation: a directory picker may steal focus from the panel. While
    /// it is open, `NSApp.activate` keeps the panel key and the hidePanel
    /// observers (resignKey + global mouse) are guarded by `pickerOpen`, so the
    /// panel never dismisses mid-pick. The pick is stamped into `pendingPicked`
    /// and rides the NEXT tick as the `picked` dict (consumed one tick).
    private func browse(context: String) {
        guard !pickerOpen else { return }
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = context == "model_folder" ? "Choose model folder" : "Choose engine kit"
        pickerOpen = true
        defer { pickerOpen = false }
        NSApp.activate(ignoringOtherApps: true)
        if openPanel.runModal() == .OK, let url = openPanel.url {
            pendingPicked = (context: context, path: url.path)
        }
    }

    /// Force-rescan one folder id (the per-row SCAN button): drop its cache
    /// entry, then re-scan the whole set (bounded + shallow, so cheap).
    private func forceFolderScan(_ id: String) {
        folderScanCache[id] = nil
        runFolderScan()
    }

    /// The scan cache key = the sorted "id path" pairs: a re-scan happens when
    /// the folder SET changes (add / delete / path edit), never per tick.
    private func folderSetKey(_ folders: [ModelFolder]) -> String {
        (server.plan.version ?? "") + "\n" + folders.map { "\($0.id) \($0.path)" }.sorted().joined(separator: "\n")
    }

    /// Kick the background folder scan (main-thread callers only). The cache
    /// itself is touched on the MAIN thread exclusively; the file-system work
    /// (bounded, shallow listings) runs on the utility queue, then the result
    /// is committed back on main. `scanning` rides the tick while in flight.
    private func runFolderScan() {
        guard !folderScanInFlight else { return }
        folderScanInFlight = true
        let folders = configStore.doc.globals.modelFolders
        let fm = FileManager.default
        let version = server.plan.version
        let scanKey = folderSetKey(folders)
        if folderSetKey(folders) != folderScanKey { folderScanCache.removeAll() }
        let todo = folders.filter { folderScanCache[$0.id] == nil }
        folderScanQueue.async { [weak self] in
            let results = todo.map { f -> (String, [String: Any]) in
                (f.id, folderTickState(
                    folder: f,
                    isDir: { fm.fileExists(atPath: $0, isDirectory: nil) },
                    fileContents: { d -> String? in
                        guard d == f.path || d.hasPrefix(f.path + "/") else { return nil }
                        return (try? String(contentsOfFile: d, encoding: .utf8))
                    },
                    listDir: { d -> [String]? in
                        guard d == f.path || d.hasPrefix(f.path + "/") else { return nil }
                        return (try? fm.contentsOfDirectory(atPath: d))
                    },
                    version: version,
                    dirSize: { d -> Int64? in
                        guard d == f.path || d.hasPrefix(f.path + "/") else { return nil }
                        return dirSize(d)
                    }))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                for (id, st) in results { self.folderScanCache[id] = st }
                self.folderScanKey = scanKey
                self.folderScanInFlight = false
            }
        }
    }

    // JS reports the view's geometry target; the panel animates to it with the
    // top edge pinned. The settings view widens the window to 820 and the status
    // view returns to 520; a width-only message keeps the current height (only
    // status content ever sets the height).
    private func applyPanelSize(height: Int?, width: Int) {
        let screenH = NSScreen.main?.frame.height ?? 1200
        let f = panel.frame
        let targetH: CGFloat
        if let height {
            targetH = panelTargetSize(view: width == 820 ? "settings" : "status",
                                      contentHeight: height, screenHeight: screenH).height
        } else {
            targetH = f.height
        }
        let targetW = CGFloat(width)
        guard abs(f.width - targetW) > 1 || abs(f.height - targetH) > 4 else { return }
        // The window is right-anchored under the tray; widening must not push
        // the right edge off screen (showPanel's clamp, applied here too).
        let screenMaxX = NSScreen.main?.frame.maxX ?? 2000
        let x = min(f.minX, screenMaxX - 8 - targetW)
        let frame = NSRect(x: x, y: f.origin.y - (targetH - f.height), width: targetW, height: targetH)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    /// The app's main menu. As an LSUIElement app with a borderless panel there
    /// is no standard menu bar, so without this ⌘Q is dead and the only quit
    /// was the right-click tray menu. ⌘Q runs the same quitApp as that menu
    /// item; the engine lifecycle is unchanged.
    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About SplashUI",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide SplashUI", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let quit = appMenu.addItem(withTitle: "Quit SplashUI", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        appItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    // MARK: Tray icon

    private func trayImage(color: NSColor, fill: Double) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let img = NSImage(size: size)
        img.lockFocus()
        let frame = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 5, width: 13, height: 6), xRadius: 3, yRadius: 3)
        color.withAlphaComponent(0.3).setFill()
        frame.fill()
        if fill > 0.02 {
            let w = max(3.0, 13 * CGFloat(min(1, fill)))
            let bar = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 5, width: w, height: 6), xRadius: 3, yRadius: 3)
            color.setFill()
            bar.fill()
        }
        img.unlockFocus()
        img.isTemplate = false
        return img
    }

    private func updateTray(detail: String, color: NSColor, fill: Double) {
        statusItem.button?.image = trayImage(color: color, fill: fill)
        // Drop shadow so the colored badge text stays legible on both light and
        // dark menu bars (macOS doesn't tint status-item text to contrast).
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        statusItem.button?.attributedTitle = NSAttributedString(string: " " + detail, attributes: [
            .foregroundColor: color,
            .font: NSFont.systemFont(ofSize: 11, weight: .bold),
            .shadow: shadow,
        ])
    }

    // ---- S4/D9: the launch plan + registry drift (the config-owned pipeline)

    /// The launch plan (C3): planLaunch over the current config doc with the real
    /// FS closures (the config is the single source of truth — no env, D9).
    private func computePlan() -> LaunchConfig {
        do { try prepareFlatHubCache(configStore.doc, home: NSHomeDirectory()) }
        catch { return LaunchConfig(error: "Could not prepare the offline model cache: \(error.localizedDescription)") }
        let data = configData(configStore.doc)
        return planLaunch(data, home: NSHomeDirectory(),
                          isDir: { isDir($0) },
                          isExecutable: { access($0, X_OK) == 0 },
                          brewKeg: { findBrewKeg() },
                          kitVersion: { kitVersion($0) },
                          fileContents: { fileContents($0) },
                          listDir: { listDir($0) })
    }

    /// The registry drift report (S2b): the kit's serve_options.py table vs the
    /// version contract. Re-read only when the kit's workDir+version changes
    /// (the 20 KB file read stays out of the 1 s tick's hot path).
    private var registryCacheKey: String?
    private var registryCache: RegistryReport?
    private func registryReport(for plan: LaunchConfig) -> RegistryReport? {
        guard let workDir = plan.workDir else { return nil }
        let key = workDir + "|" + (plan.version ?? "")
        if key == registryCacheKey { return registryCache }
        let path = workDir + "/server/serve_options.py"
        guard let text = fileContents(path) else { registryCacheKey = key; registryCache = nil; return nil }
        let (contract, _) = contractFor(plan.version, registry: launchRegistry)
        let report = registryDiff(parseServeOptions(text), contract: contract, version: plan.version)
        registryCacheKey = key
        registryCache = report
        return report
    }

    /// The tick's `registry_report` value (mirrors ui_logic's private
    /// `registryTickValue`): NSNull when there is no report or the kit is inSync
    /// (a known-good kit stays quiet — no churn on the change gate); else the
    /// condensed dict, empty classifications omitted.
    private func registryTickValueOverlay(_ report: RegistryReport?) -> Any {
        guard let r = report, !r.inSync else { return NSNull() }
        var d: [String: Any] = ["version": r.version ?? NSNull()]
        if !r.missingInContract.isEmpty { d["missing_in_contract"] = r.missingInContract as Any }
        if !r.missingInKit.isEmpty { d["missing_in_kit"] = r.missingInKit as Any }
        if !r.envSecretMismatches.isEmpty { d["env_secret_mismatches"] = r.envSecretMismatches as Any }
        if !r.unrecognized.isEmpty { d["unrecognized"] = r.unrecognized as Any }
        return d
    }

    // MARK: Polling

    private func get(_ path: String, _ done: @escaping (Data?) -> Void) {
        // D9: the host + port + key come from the launch plan (config.json), not env.
        let port = server.port
        // A 0.0.0.0/:: bind listens on every interface; a client must dial
        // loopback, not the bind address, or the probe never connects.
        let host = loopbackHost(server.plan.host ?? Cfg.host)
        let key = configStore.doc.globals.apiKey
        guard let url = URL(string: "http://\(host):\(port)\(path)") else { done(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2.5
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async { done(ok ? data : nil) }
        }.resume()
    }

    private func parseProm(_ text: String) -> [String: Double] {
        var d: [String: Double] = [:]
        for line in text.split(separator: "\n") {
            guard !line.hasPrefix("#") else { continue }
            let l = line.trimmingCharacters(in: .whitespaces)
            guard let space = l.lastIndex(of: " ") else { continue }
            let namePart = l[l.startIndex..<space]
            guard let v = Double(l[l.index(after: space)...]), v.isFinite else { continue }
            let name: String
            if let b = namePart.firstIndex(of: "{") { name = String(namePart[namePart.startIndex..<b]) }
            else { name = String(namePart) }
            d[name] = v
        }
        return d
    }

    // decode rate = committed output tokens ÷ real elapsed time between /metrics samples.
    // The counter accrues over the whole sample interval (~1 s), so the sample age is
    // the correct denominator — a tick-elapsed denominator with a 0.1 s floor inflates
    // a 1 s delta ~10× (a local server answers well inside the floor).
    private func updateDecodeRate(from m: [String: Double]) {
        guard let d = m["splash_decode_output_tokens_total"] else { return }
        if let last = lastDecodeOut, let t0 = lastDecodeOutAt {
            let dt = Date().timeIntervalSince(t0)
            if dt >= 0.5, d - last > 0 {
                lastDecodeSample = ((d - last) / dt, Date())
            }
        }
        lastDecodeOut = d
        lastDecodeOutAt = Date()
    }

    private func tick() {
        // S4/D9: the launch plan is re-planned from config.json every tick — a
        // user fixing the install (or saving the panel) while the app is running
        // takes effect on the next launch attempt + this tick's restart state.
        server.plan = computePlan()
        let statusRequestedAt = Date()
        get("/status") { [weak self] data in
            let j = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let j = j {
                    self.statusJSON = j
                    self.lastServerSeen = Date()
                    if j["ready"] as? Bool == true, self.server.lastLaunchError == nil {
                        self.server.markReady(observedAt: statusRequestedAt)
                        self.presentedLaunchError = nil
                    }
                    if let completed = self.fld("requests", "completed"), let cancelled = self.fld("requests", "cancelled") {
                        self.tail.poll(completed: telemetryInt(completed), cancelled: telemetryInt(cancelled))
                    }
                }
                self.tickRender()
            }
        }
        get("/metrics") { [weak self] data in
            guard let self = self, let data = data, let text = String(data: data, encoding: .utf8) else { return }
            let m = self.parseProm(text)
            DispatchQueue.main.async {
                self.metrics = m
                self.lastServerSeen = Date()
                self.updateDecodeRate(from: m)
                self.tickRender()
            }
        }
    }

    // nested lookup into /status JSON
    private func fld(_ path: String...) -> Double? {
        var cur: Any? = statusJSON
        for k in path {
            guard let d = cur as? [String: Any] else { return nil }
            cur = d[k]
        }
        return (cur as? NSNumber)?.doubleValue
    }

    private func tickRender() {
        let now = Date()
        // ---- decode rate: lastDecodeSample is set in updateDecodeRate() on each /metrics
        // sample; latch the most recent real sample for up to 15 s so the readout doesn't
        // flicker back to "—" when the counter freezes between samples.
        let decodeRate: Double? = lastDecodeSample.flatMap { Date().timeIntervalSince($0.t) < 15 ? $0.v : nil }
        let gaugeDecode = metrics["splash_decode_tokens_per_second"]

        var prefillTps: Double?
        if let t = metrics["splash_prefill_input_tokens_total"], let w = metrics["splash_prefill_wall_milliseconds_total"],
           let lt = lastPrefillTok, let lw = lastPrefillWall {
            let dw = (w - lw) / 1000.0
            let dt = t - lt
            if dw > 0.05, dt > 0 { prefillTps = dt / dw }
        }
        lastPrefillTok = metrics["splash_prefill_input_tokens_total"]
        lastPrefillWall = metrics["splash_prefill_wall_milliseconds_total"]
        if let p = prefillTps { lastPrefillSample = (p, now) }
        // Latch like the decode rate: prefill on a cached session lasts only a few
        // seconds, so the last real per-prefill sample is held for up to 15 s.
        let prefillLatch = lastPrefillSample.flatMap { now.timeIntervalSince($0.t) < 15 ? $0.v : nil }
        // Displayed tok/s = the LIVE per-prefill measurement (live sample, held up to
        // 15 s) — never the session average.
        let prefillRate: Double? = prefillTps ?? prefillLatch
        // Extrapolation/ETA rate: three rungs — live per-prefill sample → 15 s latch
        // → the engine's session-wide splash_prefill_tokens_per_second (a stable
        // average the engine publishes even at idle, so a cold request on a warm
        // engine still climbs from the start). This feeds only the projected
        // done-value and the ETA, never the displayed tok/s.
        let engineRate = metrics["splash_prefill_tokens_per_second"]
        let projRate = prefillProjRate(live: prefillTps, latch: prefillLatch, engine: engineRate)

        let prefillCount = telemetryInt(fld("scheduler", "prefilling") ?? metrics["splash_scheduler_prefilling"])
        let decodeCount = telemetryInt(fld("scheduler", "decoding") ?? metrics["splash_scheduler_decoding"])
        let frontendCount = telemetryInt(fld("frontend", "active") ?? metrics["splash_frontend_active"])
        let prefilling = prefillCount > 0
        let decoding = (metrics["splash_scheduler_decoding"] ?? 0) > 0 || decodeRate != nil
        let queued = ((metrics["splash_scheduler_queued"] ?? 0) + (metrics["splash_scheduler_waiting_resources"] ?? 0)) > 0

        // ---- log tail
        tail.active = tail.active.filter { Date().timeIntervalSince($0.value.start) < 3600 }
        // Cumulative tokens actually prefilled — moves live during prefill. (The
        // target_prefill_rows counter is a draft-context snapshot that does not move
        // per request, which is why the old readout sat at 0%.)
        let prefilledTotal = metrics["splash_prefill_input_tokens_total"]
        let cacheBlock = statusJSON?["cache"] as? [String: Any]
        let cacheTokensNow = ((cacheBlock?["kv_hit_tokens"] as? Double) ?? 0)
            + ((cacheBlock?["kv_disk_hit_tokens"] as? Double) ?? 0)
            + ((cacheBlock?["reused_tokens"] as? Double) ?? 0)
        let resumptionsNow = (cacheBlock?["resource_resumptions"] as? Double) ?? 0
        // Track when the counter last moved per in-flight request so pct/eta can
        // extrapolate from the live prefill rate over the time since then. The
        // engine commits splash_prefill_input_tokens_total in ~2048-token ANE-FFN
        // steps, so the counter sits flat most of a chunk; lastDone detects the
        // commit edge and ageAtLastCommit stamps it with the row's age.
        func recordCommit(_ req: inout LogTail.ActiveReq) {
            if let wd = prefilledTotal.flatMap({ prefillProgress(prefilledTotal: $0, prefillBase: req.prefillBase) }),
               wd > 0, wd > req.lastDone {
                req.lastDone = wd
                req.ageAtLastCommit = now.timeIntervalSince(req.start)
            }
        }
        if inFlight(prefilling: prefillCount, decoding: decodeCount, frontendActive: frontendCount) {
            if synthesizedRequest == nil {
                synthesizedRequest = LogTail.ActiveReq(id: 0, input: 0, start: now, prefillBase: nil,
                    cacheBase: cacheTokensNow, resumeBase: resumptionsNow)
            }
            let baseline = prefillBaseline(prefilling: prefilling, wasPrefilling: wasPrefilling,
                current: synthesizedRequest?.prefillBase, prefilledTotal: prefilledTotal)
            synthesizedRequest?.prefillBase = baseline
            if var syn = synthesizedRequest {
                recordCommit(&syn)
                synthesizedRequest = syn
            }
        } else {
            synthesizedRequest = nil
        }
        wasPrefilling = prefilling
        for (id, var req) in tail.active {
            if req.prefillBase == nil, let total = prefilledTotal, total.isFinite { req.prefillBase = total }
            if req.cacheBase == nil { req.cacheBase = cacheTokensNow }
            if req.resumeBase == nil { req.resumeBase = resumptionsNow }
            recordCommit(&req)
            tail.active[id] = req
        }
        // Prefix-cache hit rate: token-weighted over the last 8 completions, falling
        // back to session counters (cached vs prefilled tokens) until the window fills.
        var hitRate = tail.recentHitRate
        // Session fallback for a synthesized row (prompt size not yet logged): the
        // mean fresh (uncached) tail over the last 8 completions.
        let meanFresh = meanFreshTail(fresh: tail.recent.map { ($0.input, $0.cached) })
        if hitRate == nil,
           let kt = (statusJSON?["cache"] as? [String: Any])?["kv_hit_tokens"] as? Double,
           let pt = metrics["splash_prefill_input_tokens_total"] {
            let den = kt + pt
            if den > 0 { hitRate = min(1.0, kt / den) }
        }
        let requests = tail.active.isEmpty ? synthesizedRequest.map { [$0] } ?? [] : Array(tail.active.values)
        let activeList = requests.map { req -> [String: Any] in
            let workDone = prefilledTotal.flatMap { prefillProgress(prefilledTotal: $0, prefillBase: req.prefillBase) }
            var r: [String: Any] = ["id": req.id, "input": Double(req.input), "age_s": now.timeIntervalSince(req.start),
                                    "tokens": js(workDone), "tps": js(prefillRate)]
            let resumed = (req.resumeBase.flatMap { resumptionsNow - $0 } ?? 0) >= 1
            // Completion % (pill, tray, and this row all read it) = 100 × done /
            // estFresh, where done is the fresh (uncached) prefill counter delta
            // since the request started and estFresh estimates that same fresh
            // tail. The request's total input is not observable in-flight by a
            // passive monitor, so estFresh is an estimate: a real row (input > 0,
            // from the Request log) uses the measured cache delta when the engine
            // has credited this request's hits (resident KV + SSD restores + state
            // resumption; the full-resume path returns before token accounting, so
            // its counters stay silent → whole prompt resumed), else a
            // token-weighted hit-rate guess, else the whole input (cold). A
            // synthesized row (input 0 — the log hasn't arrived) falls back to the
            // session mean fresh tail; an empty window → nil → no honest
            // percentage, the tok/tok/s fallback shows instead.
            var estFresh: Double?
            if req.input > 0 {
                let cacheTokens = ((cacheBlock?["kv_hit_tokens"] as? Double) ?? 0)
                    + ((cacheBlock?["kv_disk_hit_tokens"] as? Double) ?? 0)
                    + ((cacheBlock?["reused_tokens"] as? Double) ?? 0)
                var cachedNow = min(Double(req.input), max(0, cacheTokens - (req.cacheBase ?? 0)))
                if resumed { cachedNow = Double(req.input) }
                if cachedNow > 0 {
                    estFresh = max(0, Double(req.input) - cachedNow)
                } else if let hr = hitRate {
                    estFresh = Double(req.input) * (1 - hr)
                } else {
                    estFresh = Double(req.input)
                }
            } else {
                estFresh = meanFresh
            }
            // The counter commits in chunks, so extrapolate the done value from the
            // extrapolation rate (live sample → 15 s latch → engine session rate) over
            // the time since the counter last moved → pct and ETA rise smoothly from
            // the start instead of sitting flat until the first commit. The tok readout
            // (r["tokens"]) stays the REAL counter delta, never projected, and the tps
            // readout stays the LIVE per-prefill rate, never the session average.
            let age = now.timeIntervalSince(req.start)
            // Request-cumulative rate (committed fresh tokens ÷ real elapsed time):
            // self-averaged over the request's life, so it is free of the chunk-edge
            // spike a 1 s-delta sample reads when a ~2048-token commit lands inside
            // the poll window. Used only to guard the extrapolation rung below — the
            // displayed tok/s (r["tps"]) stays the LIVE per-prefill measurement.
            let cumRate = workDone.flatMap { prefillCumulativeRate(workDone: $0, age: age) }
            let reqProjRate = calibratePrefillRate(raw: projRate, cumulative: cumRate)
            let proj = workDone.map {
                prefillProjectedDone(workDone: $0, ageAtLastCommit: req.ageAtLastCommit,
                                     age: age, rate: reqProjRate, estFresh: estFresh)
            }
            // Hold the completion % below 100 while the engine still reports an
            // in-flight prefill: the extrapolated pct can otherwise flash 100% a few
            // seconds before the first token. The scheduler flip (prefilling → 0)
            // lifts the cap, so the last 1% comes from the exact prefill→decode
            // signal, not the estimate.
            if let p = proj, let pct = prefillPct(done: p, estFresh: estFresh, cap: prefilling ? 99 : nil) {
                r["pct"] = pct
            }
            // ETA autoregresses the same (spike-guarded) extrapolation rate over the
            // remaining fresh tail; nil (no estimate) → nothing rendered.
            if let p = proj {
                r["eta"] = js(prefillEtaText(sec: prefillEta(done: p, estFresh: estFresh, rate: reqProjRate)))
            }
            // cached_pct (real rows only): the measured cached share of the prompt.
            if req.input > 0, let workDone = workDone {
                let cacheTokens = ((cacheBlock?["kv_hit_tokens"] as? Double) ?? 0)
                    + ((cacheBlock?["kv_disk_hit_tokens"] as? Double) ?? 0)
                    + ((cacheBlock?["reused_tokens"] as? Double) ?? 0)
                var cachedNow = min(Double(req.input), max(0, cacheTokens - (req.cacheBase ?? 0)))
                if resumed {
                    // The full-resume path (e.g. an exact duplicate) returns before
                    // token accounting runs, so the counters stay silent — treat the
                    // whole prompt as resumed.
                    cachedNow = Double(req.input)
                }
                var est: Double?
                if cachedNow > 0 {
                    est = max(1, Double(req.input) - cachedNow)
                } else if let hr = hitRate {
                    est = Double(req.input) * (1 - hr)
                }
                if cachedNow > 0 {
                    r["cached_pct"] = cachedNow * 100.0 / Double(req.input)
                } else if let hr = hitRate, (est == nil || est! >= workDone) {
                    r["cached_pct"] = hr * 100
                }
            }
            return r
        }.sorted { ($0["id"] as? Int) ?? 0 > ($1["id"] as? Int) ?? 0 }
        let recentList = tail.recent.map { r -> [String: Any] in
            var d: [String: Any] = ["id": r.id, "input": r.input, "cached": r.cached,
                                    "output": r.output, "ttft_s": r.ttft]
            d["tps"] = js(r.tps)
            return d
        }

        // ---- state machine
        let down = Date().timeIntervalSince(lastServerSeen) > 3
        let ready = (statusJSON?["ready"] as? Bool) ?? false
        // pgrep alone can flap — the service counts as gone only when the port stops answering too
        let procGone = server.pid == nil && !server.userStopped && Date().timeIntervalSince(lastServerSeen) > 5
        var state = "idle"
        if procGone {
            // pendingRestart means the engine *ran* and just died (crash path, 3×/10 min
            // backoff), so it wins over a launch-failure record.
            if server.launchedByApp && server.pendingRestart && !server.restartsExhausted { state = "restarting" }
            else if server.lastLaunchError != nil { state = "launchfailed" }
            else { state = "down" }
        }
        else if down { state = server.launchedByApp && server.pid != nil ? "loading" : "down" }
        else if !ready { state = "loading" }
        else if prefilling { state = "prefill" }
        else if decoding || !tail.active.isEmpty { state = "decode" }
        else if queued { state = "queue" }

        // Startup failure (including after a previous session) must keep Settings
        // available. Only a previously serving service without a launch error may auto-quit.
        if let error = server.lastLaunchError { presentLaunchFailure(error.message) }
        if procGone {
            if downSince == nil { downSince = Date() }
            else if let ds = downSince,
                    autoQuitDecision(procGone: procGone, everUp: server.everUp,
                                     downFor: Date().timeIntervalSince(ds), userStopped: server.userStopped,
                                     launchFailed: server.lastLaunchError != nil) {
                NSApplication.shared.terminate(nil)
            }
        } else {
            downSince = nil
        }

        // ---- tray
        switch state {
        case "down": updateTray(detail: "DOWN", color: .systemRed, fill: 0)
        case "launchfailed": updateTray(detail: "ERR", color: .systemRed, fill: 0)
        case "restarting": updateTray(detail: "RESTART", color: .systemYellow, fill: 0.3)
        case "loading": updateTray(detail: "LOAD", color: .systemYellow, fill: 0.4)
        case "prefill":
            // Append the prefill ETA ("· 12 s" / "· 1m 23 s") when available so the
            // badge shows both progress and time-remaining; nil until the estimate lands.
            let etaSfx = (activeList.first?["eta"] as? String).map { " · \($0)" } ?? ""
            if let pct = activeList.first?["pct"] as? Double, pct.isFinite {
                updateTray(detail: String(format: "PREF %.0f%%", pct) + etaSfx, color: orange, fill: pct / 100)
            } else {
                let tokens = activeList.first?["tokens"] as? Double
                let count = tokens.map { String(format: "%.0f", $0) } ?? "…"
                let rate = prefillRate.map { String(format: "%.0f", $0) } ?? "—"
                updateTray(detail: "PREF \(count) tok · \(rate) t/s" + etaSfx, color: orange, fill: 0.5)
            }
        case "decode":
            let tps = decodeRate ?? gaugeDecode ?? 0
            updateTray(detail: String(format: "%.0f t/s", tps), color: teal, fill: 1)
        case "queue": updateTray(detail: "QUEUE", color: .systemYellow, fill: 0.5)
        default: updateTray(detail: "IDLE", color: .systemGray, fill: 0.15)
        }

        // ---- system + engine footprint
        var sys = sampleSystem()
        sys["engine_footprint_bytes"] = js(server.pid.flatMap { engineFootprint($0) })

        // ---- assemble JSON
        var j: [String: Any] = [
            "t": now.timeIntervalSince1970,
            "state": state,
            "ready": ready,
            "model": js(server.plan.modelId),
            "ctx": js(fld("maximum_context_tokens")),
        ]
        j["engine"] = [
            "version": js(server.plan.version),
            "metal_healthy": js(metrics["splash_metal_healthy"]),
            "pressure": js(statusJSON?["memory_pressure"]),
            "loop_tick_ms": js(fld("loop", "max_tick_ms")),
            "ttft_p50_ms": js(metrics["splash_ttft_p50_milliseconds"]),
            "ttft_p95_ms": js(metrics["splash_ttft_p95_milliseconds"]),
            "itl_p50_ms": js(metrics["splash_itl_p50_milliseconds"]),
            "itl_p95_ms": js(metrics["splash_itl_p95_milliseconds"]),
            "draft_accept": js(metrics["splash_draft_acceptance_ratio"]),
        ]
        if let a = statusJSON?["ane_ffn"] as? [String: Any] {
            j["ane"] = [
                "state": a["state"] ?? NSNull(),
                "share": js(a["share"]),
                "minimum_rows": js(a["minimum_rows"]),
                "reason": a["reason"] ?? NSNull(),
            ]
        } else {
            j["ane"] = NSNull()
        }
        j["rates"] = [
            "decode_tps": js(decodeRate),
            "decode_avg": js(gaugeDecode),
            "prefill_tps": js(prefillRate),
        ]
        j["sched"] = [
            "prefilling": js(metrics["splash_scheduler_prefilling"]),
            "decoding": js(metrics["splash_scheduler_decoding"]),
            "queued": js(metrics["splash_scheduler_queued"]),
            "waiting_resources": js(metrics["splash_scheduler_waiting_resources"]),
            "waiting_prefix": js(metrics["splash_scheduler_waiting_prefix"]),
            "frontend_active": js(metrics["splash_frontend_active"]),
            "frontend_waiting": js(metrics["splash_frontend_waiting"]),
        ]
        j["admission"] = [
            "waiting": js(fld("admission", "waiting")),
            "waiting_memory": js(fld("admission", "waiting_memory")),
            "oldest_wait_ms": js(fld("admission", "oldest_wait_ms")),
        ]
        let pressure = statusJSON?["memory_pressure"] as? String
        if let pressure = pressure { j["pressure"] = pressure }
        if state == "prefill", let first = activeList.first {
            var pf: [String: Any] = ["pct": js(first["pct"]), "input": first["input"] as? Double ?? 0,
                                     "tokens": js(first["tokens"]), "tps": js(first["tps"])]
            if let c = first["cached_pct"] as? Double { pf["cached_pct"] = c }
            lastPrefillPayload = (pf, now)
            j["prefill"] = pf
        } else if let lp = lastPrefillPayload, now.timeIntervalSince(lp.t) < 15 {
            j["prefill"] = lp.p
        } else {
            j["prefill"] = NSNull()
        }
        j["kv"] = [
            "allocated_bytes": js(fld("kv", "allocated_bytes") ?? metrics["splash_kv_allocated_bytes"]),
            "active_pages": js(fld("kv", "pages_active") ?? metrics["splash_kv_pages_active"]),
            "cache_pages": js(fld("kv", "pages_cache") ?? metrics["splash_kv_pages_cache"]),
            "free_pages": js(fld("kv", "pages_free") ?? metrics["splash_kv_free_allocated_pages"]),
            "capacity_bytes": js(fld("memory_plan", "budget", "kv_capacity_bytes")),
        ]
        if let kvIdent = ((statusJSON?["identity"] as? [String: Any])?["kv"]) as? [String: Any] {
            j["kv_fmt"] = js(kvIdent["format"])
        } else {
            j["kv_fmt"] = NSNull()
        }
        j["state_mem"] = [
            "bytes": js(fld("state", "bytes") ?? metrics["splash_state_bytes"]),
            "entries": js(fld("state", "entries") ?? metrics["splash_state_entries"]),
            "in_use": js(fld("state", "in_use") ?? metrics["splash_state_in_use"]),
            "active_lanes": js(fld("state", "active_lanes") ?? metrics["splash_state_active_lanes"]),
        ]
        j["eng_mem"] = [
            "current_bytes": js(metrics["splash_memory_current_bytes"]),
            "peak_bytes": js(metrics["splash_memory_peak_bytes"]),
            "limit_bytes": js(metrics["splash_memory_limit_bytes"]),
            "headroom_bytes": js(metrics["splash_memory_headroom_bytes"]),
            "host_available_bytes": js(fld("memory_governor", "host_available_bytes")),
        ]
        j["ssd"] = [
            "bytes": js(fld("disk", "used_bytes")),
            "quota": js(fld("disk", "capacity_bytes")),
            "kv_bytes": js(fld("disk", "kv_bytes")),
            "state_bytes": js(fld("state", "disk_bytes")),
            "restores": js(fld("disk", "kv_restores")),
            "reads": js(fld("disk", "read_bytes")),
            "writes": js(fld("disk", "written_bytes")),
            "persistent": js((statusJSON?["disk"] as? [String: Any])?["persistent"]),
        ]
        j["cache"] = [
            "hits": js(metrics["splash_cache_hits_total"]),
            "cold_misses": js(metrics["splash_cache_cold_misses_total"]),
            "reused_tokens": js(metrics["splash_cache_reused_tokens_total"]),
        ]
        j["req"] = [
            "active": activeList,
            "recent": recentList,
            "completed_total": js(metrics["splash_requests_completed_total"]),
            "failed_total": js(metrics["splash_requests_failed_total"]),
            "cancelled_total": js(metrics["splash_requests_cancelled_total"]),
        ]
        j["sys"] = sys
        j["server"] = [
            "pid": Int(server.pid ?? 0),
            "launched_by_app": server.launchedByApp && server.pid != nil,
            "up_seconds": server.upSeconds(),
            "launch_error": js(server.lastLaunchError?.message),
            "kit_dir": js(server.plan.workDir),
        ]

        // ---- cfg (change gate: it ticks only when it changed; unchanged -> the
        // key is omitted and the JS keeps its last copy). In S1a it reflects the
        // config store; the fields later stories own ride along as stable nulls.
        let cfgInFlight = prefillCount + decodeCount + frontendCount
        // S4/D9: the plan fills the launch-relevant cfg fields the pre-S4 nulls
        // held (engine resolved/version/valid/error, the mapping fields, the
        // restart state, the registry drift). The values are plan-stable, so the
        // change gate stays quiet while the install is unchanged.
        var cfgPayload = configTickPayload(
            doc: configStore.doc,
            loadError: configStore.loadError,
            versionTooNew: configStore.versionTooNew,
            activeInvalid: configStore.activeInvalid,
            firstRun: configStore.firstRun,
            inFlight: cfgInFlight,
            result: configStore.consumeSaveResult())
        let plan = server.plan
        var eng = (cfgPayload["engine"] as? [String: Any]) ?? [:]
        eng["resolved"] = plan.workDir != nil
        eng["version"] = plan.version ?? NSNull()
        // S5: the engine path + every rung the discovery ladder tried (the
        // kit-miss path names them all; the success path the rungs to the winner).
        eng["path"] = plan.workDir ?? NSNull()
        eng["tried"] = plan.tried
        eng["valid"] = plan.error == nil
        eng["error"] = plan.error ?? NSNull()
        // S7: the ENGINE panel's new display facts (plan-stable: the change
        // gate stays quiet while the install is unchanged).
        let archOS = kitArchOS(plan.workDir)
        eng["arch"] = archOS.arch ?? NSNull()
        eng["os"] = archOS.os ?? NSNull()
        let v = engineVerdict(resolved: plan.workDir != nil, version: plan.version,
                              error: plan.error, mappingFallback: plan.mappingFallback)
        eng["verdict"] = v.verdict
        eng["verdict_reason"] = v.reason ?? NSNull()
        cfgPayload["engine"] = eng
        cfgPayload["option_defs"] = profileOptionDefinitions(version: plan.version)
        cfgPayload["mapping_fallback"] = plan.mappingFallback
        cfgPayload["mapping_used"] = plan.version ?? NSNull()
        // D13: compare against the successful launch/adoption session baseline.
        // nil before either; a rename shares the signature.
        let restart = server.lastSuccessfulPlanSignature.map { plan.signature != $0 }
        cfgPayload["restart_required"] = restart ?? NSNull()
        cfgPayload["restart_reason"] = restart == true
            ? (plan.error ?? "the configuration changed — restart the engine to apply")
            : NSNull()
        cfgPayload["registry_report"] = registryTickValueOverlay(registryReport(for: plan))
        // S5: model-folder state (background scan). Re-scan only when the
        // folder SET changes (key = sorted ids+paths) or a force scan cleared
        // an entry; `scanning` rides the tick while one is in flight.
        let doc = configStore.doc
        let fkey = folderSetKey(doc.globals.modelFolders)
        if fkey != folderScanKey {
            runFolderScan()
        }
        var folders: [[String: Any]] = []
        for f in doc.globals.modelFolders where isDir(f.path) {
            var st = folderScanCache[f.id] ?? ["id": f.id, "path": f.path, "source": f.source,
                                               "models": [Any](), "present": NSNull() as Any, "error": NSNull()]
            st["scanning"] = folderScanInFlight || st["present"] is NSNull
            folders.append(st)
        }
        cfgPayload["folders"] = folders
        let states = profileStates(doc)
        cfgPayload["profiles"] = (cfgPayload["profiles"] as? [[String: Any]] ?? []).map { profile in
            var merged = profile
            if let state = states.first(where: { $0["id"] as? String == profile["id"] as? String }) {
                for key in ["eligibility", "eligibility_reason", "drafter", "kind", "size_bytes", "unusable_flags", "default_activations", "kv_formats"] {
                    merged[key] = state[key]
                }
            }
            // S7: the GENERAL tab's LAUNCH PREVIEW. The running/launching
            // profile shows the plan itself (one code path); the others run
            // the same pipeline over their own options (pure, no process).
            let pid = profile["id"] as? String
            if let p = doc.profiles.first(where: { $0.id == pid }) {
                merged["offline_effective"] = offlineEffective(p, folders: doc.globals.modelFolders)
                if p.id == plan.profileId, plan.error == nil, plan.executable != nil {
                    merged["preview"] = ["args": plan.engineArgs as [Any], "error": NSNull() as Any,
                                          "restart": plan.restartRequired,
                                          "version": plan.version ?? NSNull()] as [String: Any]
                } else if p.id == plan.profileId {
                    merged["preview"] = ["args": [Any](), "error": plan.error ?? NSNull() as Any,
                                          "restart": false, "version": plan.version ?? NSNull()] as [String: Any]
                } else {
                    merged["preview"] = profilePreview(
                        p, kit: plan.workDir, version: plan.version,
                        folders: doc.globals.modelFolders,
                        isDir: { isDir($0) },
                        fileContents: { try? String(contentsOfFile: $0, encoding: .utf8) },
                        listDir: { try? FileManager.default.contentsOfDirectory(atPath: $0) },
                        globals: doc.globals,
                        baselineSignature: server.lastSuccessfulPlanSignature,
                        home: NSHomeDirectory())
                }
            }
            return merged
        }
        // S5: a browse pick rides exactly ONE tick as `picked` (the base
        // payload's `picked` null is overridden here; consumed one tick).
        if let p = pendingPicked {
            cfgPayload["picked"] = ["context": p.context, "path": p.path]
            pendingPicked = nil
        }
        let cfgJSON = jsonString(JSONValue(any: cfgPayload), indent: 0)
        if cfgJSON != lastCfgJSON {
            lastCfgJSON = cfgJSON
            j["cfg"] = cfgPayload
        }
        if let data = try? JSONSerialization.data(withJSONObject: j),
           let str = String(data: data, encoding: .utf8) {
            // A tick that fires before the page has loaded would no-op; keep the
            // latest one and flush it in didFinish (the next tick self-heals).
            if webReady {
                webView.evaluateJavaScript("window.update(\(str))")
            } else {
                pendingTick = str
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
