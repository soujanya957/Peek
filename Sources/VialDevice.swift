import Foundation
import IOKit.hid

/// Raw-HID link to the W-CORNE dongle (VIA/Vial protocol, 32-byte reports).
/// One request is in flight at a time; replies are matched in order.
@MainActor
final class VialDevice {
    static let vendorID = 0x55D4
    static let productID = 0x0461
    static let reportSize = 32

    var onConnect: (() -> Void)?
    var onDisconnect: (() -> Void)?
    var isConnected: Bool { device != nil }

    private struct Request {
        let bytes: [UInt8]
        let echo: Int
        let done: ([UInt8]?) -> Void
    }

    private let manager: IOHIDManager
    private var device: IOHIDDevice?
    private let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var queue: [Request] = []
    private var inFlight: Request?
    private var timeout: Timer?

    init() {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey: Self.vendorID,
            kIOHIDProductIDKey: Self.productID,
            kIOHIDPrimaryUsagePageKey: 0xFF60,
            kIOHIDPrimaryUsageKey: 0x61,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, dev in
            let me = Unmanaged<VialDevice>.fromOpaque(ctx!).takeUnretainedValue()
            MainActor.assumeIsolated { me.attached(dev) }
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, dev in
            let me = Unmanaged<VialDevice>.fromOpaque(ctx!).takeUnretainedValue()
            MainActor.assumeIsolated { me.removed(dev) }
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func attached(_ dev: IOHIDDevice) {
        guard device == nil else { return }
        device = dev
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(dev, inputBuffer, 64, { ctx, _, _, _, _, report, length in
            let me = Unmanaged<VialDevice>.fromOpaque(ctx!).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            MainActor.assumeIsolated { me.received(bytes) }
        }, ctx)
        onConnect?()
    }

    private func removed(_ dev: IOHIDDevice) {
        guard dev == device else { return }
        device = nil
        flush()
        onDisconnect?()
    }

    /// Drop everything pending (each caller gets nil).
    func flush() {
        timeout?.invalidate()
        let pending = (inFlight.map { [$0] } ?? []) + queue
        inFlight = nil
        queue = []
        pending.forEach { $0.done(nil) }
    }

    /// Send a command and await its reply. `echo` = number of leading bytes the
    /// reply must repeat (VIA commands echo their header; Vial 0xFE ones don't).
    func ask(_ bytes: [UInt8], echo: Int = 0) async -> [UInt8]? {
        await withCheckedContinuation { cont in
            queue.append(Request(bytes: bytes, echo: echo) { cont.resume(returning: $0) })
            pump()
        }
    }

    private func pump() {
        guard inFlight == nil, !queue.isEmpty else { return }
        guard let dev = device else { flush(); return }
        let req = queue.removeFirst()
        inFlight = req
        let msg = req.bytes + [UInt8](repeating: 0, count: Self.reportSize - req.bytes.count)
        let result = IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, msg, msg.count)
        if result != kIOReturnSuccess { finish(nil); return }
        let t = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil) }
        }
        RunLoop.main.add(t, forMode: .common)
        timeout = t
    }

    private func received(_ bytes: [UInt8]) {
        guard let req = inFlight else { return }  // unsolicited (e.g. another app's reply)
        if req.echo > 0, Array(bytes.prefix(req.echo)) != Array(req.bytes.prefix(req.echo)) { return }
        finish(bytes)
    }

    private func finish(_ reply: [UInt8]?) {
        timeout?.invalidate()
        timeout = nil
        let req = inFlight
        inFlight = nil
        req?.done(reply)
        pump()
    }
}
