import AppKit

// The channel to the daemon, split by direction — see the header of
// puer-daemon.sh for why. Commands live in this user's own home at mode 0700,
// so a second account on the Mac cannot switch Puer off behind the owner's
// back; status comes from a root-owned directory the app only ever reads.
// Both are overridable so a test can point at scratch copies, the same trick
// tests/test-daemon.sh plays on the daemon.
let CMD_DIR     = ProcessInfo.processInfo.environment["PUER_CMD_DIR"]
                  ?? (NSHomeDirectory() + "/Library/Application Support/Puer")
let STATUS_DIR  = ProcessInfo.processInfo.environment["PUER_STATUS_DIR"]
                  ?? "/Library/Application Support/Puer"
let STATUS_FILE = STATUS_DIR + "/status"
let PAUSE_FLAG  = CMD_DIR + "/paused"
let LIMIT_FILE  = CMD_DIR + "/limit"

enum PuerError: LocalizedError {
    case write(String)
    var errorDescription: String? {
        switch self {
        case .write(let path): return "Puer could not write \(path)."
        }
    }
}

// "Never sleep" — a delay so large it's never reached in a session (~10 years).
let NEVER = 315360000
// The one non-delay choice: Puer off, macOS sleeps the way it always did.
let OFF = -1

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
    // Consecutive refresh ticks on which the cup was found hidden. Used to
    // self-heal a cup that goes missing *while running*, without reacting to a
    // single odd reading.
    var hiddenTicks = 0
    // True while an initial placement is still settling. The watchdog must stay
    // out of the way until then, or it fires on the perfectly normal "not placed
    // yet" readings and restarts the app out from under its own placement.
    var placing = false
    // The "menu bar is full" warning is shown at most once per run.
    var warnedUnplaceable = false

    // The window and its controls. Built lazily the first time it's shown.
    var window: NSWindow?
    var statusLabel: NSTextField!
    var limitPopup: NSPopUpButton!
    var noteLabel: NSTextField!

    // One question, one list of answers: "how long after I close the lid should
    // the Mac stay up?" — and "not at all" is the first answer, not a separate
    // switch. The old menu asked it twice: a "Keep awake" checkbox *and* a delay,
    // so "off" and "15 minutes" were two controls saying different things about
    // the same lid, and nothing on screen said which one won.
    let options: [(label: String, secs: Int, symbol: String)] = [
        ("Off — sleep as usual", OFF, "moon.zzz"),
        ("15 minutes", 900, "clock"),
        ("30 minutes", 1800, "clock"),
        ("1 hour", 3600, "clock"),
        ("2 hours", 7200, "clock"),
        ("3 hours", 10800, "clock"),
        ("4 hours", 14400, "clock"),
        ("8 hours", 28800, "clock"),
        ("12 hours", 43200, "clock"),
        ("Never sleep", NEVER, "infinity"),
    ]

    // What is selected right now — Off, or the current delay.
    func currentChoice() -> Int { isEnabled ? currentLimit() : OFF }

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

    // The strip of menu bar a status item is actually VISIBLE in. On a notched
    // display the bar is split in two by the camera housing and macOS reports the
    // halves directly — measured here: auxTopLeft={{0,950},{663,32}},
    // auxTopRight={{848,950},{664,32}}, i.e. the notch covers x 663…848. Extras
    // live in the right-hand strip. On a screen with no notch the whole bar is
    // usable, so we fall back to the screen's own width.
    // (An earlier hand-measured guess put the boundary at x≈997; the API says 848.
    //  Always ask the API — the value differs per display.)
    func visibleMenuBarRegion() -> NSRect? {
        guard let s = mainMenuBarScreen() else { return nil }
        if #available(macOS 12.0, *), let right = s.auxiliaryTopRightArea { return right }
        return NSRect(x: s.frame.minX, y: s.frame.maxY - 32, width: s.frame.width, height: 32)
    }

    // Is the cup actually where the user can see it?
    //
    // This is the check that was missing. The old test was just
    // `button.window.screen != nil` — "is it on some display" — which a cup
    // parked *under the notch* passes happily: it is on the built-in screen,
    // simply behind the camera housing. That is exactly how an invisible cup
    // was reported as a successful placement (observed: install#0 at x=829,
    // onScreen=built-in, and the user saw nothing).
    func itemIsVisible() -> Bool {
        guard let w = statusItem?.button?.window, w.screen != nil else { return false }
        guard let region = visibleMenuBarRegion() else { return true }
        return w.frame.minX >= region.minX && w.frame.maxX <= region.maxX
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
        // Clear, then write, through UserDefaults — and only then mirror it to
        // the on-disk domain. Clearing first makes the write a real change
        // rather than a no-op when the key already holds this value.
        //
        // Be honest about how much this buys: the seed only decides WHERE the
        // item goes among the free slots. It cannot create one. When the visible
        // strip is already full, every value behaves the same — the item is
        // pushed left, under the notch, out of sight — and that case is handled
        // by reportUnplaceable() rather than by tuning this number.
        UserDefaults.standard.removeObject(forKey: posKey)
        UserDefaults.standard.set(val, forKey: posKey)
        CFPreferencesSetAppValue(posKey as CFString, val as CFNumber, kCFPreferencesCurrentApplication)
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        NSLog("puer[seed]: \(val) (notched main display: \(notched))")
    }

    // Build the status item. Built any earlier than the run loop (e.g. as a
    // stored property) it never gets a real menu-bar slot — its window stays
    // orphaned at the screen origin and the icon is invisible.
    func makeStatusItem() {
        applyPreferredPosition()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "com.puer.app.menubar"
        statusItem.menu = menu
        // Give the button its image and nothing more.
        //
        // The full refresh() must NOT run here. It calls lidClosed(), which
        // spawns ioreg and blocks on waitUntilExit() — on the main thread, in
        // the same turn of the run loop that AppKit uses to place the item.
        // Stall it there and placement falls back to a default slot under the
        // notch. This is the difference between the app (x=829, hidden) and a
        // bare probe that does nothing but create the item (x=1041, visible).
        setIcon(enabled: isEnabled)
        // Let the run loop finish placing before doing any blocking work.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refresh()
        }
    }

    func installStatusItem(_ tag: String) {
        placing = true
        hiddenTicks = 0
        makeStatusItem()
        ensurePlaced(tag: tag, attempt: 0)
    }

    // Verify the cup actually ended up visible, and fix it if not.
    //
    // Two failure modes, and they need different medicine:
    //  • the item gets no slot at all (window has no screen) — sometimes racy,
    //    a rebuild can win it;
    //  • the item gets a slot *under the notch* — a rebuild NEVER wins it.
    //
    // Measured: recreating a badly-placed item leaves x pinned to the same wrong
    // value (5 recreates here, 8 and 28 in earlier investigations — never once
    // rescued). A freshly *launched process* with the position seeded beforehand,
    // by contrast, landed correctly 10 times out of 10 at x=1041. So after a
    // couple of cheap in-process retries we stop fighting and relaunch, which is
    // the only move that actually works.
    func ensurePlaced(tag: String, attempt: Int) {
        // Wait, then look — don't rebuild.
        //
        // Checking at half a second reports a false "hidden": right after launch
        // the button's window legitimately has no screen yet. Tearing the item
        // down on that false reading is what scrambled placement here — across
        // restarts the cup jumped 0 → 1496 → 547, never landing where the seed
        // said. And a rebuild cannot rescue a badly-placed item anyway (5 tries
        // in a probe, 8 and 28 in earlier rounds — pinned every time). So the
        // only honest options are: wait longer, or start a fresh process.
        let delays: [Double] = [1.5, 2.0, 3.0]
        guard attempt < delays.count else {
            logPlacement("\(tag)#hidden")
            placing = false
            reportUnplaceable()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
            guard let self = self else { return }
            if self.itemIsVisible() {
                self.logPlacement("\(tag)#ok")
                self.hiddenTicks = 0
                self.placing = false
                return
            }
            self.ensurePlaced(tag: tag, attempt: attempt + 1)
        }
    }

    // The cup could not be placed anywhere the user can see it.
    //
    // Do not fight this with restarts. The usual reason is simply that the menu
    // bar is FULL: with no free slot in the strip right of the notch, macOS
    // pushes a new status item leftward — under the notch, then into the app-menu
    // area — where it is invisible. Measured directly: six freshly created items
    // stacked at x=554, 528, 500, 471, 442, 414 while the visible strip was
    // 848…1512, i.e. not one of them could get in. No preferred-position value
    // conjures a slot that isn't there, and neither does relaunching.
    //
    // So say so, once, where the user will actually see it — a silently missing
    // icon is what made this take so long to diagnose in the first place.
    func reportUnplaceable() {
        guard !warnedUnplaceable else { return }
        warnedUnplaceable = true
        // Once per run is still too often — the app relaunches at every login,
        // and a modal on every login would be worse than the missing icon it is
        // reporting. Once a day is enough to explain a cup that isn't there.
        let stampKey = "puerUnplaceableWarnedAt"
        let now = Date().timeIntervalSince1970
        let last = UserDefaults.standard.double(forKey: stampKey)
        guard now - last > 86_400 else {
            NSLog("puer[unplaceable]: still no free slot; warning already shown today")
            return
        }
        UserDefaults.standard.set(now, forKey: stampKey)
        let region = visibleMenuBarRegion().map { "\(Int($0.minX))…\(Int($0.maxX))" } ?? "n/a"
        NSLog("puer[unplaceable]: no free slot in the visible menu bar (\(region)); the bar is full")

        // Open the window rather than throw up a modal. The window carries the
        // same explanation in its note *and* gives the user working controls —
        // a dialog would only announce that the icon is missing and leave them
        // with no way to reach Puer at all.
        DispatchQueue.main.async { [weak self] in self?.showWindow() }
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
                if self.itemIsVisible() {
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
        // Log the verdict, not just the numbers: "on a screen" was the misleading
        // signal that let an invisible cup look like a success for months.
        let region = visibleMenuBarRegion().map { "\(Int($0.minX))…\(Int($0.maxX))" } ?? "n/a"
        NSLog("puer[\(tag)]: x=\(Int(w.frame.minX)) visibleRegion=\(region) "
            + "\(itemIsVisible() ? "VISIBLE" : "HIDDEN") winFrame=\(NSStringFromRect(w.frame)) onScreen=\(onScreen)")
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
        // Read the value off the AppleClamshellState line itself.
        //
        // `ioreg -r -k … -d 1` prints the whole matching object, not just the key
        // we asked for, and several of its other properties are "Yes" —
        // IOPMUserIsActive, SleepDisabled, AppleClamshellCausesSleep, Standby
        // Enabled, IOPMUserTriggeredFullWake. So a bare `out.contains("= Yes")`
        // matched one of those and reported the lid closed while it was open,
        // every single time. Sleep behaviour was never affected (the daemon does
        // its own, correct, per-line parse) but the status text always lied.
        for line in out.split(separator: "\n") where line.contains("\"AppleClamshellState\"") {
            return line.contains("Yes")
        }
        return nil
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

    // The bowl from the app icon, sized for the menu bar. Loaded once — the
    // refresh tick runs every 5 s and reading a PNG off disk that often would be
    // silly.
    //
    // isTemplate is the whole point: macOS then draws the silhouette in the
    // bar's own colour, so it follows light/dark, the wallpaper tint behind a
    // translucent bar, and the inverted look while the menu is open. A coloured
    // image gets all three wrong — which is why the bar keeps the flat bowl
    // while the Dock gets the orange one.
    // Two drawings of the same bowl: solid and steaming when Puer is holding the
    // Mac awake, a bare outline when it isn't. Same distinction the SF Symbol
    // cup made with .fill, and the one macOS itself uses — filled means doing
    // something.
    //
    // Both PNGs are the SAME 512x512 canvas with the bowl on the SAME
    // coordinates; the outline one simply has the steam erased rather than
    // cropped out. That is what keeps the swap quiet: scaled from the full
    // canvas, the bowl lands in exactly the same place at exactly the same size
    // in both states, so switching Puer on and off doesn't make the item jump,
    // resize, or stretch. Sizing by the ink instead would blow the outline bowl
    // up to fill the whole box the moment the steam went away.
    //
    // isTemplate is the other half: macOS then draws the silhouette in the bar's
    // own colour, so it follows light/dark, the wallpaper tint behind a
    // translucent bar, and the inverted look while the menu is open. A coloured
    // image gets all three wrong — which is why the bar gets a flat bowl while
    // the Dock gets the orange one.
    lazy var barGlyphs: [Bool: NSImage] = {
        var out: [Bool: NSImage] = [:]
        for (enabled, name) in [(true, "tea"), (false, "tea-off")] {
            guard let path = Bundle.main.path(forResource: name, ofType: "png"),
                  let img = NSImage(contentsOfFile: path), img.size.height > 0 else {
                NSLog("puer[icon]: no bundled \(name).png — falling back to the SF Symbol cup")
                continue
            }
            let box: CGFloat = 15   // the art has no padding of its own, so a hair under an SF Symbol
            let k = min(box / img.size.width, box / img.size.height)
            img.size = NSSize(width: (img.size.width * k).rounded(),
                              height: (img.size.height * k).rounded())
            img.isTemplate = true
            out[enabled] = img
            NSLog("puer[icon]: \(enabled ? "on" : "off") glyph from \(path)")
        }
        return out
    }()

    // The fallback matters for a binary run straight from swiftc, with no bundle
    // around it — the tests do exactly that.
    func setIcon(enabled: Bool) {
        if let img = barGlyphs[enabled] {
            statusItem.button?.image = img
        } else if let img = NSImage(systemSymbolName: enabled ? "cup.and.saucer.fill" : "cup.and.saucer",
                                    accessibilityDescription: "Puer") {
            img.isTemplate = true
            statusItem.button?.image = img
        }
        statusItem.button?.imagePosition = .imageOnly
    }

    @objc func refresh() {
        // Just the bowl — solid and steaming when on, an outline when off. No
        // countdown: the lid is closed when it would matter, so nobody would see
        // it anyway.
        setIcon(enabled: isEnabled)

        // The lid is no longer read on every tick — only syncWindow needs it, and
        // only while the window is up. That's one less ioreg process every 5 s.

        rebuildMenu()
        syncWindow()
        watchPlacement()
    }

    // Self-heal while running. The cup has been seen land correctly and then get
    // pushed under the notch minutes later, so a one-off check at launch isn't
    // enough. Ride the existing 5 s refresh tick and act only after three
    // consecutive hidden readings (~15 s), so a single odd sample — or the beat
    // right after the item is rebuilt — doesn't trigger a restart.
    func watchPlacement() {
        guard statusItem != nil, !placing else { return }
        if itemIsVisible() {
            hiddenTicks = 0
            return
        }
        hiddenTicks += 1
        if hiddenTicks >= 3 {
            hiddenTicks = 0
            logPlacement("watchdog#hidden")
            reportUnplaceable()
        }
    }

    // nil means "nothing worth saying" — and then nothing is said.
    //
    // Only one of these states is news. The countdown is: it is the one fact
    // nothing else on screen carries, and with the lid shut and an external
    // display attached it is genuinely readable. "Lid open — staying awake" is
    // not: the lid is plainly open, and "staying awake" is the ticked row read
    // back. Nor is "Puer is off", which the ticked *Off* already says. A status
    // line that mostly restates the control above it teaches people not to read
    // it, so it only appears when it has something of its own.
    func statusLine(enabled: Bool, lid: Bool?, st: Status?) -> String? {
        guard enabled else { return nil }
        guard let lid = lid else { return "Status unavailable" }
        guard lid else { return nil }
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

    // The menu is nothing but the choices.
    //
    // No status line and no caption above the list: both were grey, unclickable
    // rows that pushed the actual controls down and said what the ticked row and
    // the icon already say. The live status still has a home — the window, where
    // there is room to read it. (Status text belongs in the window that was built
    // for exactly this; a menu you open for one click doesn't need a preamble.)
    func rebuildMenu() {
        menu.removeAllItems()

        // The whole of Puer's settings: one question, and its answers in a flat
        // list. Flat, not a submenu — with the on/off switch folded in there is
        // only one thing to set, and burying it a level down would mean two
        // clicks to change the single decision the app exists to make.
        let cur = currentChoice()
        for opt in options {
            let mi = NSMenuItem(title: opt.label, action: #selector(chooseAction(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = opt.secs
            mi.state = (opt.secs == cur) ? .on : .off
            mi.image = menuSymbol(opt.symbol)
            menu.addItem(mi)
        }

        menu.addItem(.separator())

        let openWindow = NSMenuItem(title: "Open Puer Window…", action: #selector(openWindowAction),
                                    keyEquivalent: "")
        openWindow.target = self
        openWindow.image = menuSymbol("macwindow")
        menu.addItem(openWindow)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Puer", action: #selector(quitAction), keyEquivalent: "q")
        quit.target = self
        quit.image = menuSymbol("power")
        menu.addItem(quit)
    }

    // A menu-item glyph at the size AppKit expects. Template, so it follows the
    // menu's own colour — including the inverted look while the row is
    // highlighted, which a coloured image would get wrong.
    func menuSymbol(_ name: String) -> NSImage? {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        img.isTemplate = true
        img.size = NSSize(width: 15, height: 15)
        return img
    }

    // ── window ────────────────────────────────────────────────────
    //
    // The menu bar cannot be relied on: when the bar is full there is no slot
    // for the cup and macOS hides it under the notch, with nothing the app can
    // do about it (see reportUnplaceable). The window is the control surface
    // that always works — reachable from the Dock, whatever the bar is doing.

    func makeWindow() {
        guard window == nil else { return }

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
                         styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Puer"
        w.isReleasedWhenClosed = false   // closing hides it; the Dock icon reopens
        w.center()

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 15, weight: .medium)

        let limitCaption = NSTextField(labelWithString: "Sleep after closing the lid")
        limitCaption.textColor = .secondaryLabelColor

        // The same single list as the menu — including Off. The window used to
        // carry a "Keep awake" checkbox as well; two controls for one decision
        // is exactly the confusion this drops.
        limitPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for opt in options {
            let mi = NSMenuItem(title: opt.label, action: nil, keyEquivalent: "")
            mi.representedObject = opt.secs
            mi.image = menuSymbol(opt.symbol)
            limitPopup.menu?.addItem(mi)
            // Off is a different kind of answer from the delays; a rule after it
            // says so without a word of explanation.
            if opt.secs == OFF { limitPopup.menu?.addItem(.separator()) }
        }
        limitPopup.target = self
        limitPopup.action = #selector(limitChangedInWindow)

        noteLabel = NSTextField(wrappingLabelWithString: "")
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.font = .systemFont(ofSize: 11)

        let quit = NSButton(title: "Quit Puer", target: self, action: #selector(quitAction))
        quit.bezelStyle = .rounded

        let stack = NSStackView(views: [statusLabel, limitCaption,
                                        limitPopup, noteLabel, quit])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setCustomSpacing(20, after: noteLabel)

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            noteLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
        ])
        w.contentView = content
        window = w
        syncWindow()
    }

    func showWindow() {
        makeWindow()
        syncWindow()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // Push current state into the window's controls. Cheap, and only does work
    // when the window actually exists and is on screen.
    func syncWindow() {
        // isReleasedWhenClosed is pinned to false at :589, so the old
        // `|| !w.isReleasedWhenClosed` was a constant true: once the window had
        // been opened even once, every 5 s tick ran the body and blocked the
        // main thread on an ioreg process it never needed.
        guard let w = window, w.isVisible else { return }
        guard statusLabel != nil else { return }
        // NSStackView drops hidden views out of the layout, so on the quiet
        // states the window closes up around the missing line instead of
        // leaving a gap where it used to be.
        let line = statusLine(enabled: isEnabled, lid: lidClosed(), st: readStatus())
        statusLabel.stringValue = line ?? ""
        statusLabel.isHidden = (line == nil)
        let cur = currentChoice()
        if let mi = limitPopup.menu?.items.first(where: { ($0.representedObject as? Int) == cur }) {
            limitPopup.select(mi)
        }
        noteLabel.stringValue = itemIsVisible()
            ? ""
            : "The cup isn’t in the menu bar — the bar is full, so macOS has no free "
            + "slot for it. Puer still works; use this window, or make room in the bar."
    }

    @objc func limitChangedInWindow() {
        guard let secs = limitPopup.selectedItem?.representedObject as? Int else { return }
        choose(secs)
    }

    // Clicking the Dock icon with no window open should bring it back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWindow() }
        return true
    }

    // Closing the window must not quit — Puer goes on running for the daemon.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // ── actions ───────────────────────────────────────────────────

    // Picking a delay turns Puer on as well as setting it: with one list, asking
    // for "2 hours" while off can only mean "start doing that".
    func choose(_ secs: Int) {
        do {
            try ensureCmdDir()
            if secs == OFF {
                if !FileManager.default.fileExists(atPath: PAUSE_FLAG),
                   !FileManager.default.createFile(atPath: PAUSE_FLAG, contents: nil) {
                    throw PuerError.write(PAUSE_FLAG)
                }
            } else {
                try String(secs).write(toFile: LIMIT_FILE, atomically: true, encoding: .utf8)
                if FileManager.default.fileExists(atPath: PAUSE_FLAG) {
                    try FileManager.default.removeItem(atPath: PAUSE_FLAG)
                }
            }
        } catch {
            reportFailure(error)
            return
        }
        refresh()
    }

    // 0700: the daemon runs as root and will take orders from whatever is in
    // here, so nobody else on the Mac gets to put anything in it.
    func ensureCmdDir() throws {
        try FileManager.default.createDirectory(
            atPath: CMD_DIR, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: CMD_DIR)
    }

    // Every write used to go through try?, so a setting that never reached the
    // daemon looked exactly like one that took effect. Say so instead.
    func reportFailure(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Puer could not save that setting"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc func chooseAction(_ sender: NSMenuItem) {
        guard let secs = sender.representedObject as? Int else { return }
        choose(secs)
    }

    @objc func openWindowAction() { showWindow() }

    @objc func quitAction() { NSApp.terminate(nil) }
}

let app = NSApplication.shared

// `Puer --dump-menu` prints the menu it would show, and exits. The menu is the
// entire interface, so being able to assert on it — which row is ticked for a
// given state, what the rows even are — without a screenshot is worth the eight
// lines. Used by tests/test-menu.sh.
if CommandLine.arguments.contains("--dump-menu") {
    let probe = AppDelegate()
    probe.rebuildMenu()
    for item in probe.menu.items {
        if item.isSeparatorItem { print("---"); continue }
        print("\(item.state == .on ? "[x]" : "[ ]") \(item.title)")
    }
    exit(0)
}

// A regular app, not a menu-bar-only accessory: that puts Puer in the Dock, so
// there is always a way to open its window and reach the controls even when the
// menu bar has no free slot for the cup. The app does NOT activate itself at
// launch — it just sits in the Dock until the user wants it (or until the cup
// turns out to be unplaceable, which opens the window on its own).
app.setActivationPolicy(.regular)

// Minimal main menu, so the standard shortcuts work (⌘Q to quit, ⌘W to close
// the window). Without one a .regular app has no menu bar of its own at all.
let mainMenu = NSMenu()
let appMenuItem = NSMenuItem()
let appMenu = NSMenu()
appMenu.addItem(withTitle: "About Puer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
appMenu.addItem(.separator())
appMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
appMenu.addItem(withTitle: "Quit Puer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appMenuItem.submenu = appMenu
mainMenu.addItem(appMenuItem)
app.mainMenu = mainMenu

let delegate = AppDelegate()
app.delegate = delegate
app.run()
