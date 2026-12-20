import AppKit

/// What the overlay should draw for one key right now.
struct KeyFace: Equatable {
    var code: UInt16
    var inherited: Bool
    var pressed: Bool
    var isTrigger: Bool
    /// Launcher-layer action name; replaces the keycode legend when set.
    var label: String? = nil
    /// Small second line under a custom label (e.g. the app on a workspace).
    var sub: String? = nil
}

final class OverlayView: NSView {
    static let unit: CGFloat = 66
    static let pad: CGFloat = 20
    /// Space above the keys: the info pill, a gap, and the case margin.
    static let header: CGFloat = 54
    /// How far each half's case outline sits outside its keys.
    static let caseMargin: CGFloat = 14
    static let pillHeight: CGFloat = 36
    /// How far a keycap stands proud of its base, and so how far it travels when pressed.
    static let lift: CGFloat = 11

    var board: Board? { didSet { cached = nil; needsDisplay = true } }
    var faces: [KeyFace] = [] { didSet { if faces != oldValue { animate() } } }
    var shiftHeld = false { didSet { if shiftHeld != oldValue { needsDisplay = true } } }
    var layerIndex = 0 { didSet { if layerIndex != oldValue { pulse = 1; animate() } } }
    /// Friendly layer names from the config ("Symbols", "Arrows", ...).
    var names: [Int: String] = [:] { didSet { cached = nil; needsDisplay = true } }
    private var cached: Pieces?
    /// Snapshots have no blurred window behind them, so paint a solid backdrop.
    var opaqueBackground = false

    // Animation state: per-key press depth (0 up … 1 fully down) and a glow that decays after a layer change.
    private var depth: [CGFloat] = []
    private var velocity: [CGFloat] = []
    private var pulse: CGFloat = 0
    private var ticker: Timer?

    override var isFlipped: Bool { true }

    /// One muted accent per layer.
    static func accent(_ layer: Int) -> NSColor {
        let palette: [NSColor] = [
            NSColor(calibratedRed: 0.80, green: 0.84, blue: 0.90, alpha: 1),  // silver
            NSColor(calibratedRed: 0.95, green: 0.64, blue: 0.74, alpha: 1),  // rose
            NSColor(calibratedRed: 0.56, green: 0.80, blue: 0.95, alpha: 1),  // sky
            NSColor(calibratedRed: 0.95, green: 0.83, blue: 0.56, alpha: 1),  // sand
            NSColor(calibratedRed: 0.63, green: 0.71, blue: 0.98, alpha: 1),  // periwinkle
            NSColor(calibratedRed: 0.58, green: 0.88, blue: 0.73, alpha: 1),  // mint
            NSColor(calibratedRed: 0.78, green: 0.67, blue: 0.96, alpha: 1),  // lilac
            NSColor(calibratedRed: 0.98, green: 0.72, blue: 0.60, alpha: 1),  // peach
        ]
        return palette[((layer % palette.count) + palette.count) % palette.count]
    }

    private static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func size(for board: Board) -> NSSize {
        let pts = board.keys.flatMap { $0.corners }
        let w = pts.map { $0.0 }.max() ?? 1, h = pts.map { $0.1 }.max() ?? 1
        return NSSize(width: CGFloat(w) * unit + pad * 2, height: CGFloat(h) * unit + pad * 2 + header)
    }

    // MARK: animation

    private func animate() {
        needsDisplay = true
        guard ticker == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    /// Each cap is a damped spring: it drops fast under a press and bounces slightly on release.
    private func step() {
        if depth.count != faces.count {
            depth = faces.map { $0.pressed ? 1 : 0 }
            velocity = [CGFloat](repeating: 0, count: faces.count)
        }
        var moving = false
        for i in faces.indices {
            let target: CGFloat = faces[i].pressed ? 1 : 0
            velocity[i] = (velocity[i] + (target - depth[i]) * (target == 1 ? 0.55 : 0.30)) * 0.58
            depth[i] += velocity[i]
            if abs(target - depth[i]) < 0.004, abs(velocity[i]) < 0.004 {
                depth[i] = target
                velocity[i] = 0
            } else {
                moving = true
            }
        }
        pulse = pulse < 0.02 ? 0 : pulse * 0.9
        if pulse > 0 { moving = true }
        needsDisplay = true
        if !moving { ticker?.invalidate(); ticker = nil }
    }

    /// Jump straight to the final state (used for still snapshots).
    func settle() {
        depth = faces.map { $0.pressed ? 1 : 0 }
        velocity = [CGFloat](repeating: 0, count: faces.count)
        pulse = 0
    }

    // MARK: drawing — technical line drawing: white sheet, black hairlines, keycaps in outline

    private static let ink = NSColor(white: 0.07, alpha: 1)
    private static let paper = NSColor(white: 0.985, alpha: 1)

    private static func mono(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let board else { return }
        let accent = Self.accent(layerIndex)
        let ink = Self.ink

        // Three separate pieces float on the screen: an info pill, and one case per keyboard half.
        // Everything between them is left clear.
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if opaqueBackground {
            NSColor(white: 0.62, alpha: 1).setFill()
            bounds.fill()
        }
        let pieces = shapes(board)
        for (path, inner) in [(pieces.pill, nil), (pieces.left, pieces.leftInner), (pieces.right, pieces.rightInner)] as [(CGPath, CGPath?)] {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setFillColor(Self.paper.withAlphaComponent(opaqueBackground ? 1 : 0.78).cgColor)
            ctx.fillPath()
            // Outline drawn fully inside the edge, so it stays crisp against any background.
            ctx.addPath(path)
            ctx.clip()
            ctx.addPath(path)
            ctx.setStrokeColor(ink.cgColor)
            ctx.setLineWidth(3.2)
            ctx.strokePath()
            if let inner {
                // A second, fine line just inside: the lip of the case.
                ctx.addPath(inner)
                ctx.setStrokeColor(ink.withAlphaComponent(0.32).cgColor)
                ctx.setLineWidth(0.75)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
        drawHeader(board, in: pieces.pillRect)

        let u = Self.unit
        for (i, key) in board.keys.enumerated() where i < faces.count {
            let face = faces[i]
            let legend = Keycode.legend(face.code)
            let d = max(0, min(1.08, i < depth.count ? depth[i] : (face.pressed ? 1 : 0)))
            NSGraphicsContext.saveGraphicsState()
            let t = NSAffineTransform()
            t.translateX(by: Self.pad + CGFloat(key.rx) * u, yBy: Self.pad + Self.header + CGFloat(key.ry) * u)
            t.rotate(byDegrees: CGFloat(key.r))
            t.concat()
            let slot = NSRect(x: CGFloat(key.x - key.rx) * u, y: CGFloat(key.y - key.ry) * u,
                              width: CGFloat(key.w) * u, height: CGFloat(key.h) * u).insetBy(dx: 4, dy: 3)
            let isEmpty = legend.kind == .empty && face.label == nil

            if isEmpty && d == 0 {
                // Unused position: a dotted footprint only.
                let foot = NSBezierPath(roundedRect: slot.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
                foot.lineWidth = 0.75
                foot.setLineDash([1.5, 3], count: 2, phase: 0)
                ink.withAlphaComponent(face.isTrigger ? 0.9 : 0.28).setStroke()
                foot.stroke()
                NSGraphicsContext.restoreGraphicsState()
                continue
            }

            // Keys the current layer defines are drawn in full ink; ones showing through are ghosted.
            let line = ink.withAlphaComponent(face.inherited ? 0.24 : 1)
            let own = !face.inherited && !isEmpty && layerIndex != 0

            // The cap stands `lift` above the plate: top face, and a front wall down to its footprint.
            // Pressing slides the top face down until it is flush.
            let travel = Self.lift * d
            var top = slot.insetBy(dx: 2.5, dy: 0)  // caps taper toward the top
            top.size.height -= Self.lift
            top.origin.y += travel
            let body = NSRect(x: slot.minX, y: top.minY, width: slot.width, height: slot.maxY - top.minY)
            let capRect = top

            // Footprint on the plate (visible as a ground line under a raised cap).
            let bodyPath = NSBezierPath(roundedRect: body, xRadius: 9, yRadius: 9)
            Self.paper.setFill()
            bodyPath.fill()
            // Front wall: fine vertical hatching so the height reads at a glance.
            if body.height - top.height > 1.5, !face.inherited {
                NSGraphicsContext.saveGraphicsState()
                bodyPath.addClip()
                let hatch = NSBezierPath()
                var x = body.minX + 3
                while x < body.maxX {
                    hatch.move(to: NSPoint(x: x, y: top.maxY - 9))
                    hatch.line(to: NSPoint(x: x, y: body.maxY))
                    x += 3.5
                }
                hatch.lineWidth = 0.5
                line.withAlphaComponent(0.42).setStroke()
                hatch.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }
            line.setStroke()
            bodyPath.lineWidth = 1
            bodyPath.stroke()

            // Top face.
            let cap = NSBezierPath(roundedRect: top, xRadius: 8, yRadius: 8)
            Self.paper.setFill()
            cap.fill()
            if own {
                accent.withAlphaComponent(0.26).setFill()  // a wash of the layer colour
                cap.fill()
            }
            if d > 0.02 {
                ink.withAlphaComponent(min(d, 1)).setFill()  // held: inked solid
                cap.fill()
            }
            line.setStroke()
            cap.lineWidth = 0.75
            cap.stroke()
            if face.isTrigger {
                let ring = NSBezierPath(roundedRect: top.insetBy(dx: 3, dy: 3), xRadius: 6.5, yRadius: 6.5)
                ring.lineWidth = 0.75
                line.setStroke()
                ring.stroke()
            }

            // Legends. Shift held: the shifted character takes the main spot.
            var mainText = legend.main, cornerText = legend.shifted, subText = legend.sub
            if let custom = face.label {
                mainText = custom
                cornerText = nil
                subText = face.sub
            } else if shiftHeld, let s = legend.shifted {
                mainText = s
                cornerText = legend.main
            }
            if cornerText?.lowercased() == mainText.lowercased() { cornerText = nil }
            // Layer keys are labelled with the layer's name rather than its number.
            if face.label == nil, legend.kind == .layer, let target = Keycode.targetLayer(face.code), let n = names[target] {
                if mainText == "L\(target)" { mainText = n } else if subText == "L\(target)" { subText = n }
            }

            let color: NSColor = d > 0.5 ? Self.paper : ink.withAlphaComponent(face.inherited ? 0.36 : 1)
            let n = mainText.count
            let mainSize: CGFloat = n <= 1 ? 22 : n <= 3 ? 16.5 : n <= 5 ? 13.5 : n <= 8 ? 11 : 9.5
            if let cornerText {
                let corner = NSAttributedString(string: cornerText, attributes: [
                    .font: Self.font(10, .regular), .foregroundColor: color.withAlphaComponent(color.alphaComponent * 0.55),
                ])
                let cs = corner.size()
                corner.draw(at: NSPoint(x: capRect.maxX - cs.width - 6, y: capRect.minY + 2))
            }
            let main = NSAttributedString(string: mainText, attributes: [
                .font: Self.font(mainSize, n <= 1 ? .regular : .medium), .foregroundColor: color,
            ])
            let ms = main.size()
            main.draw(at: NSPoint(x: capRect.midX - ms.width / 2,
                                  y: capRect.midY - ms.height / 2 - (subText != nil ? 5 : 0)))
            if let subText {
                let sub = NSAttributedString(string: subText.uppercased(), attributes: [
                    .font: Self.mono(7, .medium), .kern: 0.6,
                    .foregroundColor: color.withAlphaComponent(color.alphaComponent * 0.7),
                ])
                let ss = sub.size()
                sub.draw(at: NSPoint(x: capRect.midX - ss.width / 2, y: capRect.maxY - ss.height - 3))
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    // MARK: shapes

    private func titleText(_ l: Int) -> NSAttributedString {
        let ink = Self.ink
        let s = NSMutableAttributedString(string: "L\(l)", attributes: [
            .font: Self.mono(14, .bold), .foregroundColor: ink,
        ])
        if let n = names[l] {
            s.append(NSAttributedString(string: "  \(n.uppercased())", attributes: [
                .font: Self.mono(14, .regular), .kern: 1.1, .foregroundColor: ink,
            ]))
        }
        return s
    }

    private func tagText(_ l: Int, on: Bool) -> NSAttributedString {
        let fg = on ? Self.paper : Self.ink
        let s = NSMutableAttributedString(string: "L\(l)", attributes: [
            .font: Self.mono(10.5, .bold), .foregroundColor: fg,
        ])
        if let n = names[l] {
            s.append(NSAttributedString(string: " \(n.uppercased())", attributes: [
                .font: Self.mono(10.5, .regular), .kern: 0.5, .foregroundColor: fg.withAlphaComponent(on ? 0.85 : 0.6),
            ]))
        }
        return s
    }

    private func usedLayers(_ board: Board) -> [Int] {
        board.layers.indices.filter { l in !board.layers[l].allSatisfy { $0 == 1 } }
    }

    struct Pieces {
        let pill: CGPath, pillRect: NSRect
        let left: CGPath, right: CGPath
        let leftInner: CGPath, rightInner: CGPath
    }

    private static func grow(_ p: CGPath, _ r: CGFloat) -> CGPath {
        p.union(p.copy(strokingWithWidth: 2 * r, lineCap: .round, lineJoin: .round, miterLimit: 1))
    }

    private static func shrink(_ p: CGPath, _ r: CGFloat) -> CGPath {
        p.subtracting(p.copy(strokingWithWidth: 2 * r, lineCap: .round, lineJoin: .round, miterLimit: 1))
    }

    /// Outline of everything drawn: the pill, and one case per half. A case is the merged shape of
    /// that half's keys, grown generously and then pulled back in, which fills the notches between
    /// keys and leaves one smooth outline that still follows the column stagger.
    func shapes(_ board: Board) -> Pieces {
        if let cached { return cached }
        let u = Self.unit
        let centers = board.keys.map { k in k.corners.reduce(0) { $0 + $1.0 } / 4 }
        let mid = ((centers.min() ?? 0) + (centers.max() ?? 0)) / 2
        var halves: [CGPath?] = [nil, nil]
        for (i, key) in board.keys.enumerated() {
            let t = CGAffineTransform(translationX: Self.pad + CGFloat(key.rx) * u,
                                      y: Self.pad + Self.header + CGFloat(key.ry) * u)
                .rotated(by: CGFloat(key.r) * .pi / 180)
            let rect = CGRect(x: CGFloat(key.x - key.rx) * u, y: CGFloat(key.y - key.ry) * u,
                              width: CGFloat(key.w) * u, height: CGFloat(key.h) * u)
            let p = CGMutablePath()
            p.addRect(rect, transform: t)
            let side = centers[i] < mid ? 0 : 1
            halves[side] = halves[side]?.union(p) ?? p
        }
        let reach: CGFloat = 40
        let cases = halves.map { h -> CGPath in
            guard let h else { return CGMutablePath() }
            return Self.shrink(Self.grow(h, reach), reach - Self.caseMargin)
        }

        // Pill: wide enough for the longest layer title plus every layer tag, centred.
        let used = usedLayers(board)
        let titleW = used.map { titleText($0).size().width }.max() ?? 0
        let tagsW = used.reduce(0) { $0 + tagText($1, on: false).size().width + 14 + 5 } - 5
        let width = min(bounds.width - 8, 16 + 9 + 8 + titleW + 22 + tagsW + 12)
        let rect = NSRect(x: ((bounds.width - width) / 2).rounded(), y: 3.5, width: width, height: Self.pillHeight)
        let pill = CGPath(roundedRect: rect, cornerWidth: Self.pillHeight / 2, cornerHeight: Self.pillHeight / 2, transform: nil)
        let out = Pieces(pill: pill, pillRect: rect, left: cases[0], right: cases[1],
                         leftInner: Self.shrink(cases[0], 5), rightInner: Self.shrink(cases[1], 5))
        if bounds.width > 0 { cached = out }
        return out
    }

    /// Black-on-clear image of the pieces, used to cut the blur behind the window to the same shapes.
    func maskImage() -> NSImage? {
        guard let board else { return nil }
        let pieces = shapes(board)
        return NSImage(size: bounds.size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setFillColor(NSColor.black.cgColor)
            for path in [pieces.pill, pieces.left, pieces.right] {
                ctx.addPath(path)
                ctx.fillPath()
            }
            return true
        }
    }

    /// Inside the pill: colour dot and current layer on the left, a divider, then every layer as a tag.
    private func drawHeader(_ board: Board, in pill: NSRect) {
        let ink = Self.ink
        let used = usedLayers(board)
        var x = pill.minX + 16
        let dot = NSBezierPath(ovalIn: NSRect(x: x, y: pill.midY - 4.5, width: 9, height: 9))
        Self.accent(layerIndex).setFill()
        dot.fill()
        ink.setStroke()
        dot.lineWidth = 0.75
        dot.stroke()
        x += 9 + 8
        let title = titleText(layerIndex)
        title.draw(at: NSPoint(x: x, y: pill.midY - title.size().height / 2))
        x += (used.map { titleText($0).size().width }.max() ?? 0) + 11

        let divider = NSBezierPath()
        divider.move(to: NSPoint(x: x + 0.5, y: pill.minY + 8))
        divider.line(to: NSPoint(x: x + 0.5, y: pill.maxY - 8))
        divider.lineWidth = 0.75
        ink.withAlphaComponent(0.35).setStroke()
        divider.stroke()
        x += 11

        for l in used {
            let on = l == layerIndex
            let text = tagText(l, on: on)
            let r = NSRect(x: x, y: pill.midY - 10.5, width: text.size().width + 14, height: 21)
            let tag = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
            if on { ink.setFill(); tag.fill() }
            ink.withAlphaComponent(on ? 1 : 0.3).setStroke()
            tag.lineWidth = 0.75
            tag.stroke()
            text.draw(at: NSPoint(x: r.minX + 7, y: r.midY - text.size().height / 2))
            x += r.width + 5
        }
    }

    func png() -> Data? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}

/// Click-through floating panel that never takes focus.
@MainActor
final class OverlayController {
    let view = OverlayView()
    private let panel: NSPanel
    private let glass = NSVisualEffectView()
    private(set) var isVisible = false

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        // Blurred glass behind the drawing.
        glass.material = .sheet
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.appearance = NSAppearance(named: .aqua)
        glass.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        glass.addSubview(view)
        panel.contentView = glass
    }

    var windowNumber: Int { panel.windowNumber }

    func setBoard(_ board: Board?) {
        view.board = board
        if let board {
            let size = OverlayView.size(for: board)
            panel.setContentSize(size)
            view.frame = NSRect(origin: .zero, size: size)
            glass.maskImage = view.maskImage()
            panel.invalidateShadow()
        }
    }

    func setVisible(_ show: Bool) {
        guard show != isVisible else { return }
        isVisible = show
        if show {
            // Dead centre of whichever screen the pointer is on; rises a few points as it fades in.
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
            var target = panel.frame
            if let f = screen?.frame {
                let s = view.frame.size
                target = NSRect(x: (f.midX - s.width / 2).rounded(), y: (f.midY - s.height / 2).rounded(),
                                width: s.width, height: s.height)
            }
            panel.setFrame(target.offsetBy(dx: 0, dy: -10), display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(target, display: true)
            }
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isVisible else { return }
                    self.panel.orderOut(nil)
                }
            })
        }
    }
}
