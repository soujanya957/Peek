import AppKit
import ServiceManagement

@MainActor
final class App: NSObject, NSApplicationDelegate {
    private let dev = VialDevice()
    private let overlay = OverlayController()
    private var statusItem: NSStatusItem!
    private var statusLine = NSMenuItem(title: "Keyboard not connected", action: nil, keyEquivalent: "")
    private var triggerLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    private var board: Board?
    private var sim = LayerSim()
    private var launcher = Launcher()
    private var pressedAt: [Int: Date] = [:]
    private var pressed = Set<Int>()
    private var generation = 0

    private var heldSince: Date?
    private var flashUntil = Date.distantPast
    private var lastActivity = Date()
    private var capturingTrigger = false
    private var lastTriggerDown = Date.distantPast
    private var lastTop = 0
    private var vialRunning = false

    private let defaults = UserDefaults.standard
    private var pinned = false
    private var manualPause = false
    private var autoShow: Bool {
        get { defaults.object(forKey: "autoShow") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "autoShow") }
    }
    private var showLauncher: Bool {
        get { defaults.object(forKey: "showLauncher") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showLauncher") }
    }
    /// Matrix index of the hold-to-show key; -1 = none.
    private var trigger: Int {
        get { defaults.object(forKey: "trigger") as? Int ?? 3 * 12 + 0 }
        set { defaults.set(newValue, forKey: "trigger") }
    }
    private var paused: Bool { manualPause || vialRunning }

    // MARK: lifecycle

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Peek")
        rebuildMenu()

        dev.onConnect = { [weak self] in self?.restart() }
        dev.onDisconnect = { [weak self] in self?.stop(status: "Keyboard not connected") }

        // Vial talks to the same raw-HID endpoint; two clients would read each
        // other's replies, so stand down while it is open.
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkVial() }
        }
        RunLoop.main.add(t, forMode: .common)
        checkVial()
        if dev.isConnected { restart() }
    }

    private func checkVial() {
        let running = NSWorkspace.shared.runningApplications.contains {
            ($0.localizedName ?? "").lowercased().hasPrefix("vial")
        }
        guard running != vialRunning else { return }
        vialRunning = running
        if running { stop(status: "Paused while Vial is open") } else { restart() }
    }

    private func stop(status: String) {
        generation += 1
        dev.flush()
        board = nil
        pressed = []
        overlay.setVisible(false)
        statusItem.button?.appearsDisabled = true
        statusLine.title = status
    }

    private func restart() {
        guard dev.isConnected else { return stop(status: "Keyboard not connected") }
        guard !paused else { return stop(status: manualPause ? "Paused" : "Paused while Vial is open") }
        generation += 1
        let gen = generation
        Task { await run(gen) }
    }

    private func run(_ gen: Int) async {
        statusLine.title = "Reading keymap…"
        guard let b = await Board.load(from: dev) else {
            guard gen == generation else { return }
            statusLine.title = "Couldn't read keymap, retrying…"
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if gen == generation { restart() }
            return
        }
        guard gen == generation else { return }
        board = b
        launcher = Launcher.load(for: b)
        overlay.view.names = launcher.names
        sim = LayerSim()
        pressed = []
        pressedAt = [:]
        heldSince = nil
        overlay.setBoard(b)
        if CommandLine.arguments.contains("--pin") { pinned = true; print("window \(overlay.windowNumber)"); fflush(stdout) }
        statusItem.button?.appearsDisabled = false
        statusLine.title = "\(b.name) connected"
        updateTriggerLine()
        handleCLI()

        while gen == generation, dev.isConnected {
            if let reply = await dev.ask([0x02, 0x03], echo: 2) {
                guard gen == generation else { return }
                handleMatrix(reply)
            } else {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            let idle = !overlay.isVisible && pressed.isEmpty && Date().timeIntervalSince(lastActivity) > 5
            try? await Task.sleep(nanoseconds: idle ? 40_000_000 : 12_000_000)
        }
    }

    // MARK: matrix -> layer state -> overlay

    private func handleMatrix(_ reply: [UInt8]) {
        guard let board else { return }
        let bytesPerRow = (board.cols + 7) / 8
        var now = Set<Int>()
        for row in 0..<board.rows {
            var value = 0
            for b in 0..<bytesPerRow { value = value << 8 | Int(reply[2 + row * bytesPerRow + b]) }
            for col in 0..<board.cols where value >> col & 1 == 1 { now.insert(row * board.cols + col) }
        }
        let down = now.subtracting(pressed), up = pressed.subtracting(now)
        if !down.isEmpty || !up.isEmpty { lastActivity = Date() }

        // Double-tap the overlay key to pin the overlay open; double-tap again to release it.
        if down.contains(trigger), !capturingTrigger {
            if Date().timeIntervalSince(lastTriggerDown) < 0.35 {
                pinned.toggle()
                rebuildMenu()
                lastTriggerDown = .distantPast
            } else {
                lastTriggerDown = Date()
            }
        }

        if capturingTrigger, let k = down.first {
            capturingTrigger = false
            trigger = k
            updateTriggerLine()
            pressed = now
            return
        }

        if diagnose {
            for k in down.sorted() { print("down row \(k / board.cols) col \(k % board.cols)") }
            for k in up.sorted() { print("up   row \(k / board.cols) col \(k % board.cols)") }
        }

        // The launcher layer sits on a tap-or-hold key, so only treat it as held once the
        // key has been down long enough that the keyboard has also decided it is a hold.
        let top = sim.top
        let topReady = sim.held.contains { key, layer in
            let tapHold = (0x4000...0x4FFF).contains(Int(board.layers[0][key]))
            return layer == top && (!tapHold || Date().timeIntervalSince(pressedAt[key] ?? Date()) > 0.25)
        }
        let heldFor = sim.held.filter { $0.value == top }.keys
            .map { Date().timeIntervalSince(pressedAt[$0] ?? Date()) }.max() ?? 0
        let launcherHeld = topReady && (launcher.showLayers.contains(top)
            || launcher.showAfter[top].map { heldFor > $0 } == true)
        let shiftDown = now.contains { Self.isShift(sim.resolve($0, board.layers).code) }
            || !launcher.variantKeys.isDisjoint(with: now)
        if top != lastTop {
            lastTop = top
            if launcher.workspaceLayers.contains(top) { Launcher.refreshWorkspaces() }
        }
        if topReady {
            for k in down.sorted() { if let action = launcher.action(layer: top, key: k, shift: shiftDown) { Launcher.run(action) } }
        }

        for k in up { sim.release(k); pressedAt[k] = nil }
        for k in down.sorted() {
            pressedAt[k] = Date()
            if sim.press(k, board.layers) { flashUntil = Date().addingTimeInterval(1.5) }
        }
        pressed = now
        if sim.held.isEmpty { heldSince = nil } else if heldSince == nil { heldSince = Date() }

        // A short delay on held layers keeps quick layer-taps from flashing the overlay.
        let layerHeld = heldSince.map { Date().timeIntervalSince($0) > 0.2 } ?? false
        let show = pinned || now.contains(trigger) || (autoShow && (layerHeld || Date() < flashUntil))
            || (showLauncher && launcherHeld)

        if show {
            overlay.view.layerIndex = sim.top
            overlay.view.shiftHeld = now.contains { Self.isShift(sim.resolve($0, board.layers).code) }
            overlay.view.faces = faces(board, sim, pressed: now, shift: shiftDown)
        }
        overlay.setVisible(show)
    }

    private func faces(_ board: Board, _ sim: LayerSim, pressed: Set<Int>, shift: Bool = false) -> [KeyFace] {
        board.keys.map { key in
            let i = board.index(key)
            let r = sim.resolve(i, board.layers)
            let action = launcher.action(layer: sim.top, key: i, shift: shift)
            return KeyFace(code: r.code, inherited: r.inherited, pressed: pressed.contains(i), isTrigger: i == trigger,
                           label: action?.label, sub: action?.sub)
        }
    }

    /// Shift itself, or a modifier-only key / mod-tap that includes Shift.
    private static func isShift(_ kc: UInt16) -> Bool {
        let k = Int(kc)
        if k == 0xE1 || k == 0xE5 { return true }
        if (0x0100...0x1FFF).contains(k) { return k & 0xFF == 0 && k & 0x0200 != 0 }
        if (0x2000...0x3FFF).contains(k) { return k & 0x0200 != 0 }
        return false
    }

    // MARK: menu

    private func rebuildMenu() {
        let menu = NSMenu()
        statusLine.isEnabled = false
        triggerLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(triggerLine)
        menu.addItem(.separator())
        menu.addItem(item("Keep overlay on screen", #selector(togglePin), on: pinned))
        menu.addItem(item("Show when a layer is held or switched", #selector(toggleAuto), on: autoShow))
        menu.addItem(item("Show when the launcher layer is held", #selector(toggleLauncher), on: showLauncher))
        menu.addItem(item("Choose hold key…", #selector(chooseTrigger)))
        menu.addItem(item("Edit launcher keys…", #selector(editLauncher)))
        menu.addItem(.separator())
        menu.addItem(item("Reload keymap", #selector(reload)))
        menu.addItem(item("Pause", #selector(togglePause), on: manualPause))
        menu.addItem(item("Open at login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled))
        menu.addItem(.separator())
        menu.addItem(item("Quit", #selector(quit)))
        statusItem.menu = menu
        updateTriggerLine()
    }

    private func item(_ title: String, _ action: Selector, on: Bool = false) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        i.state = on ? .on : .off
        return i
    }

    private func updateTriggerLine() {
        if capturingTrigger {
            triggerLine.title = "Press the key to hold on the Corne…"
        } else if let board, trigger >= 0, trigger < board.rows * board.cols {
            let name = Keycode.legend(board.layers[0][trigger]).main
            triggerLine.title = "Hold key: \(name.isEmpty ? "unassigned key" : name) (row \(trigger / board.cols), col \(trigger % board.cols))"
        } else {
            triggerLine.title = "Hold key: not set"
        }
    }

    @objc private func togglePin() { pinned.toggle(); rebuildMenu() }
    @objc private func toggleAuto() { autoShow.toggle(); rebuildMenu() }
    @objc private func toggleLauncher() { showLauncher.toggle(); rebuildMenu() }
    @objc private func editLauncher() {
        Launcher.run(.init(label: "", commands: [["/usr/bin/open", "-t", Launcher.url.path]]))
    }
    @objc private func chooseTrigger() { capturingTrigger = true; updateTriggerLine() }
    @objc private func reload() { restart() }
    @objc private func togglePause() { manualPause.toggle(); rebuildMenu(); restart() }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSSound.beep() }
        rebuildMenu()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: command-line helpers (for testing)

    private var diagnose: Bool { CommandLine.arguments.contains("--diagnose") }

    /// `--snapshot out.png [layer]` renders one layer to a PNG and exits.
    private func handleCLI() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count, let board {
            var s = LayerSim()
            if i + 2 < args.count, let l = Int(args[i + 2]), l > 0 { s.toggled = [l] }
            overlay.view.layerIndex = s.top
            overlay.view.shiftHeld = args.contains("--shift")
            overlay.view.opaqueBackground = true
            // `--press 13,14` draws those matrix positions held down.
            var held = Set<Int>()
            if let j = args.firstIndex(of: "--press"), j + 1 < args.count {
                held = Set(args[j + 1].split(separator: ",").compactMap { Int($0) })
            }
            overlay.view.faces = faces(board, s, pressed: held, shift: args.contains("--shift"))
            overlay.view.settle()
            try? overlay.view.png()?.write(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        if diagnose {
            print("matrix \(board?.rows ?? 0)x\(board?.cols ?? 0), \(board?.layers.count ?? 0) layers; watching key presses")
            setvbuf(stdout, nil, _IOLBF, 0)
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
