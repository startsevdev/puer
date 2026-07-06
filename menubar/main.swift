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
    var replaceWork: DispatchWorkItem?
    // Fingerprint of the display arrangement at the last (re)placement, so we can
    // tell a real display change from a mere space/full-screen switch.
    var lastScreenSig = ""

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
        installStatusItem("install")
        lastScreenSig = screenSignature()

        // Re-place the item whenever the display arrangement changes — an
        // external monitor plugged/unplugged, a resolution change, or the
        // main-display switch that can happen around lid open/close. On a
        // display change macOS rebuilds the menu bar on the (possibly new)
        // main display and can leave our item orphaned off-screen: the process
        // keeps running but the cup silently vanishes. Recreating it puts it
        // back on the current main display. (See memory/menubar-icon-invisible.md.)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil)

        // Also re-home on space / active-display changes — e.g. leaving a
        // full-screen app on the main display (which auto-hides that display's
        // menu bar, so a status item there has no slot) or moving focus to
        // another display. Same debounced recreate as a monitor change.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil)

        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    // The display that owns the menu bar sits at the global origin (0,0).
    func mainMenuBarScreen() -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main
    }

    // A fingerprint of the current display arrangement — each screen's frame and
    // notch inset. Lets us distinguish a genuine display change (monitor plugged/
    // unplugged, resolution, main-display switch) from a plain space or full-
    // screen switch, which posts the very same notifications while leaving the
    // arrangement identical.
    func screenSignature() -> String {
        NSScreen.screens
            .map { "\(NSStringFromRect($0.frame))|\($0.safeAreaInsets.top)" }
            .joined(separator: ",")
    }

    // Seed the item's slot for the CURRENT main display — the right value is
    // display-specific, and it changes when a monitor is plugged in or the main
    // display is switched:
    //  • Notched built-in as main → a fresh item defaults *under* the notch and
    //    is invisible; ~450 pts from the right lands it just to the notch's right.
    //  • Non-notched external as main → the from-right value is largely ignored
    //    and 450 specifically lands the item clipped 20px off the right edge;
    //    250 keeps it fully on-screen. (Placement here is a macOS multi-display
    //    quirk — see memory/menubar-icon-invisible.md.)
    // We re-apply on every (re)install so a display change can't leave a value
    // that hides the cup. A manual ⌘-drag is respected until the next display
    // change, at which point we reset to a known-good slot.
    func applyPreferredPosition() {
        let posKey = "NSStatusItem Preferred Position com.puer.app.menubar"
        let notched = (mainMenuBarScreen()?.safeAreaInsets.top ?? 0) > 0
        // Notched built-in main → 450 (right of the notch); non-notched external
        // main → 250 (keeps it on-screen; without a preferred position an
        // external-as-main setup orphans the item off the top — verified:
        // install#giveup, onScreen=no-screen, in clamshell on a 1920×1080).
        let val: Double = notched ? 450.0 : 250.0
        // Write via CFPreferences to the explicit app-id domain and synchronize.
        // This process's `UserDefaults.standard` writes do NOT persist to
        // com.puer.app.plist (observed: set() vanishes, leaving {}), so the seed
        // never reached macOS and the item had no slot. Reads DO see this domain
        // (an external `defaults write 450` was honoured → x1075), so forcing the
        // write here is what finally makes the seed stick.
        UserDefaults.standard.set(val, forKey: posKey)
        CFPreferencesSetAppValue(posKey as CFString, val as CFNumber, kCFPreferencesCurrentApplication)
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    // Build the status item. Built any earlier than the run loop (e.g. as a
    // stored property) it never gets a real menu-bar slot — its window stays
    // orphaned at the screen origin and the icon is invisible.
    func makeStatusItem() {
        applyPreferredPosition()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "com.puer.app.menubar"
        statusItem.menu = menu
        refresh()
    }

    func installStatusItem(_ tag: String) {
        makeStatusItem()
        ensurePlaced(tag: tag, attempt: 0)
    }

    // On multi-display setups (esp. an external monitor as the main display)
    // macOS sometimes gives a brand-new status item NO real slot — its window
    // lands off-screen (onScreen=no-screen) and the cup is invisible even though
    // the app runs fine. The failure is racy: the same setup places the item one
    // launch and orphans it the next. A fixed position can't beat a race, so we
    // poll: if the button's window has no screen, tear the item down and rebuild
    // it, until it lands on-screen or we exhaust the attempts.
    func ensurePlaced(tag: String, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self else { return }
            if self.statusItem?.button?.window?.screen != nil {
                self.logPlacement("\(tag)#\(attempt)")   // placed
                return
            }
            guard attempt < 8 else {
                self.logPlacement("\(tag)#giveup")        // still orphaned
                return
            }
            NSStatusBar.system.removeStatusItem(self.statusItem)
            self.makeStatusItem()
            self.ensurePlaced(tag: tag, attempt: attempt + 1)
        }
    }

    @objc func screensChanged() {
        // Debounce: one reconfiguration can post several notifications, and the
        // new menu bar isn't ready the instant the first one fires. Recreating
        // is more reliable than nudging the existing item, which macOS may keep
        // pinned to a display that no longer owns the menu bar.
        replaceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            // Only recreate on a REAL display change. activeSpaceDidChange (and
            // sometimes didChangeScreenParameters) also fire on every space /
            // full-screen switch — constantly, on a machine with full-screen
            // spaces. Recreating then re-homes a correctly-placed item under the
            // notch (verified: install→x1075, then a spurious event→x820). If the
            // arrangement is unchanged, leave the slot alone.
            let sig = self.screenSignature()
            if sig == self.lastScreenSig {
                NSLog("puer[screensChanged]: config unchanged, keeping slot")
                return
            }
            self.lastScreenSig = sig
            // Real display change. Do NOT tear the item down — a live status item
            // migrates to the new menu-bar display on its own (that's how other
            // apps' extras survive a lid-close into clamshell). Destroying and
            // recreating loses the slot: a freshly-created item can't get one on
            // an external-as-main display and orphans off-screen (verified: every
            // preferred-position value + 28 retries all land no-screen). So give
            // macOS a beat to move it, then rebuild ONLY if it actually orphaned.
            self.logPlacement("screensChanged#migrate")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self else { return }
                if self.statusItem?.button?.window?.screen != nil {
                    self.logPlacement("screensChanged#kept")   // migrated, keep it
                    return
                }
                if self.statusItem != nil {
                    NSStatusBar.system.removeStatusItem(self.statusItem)
                }
                self.installStatusItem("screensChanged")   // last resort
            }
        }
        replaceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // Log where the item's window landed, so a future "it vanished" report is
    // diagnosable from /tmp/puer.err instead of guesswork. A winFrame at the
    // screen origin (e.g. {0,-17}) or onScreen=no-screen means orphaned.
    func logPlacement(_ tag: String) {
        guard let b = statusItem?.button, let w = b.window else {
            NSLog("puer[\(tag)]: no status button/window"); return
        }
        let onScreen = w.screen.map { NSStringFromRect($0.frame) } ?? "no-screen"
        NSLog("puer[\(tag)]: winFrame=\(NSStringFromRect(w.frame)) onScreen=\(onScreen)")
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
