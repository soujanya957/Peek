import Compression
import Foundation

/// One physical key: matrix position plus its placement from the keyboard's
/// own KLE layout definition (units of one key width, y pointing down).
struct Key {
    let row: Int, col: Int
    var x: Double, y: Double, w: Double, h: Double
    var r: Double, rx: Double, ry: Double

    /// The four corners after rotation, in key units.
    var corners: [(Double, Double)] {
        let a = r * .pi / 180
        return [(x, y), (x + w, y), (x + w, y + h), (x, y + h)].map { px, py in
            let dx = px - rx, dy = py - ry
            return (rx + dx * cos(a) - dy * sin(a), ry + dx * sin(a) + dy * cos(a))
        }
    }
}

struct Board {
    let name: String
    let rows: Int, cols: Int
    var keys: [Key]
    var layers: [[UInt16]]  // [layer][row * cols + col]

    func index(_ key: Key) -> Int { key.row * cols + key.col }

    /// Reads layout definition and keymap from the keyboard.
    @MainActor
    static func load(from dev: VialDevice) async -> Board? {
        // Vial: definition size, then 32-byte pages of xz-compressed JSON.
        guard let s = await dev.ask([0xFE, 0x01]) else { return nil }
        let size = Int(s[0]) | Int(s[1]) << 8 | Int(s[2]) << 16 | Int(s[3]) << 24
        guard size > 0, size < 1 << 16 else { return nil }
        var blob: [UInt8] = []
        var page = 0
        while blob.count < size {
            guard let p = await dev.ask([0xFE, 0x02, UInt8(page & 0xFF), UInt8(page >> 8)]) else { return nil }
            blob += p
            page += 1
        }
        guard let json = unxz(Array(blob.prefix(size))),
              let def = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let matrix = def["matrix"] as? [String: Any],
              let rows = matrix["rows"] as? Int, let cols = matrix["cols"] as? Int,
              let layouts = def["layouts"] as? [String: Any],
              let kle = layouts["keymap"] as? [Any]
        else { return nil }

        var keys = parseKLE(kle)
        guard !keys.isEmpty else { return nil }
        // Normalise so the top-left of the bounding box is (0, 0).
        let pts = keys.flatMap { $0.corners }
        let minX = pts.map { $0.0 }.min()!, minY = pts.map { $0.1 }.min()!
        for i in keys.indices {
            keys[i].x -= minX; keys[i].rx -= minX
            keys[i].y -= minY; keys[i].ry -= minY
        }

        // VIA: layer count, then the keymap buffer (big-endian u16 per key).
        guard let lc = await dev.ask([0x11], echo: 1) else { return nil }
        let layerCount = Int(lc[1])
        let total = layerCount * rows * cols * 2
        var raw: [UInt8] = []
        while raw.count < total {
            let n = min(28, total - raw.count)
            let off = raw.count
            guard let p = await dev.ask([0x12, UInt8(off >> 8), UInt8(off & 0xFF), UInt8(n)], echo: 4) else { return nil }
            raw += p[4..<(4 + n)]
        }
        let per = rows * cols
        let layers = (0..<layerCount).map { l in
            (0..<per).map { i in UInt16(raw[(l * per + i) * 2]) << 8 | UInt16(raw[(l * per + i) * 2 + 1]) }
        }
        return Board(name: def["name"] as? String ?? "Keyboard", rows: rows, cols: cols, keys: keys, layers: layers)
    }

    /// Minimal keyboard-layout-editor parser: positions, sizes and rotation.
    private static func parseKLE(_ rowsJSON: [Any]) -> [Key] {
        var keys: [Key] = []
        var x = 0.0, y = 0.0, w = 1.0, h = 1.0, r = 0.0, rx = 0.0, ry = 0.0
        for case let row as [Any] in rowsJSON {
            for item in row {
                if let p = item as? [String: Any] {
                    func num(_ k: String) -> Double? { (p[k] as? NSNumber)?.doubleValue }
                    if let v = num("r") { r = v }
                    if let v = num("rx") { rx = v; x = rx; y = ry }
                    if let v = num("ry") { ry = v; x = rx; y = ry }
                    if let v = num("x") { x += v }
                    if let v = num("y") { y += v }
                    if let v = num("w") { w = v }
                    if let v = num("h") { h = v }
                } else if let label = item as? String {
                    let first = label.split(separator: "\n", omittingEmptySubsequences: false).first ?? ""
                    let parts = first.split(separator: ",").compactMap { Int($0) }
                    if parts.count == 2 {
                        keys.append(Key(row: parts[0], col: parts[1], x: x, y: y, w: w, h: h, r: r, rx: rx, ry: ry))
                    }
                    x += w
                    w = 1; h = 1
                }
            }
            y += 1
            x = rx
        }
        return keys
    }

    private static func unxz(_ data: [UInt8]) -> Data? {
        let cap = 1 << 18
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        defer { dst.deallocate() }
        let n = compression_decode_buffer(dst, cap, data, data.count, nil, COMPRESSION_LZMA)
        return n > 0 ? Data(bytes: dst, count: n) : nil
    }
}

/// Mirrors the firmware's layer state by watching which physical keys go down.
struct LayerSim {
    var defaultLayer = 0
    var toggled = Set<Int>()
    var held: [Int: Int] = [:]  // key index -> layer it holds on
    var oneShot: Int?

    var active: [Int] {
        var s = toggled.union(held.values)
        s.insert(defaultLayer)
        if let o = oneShot { s.insert(o) }
        return s.sorted(by: >)
    }
    var top: Int { active.first ?? 0 }

    /// Keycode the key would produce right now, and whether it fell through
    /// from a lower layer than the top one.
    func resolve(_ idx: Int, _ layers: [[UInt16]]) -> (code: UInt16, inherited: Bool) {
        let act = active
        for l in act where l < layers.count {
            let kc = layers[l][idx]
            if kc != 0x0001 { return (kc, l != act.first) }
        }
        return (0, false)
    }

    /// Returns true if a non-momentary layer change happened (toggle, TO, DF).
    mutating func press(_ idx: Int, _ layers: [[UInt16]]) -> Bool {
        let kc = resolve(idx, layers).code
        switch Keycode.layerAction(kc) {
        case .momentary(let n): held[idx] = n
        case .toggle(let n):
            if toggled.contains(n) { toggled.remove(n) } else { toggled.insert(n) }
            return true
        case .to(let n):
            toggled = n == defaultLayer ? [] : [n]
            return true
        case .setDefault(let n):
            defaultLayer = n
            return true
        case .oneShot(let n): oneShot = n
        case .none: oneShot = nil
        }
        return false
    }

    mutating func release(_ idx: Int) { held[idx] = nil }
}
