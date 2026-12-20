import Foundation

/// QMK keycodes as used by Vial protocol 6 (the "new" keycode numbering).
enum Keycode {
    enum LayerAction { case none, momentary(Int), toggle(Int), to(Int), setDefault(Int), oneShot(Int) }
    enum Kind { case normal, layer, modifier, empty }

    struct Legend {
        var main: String
        var sub: String? = nil
        var kind: Kind = .normal
        /// What the key types with Shift held, when that differs.
        var shifted: String? = nil
    }

    static func layerAction(_ kc: UInt16) -> LayerAction {
        let k = Int(kc)
        switch k {
        case 0x4000...0x4FFF: return .momentary((k >> 8) & 0xF)  // LT(layer, kc)
        case 0x5000...0x51FF: return .momentary((k >> 5) & 0xF)  // LM(layer, mod)
        case 0x5200...0x521F: return .to(k & 0x1F)
        case 0x5220...0x523F: return .momentary(k & 0x1F)        // MO
        case 0x5240...0x525F: return .setDefault(k & 0x1F)
        case 0x5260...0x527F: return .toggle(k & 0x1F)
        case 0x5280...0x529F: return .oneShot(k & 0x1F)
        case 0x52C0...0x52DF: return .momentary(k & 0x1F)        // TT
        default: return .none
        }
    }

    /// The layer a layer key leads to, whatever its flavour.
    static func targetLayer(_ kc: UInt16) -> Int? {
        switch layerAction(kc) {
        case .none: return nil
        case .momentary(let n), .toggle(let n), .to(let n), .setDefault(let n), .oneShot(let n): return n
        }
    }

    static func legend(_ kc: UInt16) -> Legend {
        let k = Int(kc)
        switch k {
        case 0x0000, 0x0001: return Legend(main: "", kind: .empty)
        case 0x0002...0x00FF: return basic(k)
        case 0x0100...0x1FFF:  // modifiers + key
            let mods = (k >> 8) & 0x1F, base = k & 0xFF
            if base == 0 {
                let name = mods & 0xF == 0xF ? "Hyper" : mods & 0xF == 0x7 ? "Meh" : modString(mods)
                return Legend(main: name, kind: .modifier)
            }
            if mods & 0xF == 0x2, let s = shifted[base] { return Legend(main: s) }
            let name = basic(base).main
            return Legend(main: modString(mods) + (name.count == 1 ? name.uppercased() : name))
        case 0x2000...0x3FFF:  // mod-tap
            var l = basic(k & 0xFF)
            l.sub = modString((k >> 8) & 0x1F)
            l.kind = .modifier
            return l
        case 0x4000...0x4FFF:
            var l = basic(k & 0xFF)
            l.sub = "L\((k >> 8) & 0xF)"
            l.kind = .layer
            return l
        case 0x5000...0x51FF:
            return Legend(main: "L\((k >> 5) & 0xF)", sub: modString(k & 0x1F), kind: .layer)
        case 0x5200...0x521F: return Legend(main: "L\(k & 0x1F)", sub: "go to", kind: .layer)
        case 0x5220...0x523F: return Legend(main: "L\(k & 0x1F)", sub: "hold", kind: .layer)
        case 0x5240...0x525F: return Legend(main: "L\(k & 0x1F)", sub: "default", kind: .layer)
        case 0x5260...0x527F: return Legend(main: "L\(k & 0x1F)", sub: "toggle", kind: .layer)
        case 0x5280...0x529F: return Legend(main: "L\(k & 0x1F)", sub: "one-shot", kind: .layer)
        case 0x52A0...0x52BF: return Legend(main: modString(k & 0x1F), sub: "one-shot", kind: .modifier)
        case 0x52C0...0x52DF: return Legend(main: "L\(k & 0x1F)", sub: "tap-toggle", kind: .layer)
        case 0x5700...0x57FF: return Legend(main: "TD\(k & 0xFF)", sub: "tap dance")
        case 0x7700...0x777F: return Legend(main: "M\(k & 0x7F)", sub: "macro")
        case 0x7C00: return Legend(main: "Boot", sub: "flash mode")
        case 0x7C16: return Legend(main: "Esc", sub: "` ~")
        default: return Legend(main: String(format: "%04X", k))
        }
    }

    private static func modString(_ mods: Int) -> String {
        var s = ""
        if mods & 0x1 != 0 { s += "⌃" }
        if mods & 0x4 != 0 { s += "⌥" }
        if mods & 0x2 != 0 { s += "⇧" }
        if mods & 0x8 != 0 { s += "⌘" }
        return s
    }

    private static let shifted: [Int: String] = [
        0x1E: "!", 0x1F: "@", 0x20: "#", 0x21: "$", 0x22: "%", 0x23: "^", 0x24: "&", 0x25: "*",
        0x26: "(", 0x27: ")", 0x2D: "_", 0x2E: "+", 0x2F: "{", 0x30: "}", 0x31: "|", 0x33: ":",
        0x34: "\"", 0x35: "~", 0x36: "<", 0x37: ">", 0x38: "?",
    ]

    private static let named: [Int: (String, String?)] = [
        0x28: ("⏎", nil), 0x29: ("Esc", nil), 0x2A: ("⌫", nil), 0x2B: ("Tab", nil), 0x2C: ("Space", nil),
        0x2D: ("-", nil), 0x2E: ("=", nil), 0x2F: ("[", nil), 0x30: ("]", nil), 0x31: ("\\", nil),
        0x32: ("#", nil), 0x33: (";", nil), 0x34: ("'", nil), 0x35: ("`", nil), 0x36: (",", nil),
        0x37: (".", nil), 0x38: ("/", nil), 0x39: ("Caps", nil),
        0x46: ("PrtSc", nil), 0x47: ("ScrLk", nil), 0x48: ("Pause", nil), 0x49: ("Ins", nil),
        0x4A: ("Home", nil), 0x4B: ("PgUp", nil), 0x4C: ("⌦", nil), 0x4D: ("End", nil), 0x4E: ("PgDn", nil),
        0x4F: ("→", nil), 0x50: ("←", nil), 0x51: ("↓", nil), 0x52: ("↑", nil),
        0x53: ("Num", "lock"), 0x54: ("/", "pad"), 0x55: ("*", "pad"), 0x56: ("-", "pad"),
        0x57: ("+", "pad"), 0x58: ("⏎", "pad"), 0x62: ("0", "pad"), 0x63: (".", "pad"),
        0x64: ("\\", nil), 0x65: ("Menu", nil), 0x67: ("=", "pad"),
        0xA5: ("Power", nil), 0xA6: ("Sleep", nil), 0xA7: ("Wake", nil),
        0xA8: ("Mute", "on / off"), 0xA9: ("Vol+", nil), 0xAA: ("Vol−", nil),
        0xAB: ("Next", "track"), 0xAC: ("Prev", "track"), 0xAD: ("Stop", "media"), 0xAE: ("Play", "pause"),
        0xAF: ("Media", nil), 0xB0: ("Eject", nil), 0xB1: ("Mail", nil), 0xB2: ("Calc", nil),
        0xB3: ("Files", nil), 0xB4: ("Search", "web"), 0xB5: ("Home", "web"), 0xB6: ("Back", "web"),
        0xB7: ("Fwd", "web"), 0xB8: ("Stop", "web"), 0xB9: ("Reload", "web"), 0xBA: ("Favs", "web"),
        0xBB: ("FFwd", nil), 0xBC: ("Rew", nil), 0xBD: ("Bri+", nil), 0xBE: ("Bri−", nil),
        0xC1: ("Mission", "control"), 0xC2: ("Launch", "pad"),
        0xCD: ("↑", "mouse"), 0xCE: ("↓", "mouse"), 0xCF: ("←", "mouse"), 0xD0: ("→", "mouse"),
        0xD9: ("↑", "scroll"), 0xDA: ("↓", "scroll"), 0xDB: ("←", "scroll"), 0xDC: ("→", "scroll"),
    ]

    private static func basic(_ k: Int) -> Legend {
        switch k {
        case 0x04...0x1D:
            let upper = String(UnicodeScalar(UInt8(65 + k - 0x04)))
            return Legend(main: upper.lowercased(), shifted: upper)
        case 0x1E...0x26: return Legend(main: String(k - 0x1D), shifted: shifted[k])
        case 0x27: return Legend(main: "0", shifted: shifted[k])
        case 0x3A...0x45: return Legend(main: "F\(k - 0x39)")
        case 0x59...0x61: return Legend(main: String(k - 0x58), sub: "pad")
        case 0x68...0x73: return Legend(main: "F\(k - 0x68 + 13)")
        case 0xD1...0xD8: return Legend(main: "Btn\(k - 0xD0)", sub: "mouse")
        case 0xE0, 0xE4: return Legend(main: "⌃", sub: k == 0xE4 ? "right" : nil, kind: .modifier)
        case 0xE1, 0xE5: return Legend(main: "⇧", sub: k == 0xE5 ? "right" : nil, kind: .modifier)
        case 0xE2, 0xE6: return Legend(main: "⌥", sub: k == 0xE6 ? "right" : nil, kind: .modifier)
        case 0xE3, 0xE7: return Legend(main: "⌘", sub: k == 0xE7 ? "right" : nil, kind: .modifier)
        default:
            if let n = named[k] { return Legend(main: n.0, sub: n.1, shifted: shifted[k]) }
            return Legend(main: String(format: "%02X", k))
        }
    }
}
