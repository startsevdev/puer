import AppKit

// Files shared with the daemon
let STATUS_FILE = "/Users/Shared/.puer-status"
let PAUSE_FLAG  = "/Users/Shared/.puer-paused"
let LIMIT_FILE  = "/Users/Shared/.puer-limit"

// "Never sleep" — a delay so large it's never reached in a session (~10 years).
let NEVER = 315360000

struct Status {
    var state: String   // open | closed
    var closed: Int      // seconds the lid has been closed
    var limit: Int       // limit, seconds
    var mode: String     // active | paused | sleeping
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Created in applicationDidFinishLaunching (see there for why), not here.
    var statusItem: NSStatusItem!
    let menu = NSMenu()
    var timer: Timer?

    let presets: [(String, Int)] = [
        ("15 minutes", 900),
        ("30 minutes", 1800),
        ("1 hour", 3600),
        ("2 hours", 7200),
        ("3 hours", 10800),
        ("4 hours", 14400),
        ("8 hours", 28800),
        ("12 hours", 43200),
        ("Never sleep", NEVER),
    ]

    func applicationDidFinishLaunching(_ note: Notification) {
        // First launch only: seed a saved position to the RIGHT of the notch.
        // A brand-new status item otherwise defaults to a slot *under* the notch
        // on notched Macs, where it's invisible. autosaveName (below) reads this
        // back; the user can still drag the icon and the new spot sticks.
        let posKey = "NSStatusItem Preferred Position com.puer.app.menubar"
        if UserDefaults.standard.object(forKey: posKey) == nil {
            UserDefaults.standard.set(450.0, forKey: posKey)
        }

        // Create the status item now that the run loop is up. Built any earlier
        // (e.g. as a stored property) it never gets a real menu-bar slot — its
        // window stays orphaned at the screen origin and the icon is invisible.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "com.puer.app.menubar"
        statusItem.menu = menu
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    // ── state ─────────────────────────────────────────────────────

    func lidClosed() -> Bool? {
        let p = Process()
        p.launchPath = "/usr/sbin/ioreg"
        p.arguments = ["-r", "-k", "AppleClamshellState", "-d", "1"]
        let pipe = Pipe(); p.standardOutput = pipe
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard out.contains("AppleClamshellState") else { return nil }
        return out.contains("= Yes")
    }

    var isEnabled: Bool { !FileManager.default.fileExists(atPath: PAUSE_FLAG) }

    func readStatus() -> Status? {
        guard let s = try? String(contentsOfFile: STATUS_FILE, encoding: .utf8) else { return nil }
        let parts = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ";").map(String.init)
        guard parts.count == 4, let c = Int(parts[1]), let l = Int(parts[2]) else { return nil }
        return Status(state: parts[0], closed: c, limit: l, mode: parts[3])
    }

    func currentLimit() -> Int {
        if let s = try? String(contentsOfFile: LIMIT_FILE, encoding: .utf8),
           let v = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return v }
        if let st = readStatus() { return st.limit }
        return 3600
    }

    // ── rendering ─────────────────────────────────────────────────

    func setIcon(symbol: String, title: String = "") {
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Puer") {
            img.isTemplate = true
            statusItem.button?.image = img
            statusItem.button?.imagePosition = title.isEmpty ? .imageOnly : .imageLeft
        }
        statusItem.button?.title = title
    }

    @objc func refresh() {
        let enabled = isEnabled
        let lid = lidClosed()
        let st = readStatus()

        // Just the tea cup — filled when on, outline when off. No countdown:
        // the lid is closed when it would matter, so nobody would see it anyway.
        setIcon(symbol: enabled ? "cup.and.saucer.fill" : "cup.and.saucer")

        rebuildMenu(enabled: enabled, lid: lid, st: st)
    }

    func statusLine(enabled: Bool, lid: Bool?, st: Status?) -> String {
        if !enabled { return "Off — normal sleep" }
        guard let lid = lid else { return "Status unavailable" }
        if !lid { return "Lid open — staying awake" }
        if let st = st, st.mode == "active" {
            if st.limit >= NEVER { return "Lid closed — staying awake" }
            let left = max(0, st.limit - st.closed)
            return "Lid closed — sleeping in \(left / 60)m \(left % 60)s"
        }
        return "Lid closed"
    }

    func humanLimit(_ secs: Int) -> String {
        if secs % 3600 == 0 { return "\(secs / 3600)h" }
        return "\(secs / 60)m"
    }

    func rebuildMenu(enabled: Bool, lid: Bool?, st: Status?) {
        menu.removeAllItems()

        let header = NSMenuItem(title: statusLine(enabled: enabled, lid: lid, st: st),
                                action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        // The toggle
        let toggle = NSMenuItem(title: "Keep awake", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.target = self
        toggle.state = enabled ? .on : .off
        menu.addItem(toggle)

        // The one setting
        let setting = NSMenuItem(title: "Sleep after lid closes", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let cur = currentLimit()
        for (label, secs) in presets {
            let mi = NSMenuItem(title: label, action: #selector(setLimitAction(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = secs
            if secs == cur { mi.state = .on }
            sub.addItem(mi)
        }
        setting.submenu = sub
        menu.addItem(setting)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Puer", action: #selector(quitAction), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // ── actions ───────────────────────────────────────────────────

    @objc func toggleEnabled() {
        if isEnabled {
            FileManager.default.createFile(atPath: PAUSE_FLAG, contents: nil)   // turn OFF
        } else {
            try? FileManager.default.removeItem(atPath: PAUSE_FLAG)             // turn ON
        }
        refresh()
    }

    @objc func setLimitAction(_ sender: NSMenuItem) {
        if let secs = sender.representedObject as? Int {
            try? String(secs).write(toFile: LIMIT_FILE, atomically: true, encoding: .utf8)
        }
        refresh()
    }

    @objc func quitAction() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
