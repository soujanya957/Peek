// Keymap backup / restore for the W-CORNE dongle over the VIA protocol.
//   keymap dump  <file.json>   save every layer to a file
//   keymap write <file.json>   write a saved keymap to the keyboard (only keys that differ)
// Quit Peek and Vial first: they share the same HID channel.
import Foundation
import IOKit.hid

let rows = 4, cols = 12

let args = CommandLine.arguments
guard args.count == 3, ["dump", "write"].contains(args[1]) else {
    print("usage: keymap dump|write <file.json>")
    exit(2)
}

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [
    kIOHIDVendorIDKey: 0x55D4, kIOHIDProductIDKey: 0x0461,
    kIOHIDPrimaryUsagePageKey: 0xFF60, kIOHIDPrimaryUsageKey: 0x61,
] as CFDictionary)
IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
guard let dev = (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>)?.first else {
    print("W-CORNE dongle not found")
    exit(1)
}

nonisolated(unsafe) var inbox: [[UInt8]] = []
let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
IOHIDDeviceRegisterInputReportCallback(dev, buf, 64, { _, _, _, _, _, rep, len in
    inbox.append(Array(UnsafeBufferPointer(start: rep, count: len)))
}, nil)

/// Sends a command and waits for the reply that echoes its first `echo` bytes.
func ask(_ bytes: [UInt8], echo: Int) -> [UInt8] {
    for _ in 0..<3 {
        let msg = bytes + [UInt8](repeating: 0, count: 32 - bytes.count)
        inbox = []
        guard IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, msg, 32) == kIOReturnSuccess else { continue }
        let end = Date().addingTimeInterval(1)
        while Date() < end {
            CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 0.005, true)
            if let r = inbox.first(where: { Array($0.prefix(echo)) == Array(bytes.prefix(echo)) }) { return r }
        }
    }
    print("keyboard did not answer")
    exit(1)
}

func readKeymap() -> [[[Int]]] {
    let layers = Int(ask([0x11], echo: 1)[1])
    let total = layers * rows * cols * 2
    var raw: [UInt8] = []
    while raw.count < total {
        let n = min(28, total - raw.count), off = raw.count
        raw += ask([0x12, UInt8(off >> 8), UInt8(off & 0xFF), UInt8(n)], echo: 4)[4..<(4 + n)]
    }
    return (0..<layers).map { l in
        (0..<rows).map { r in
            (0..<cols).map { c in
                let i = ((l * rows + r) * cols + c) * 2
                return Int(raw[i]) << 8 | Int(raw[i + 1])
            }
        }
    }
}

let url = URL(fileURLWithPath: args[2])
let current = readKeymap()

if args[1] == "dump" {
    // One matrix row per line, hex strings, so the file is easy to read and diff.
    var out = "{\"layers\": [\n"
    out += current.map { layer in
        "  [\n" + layer.map { row in
            "    [" + row.map { String(format: "\"%04X\"", $0) }.joined(separator: ", ") + "]"
        }.joined(separator: ",\n") + "\n  ]"
    }.joined(separator: ",\n")
    out += "\n]}\n"
    try! out.write(to: url, atomically: true, encoding: .utf8)
    print("saved \(current.count) layers to \(url.path)")
} else {
    guard let obj = try? JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
          let wanted = (obj["layers"] as? [[[String]]])?.map({ $0.map { $0.map { Int($0, radix: 16) ?? -1 } } }),
          wanted.count <= current.count,
          wanted.allSatisfy({ $0.count == rows && $0.allSatisfy { $0.count == cols && !$0.contains(-1) } })
    else {
        print("file is not a valid keymap for this keyboard")
        exit(1)
    }
    var changed = 0
    for l in wanted.indices {
        for r in 0..<rows {
            for c in 0..<cols where wanted[l][r][c] != current[l][r][c] {
                let kc = wanted[l][r][c]
                _ = ask([0x05, UInt8(l), UInt8(r), UInt8(c), UInt8(kc >> 8), UInt8(kc & 0xFF)], echo: 4)
                changed += 1
            }
        }
    }
    let after = readKeymap()
    let ok = wanted.indices.allSatisfy { after[$0] == wanted[$0] }
    print("wrote \(changed) keys; read-back \(ok ? "matches" : "DOES NOT MATCH")")
    exit(ok ? 0 : 1)
}
