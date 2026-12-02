import CoreGraphics
import Foundation
import QuartzCore
import simd

/// One on-screen app window, in global "Quartz" coordinates (origin top-left of the
/// primary display, y grows downward).
struct WinState {
    var id: UInt32
    var minX: Float, minY: Float, maxX: Float, maxY: Float
    var vel = SIMD2<Float>(0, 0)       // pt/s, measured over ~80 ms
    var prevVel = SIMD2<Float>(0, 0)   // velocity ~80 ms earlier: the snow's momentum
    var acc = SIMD2<Float>(0, 0)       // pt/s²
    var dx: Float = 0, dy: Float = 0   // movement since the previous sample
    var age = 0
    var resized = false
    var width: Float { maxX - minX }
}

private struct RawWin {
    var id: UInt32
    var rect: CGRect
}

private final class WinTrack {
    var pts: [(t: Double, x: Float, y: Float)] = []
    var vels: [(t: Double, v: SIMD2<Float>)] = []
    var age = 0
    var w: Float = 0
    var h: Float = 0
}

/// Asks the window server where every normal app window is. The query runs on a background
/// thread so the animation never waits on it; results are picked up on the next frame.
/// Window bounds are readable without any special permission.
final class WindowTracker {
    private(set) var windows: [WinState] = []   // front-most first
    private(set) var anyMotion = false           // the last sample showed movement or a change
    private(set) var pollDt: Float = 1.0 / 60
    private var tracks: [UInt32: WinTrack] = [:]
    private var lastSampleTime: Double = 0
    private let span = 0.08

    private let queue = DispatchQueue(label: "snowfall.windowlist", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: (Double, [RawWin])?
    private var inFlight = false

    /// Forgets all windows (used while Snowfall sleeps with no snow on screen).
    func reset() {
        _ = update()
        tracks = [:]
        windows = []
        lastSampleTime = 0
    }

    /// Starts a background query unless one is already running.
    func requestPoll() {
        if inFlight { return }
        inFlight = true
        queue.async { [weak self] in
            let raw = WindowTracker.fetch()
            let t = CACurrentMediaTime()
            guard let self else { return }
            self.lock.lock()
            self.pending = (t, raw)
            self.lock.unlock()
        }
    }

    /// Picks up a finished query. Returns true when `windows` holds a new sample.
    func update() -> Bool {
        lock.lock()
        let p = pending
        pending = nil
        lock.unlock()
        guard let (t, raw) = p else {
            anyMotion = false
            return false
        }
        inFlight = false
        ingest(raw, now: t)
        return true
    }

    // MARK: - Window server query (background thread)

    private static let kLayer = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
    private static let kAlpha = Unmanaged.passUnretained(kCGWindowAlpha).toOpaque()
    private static let kNumber = Unmanaged.passUnretained(kCGWindowNumber).toOpaque()
    private static let kBounds = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()

    /// Reads the window list straight from Core Foundation, skipping the costly conversion to Swift dictionaries.
    private static func fetch() -> [RawWin] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) else { return [] }
        let n = CFArrayGetCount(list)
        var out: [RawWin] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            guard let rawDict = CFArrayGetValueAtIndex(list, i) else { continue }
            let d = Unmanaged<CFDictionary>.fromOpaque(rawDict).takeUnretainedValue()
            guard number(d, kLayer) == 0 else { continue }
            if let a = double(d, kAlpha), a < 0.05 { continue }
            guard let num = number(d, kNumber),
                  let bv = CFDictionaryGetValue(d, kBounds) else { continue }
            let bd = Unmanaged<CFDictionary>.fromOpaque(bv).takeUnretainedValue()
            guard let r = CGRect(dictionaryRepresentation: bd), r.width >= 60, r.height >= 40 else { continue }
            out.append(RawWin(id: UInt32(truncatingIfNeeded: num), rect: r))
        }
        return out
    }

    private static func number(_ d: CFDictionary, _ key: UnsafeRawPointer) -> Int? {
        guard let v = CFDictionaryGetValue(d, key) else { return nil }
        var out: Int64 = 0
        return CFNumberGetValue(Unmanaged<CFNumber>.fromOpaque(v).takeUnretainedValue(), .sInt64Type, &out) ? Int(out) : nil
    }

    private static func double(_ d: CFDictionary, _ key: UnsafeRawPointer) -> Double? {
        guard let v = CFDictionaryGetValue(d, key) else { return nil }
        var out: Double = 0
        return CFNumberGetValue(Unmanaged<CFNumber>.fromOpaque(v).takeUnretainedValue(), .float64Type, &out) ? out : nil
    }

    // MARK: - Velocity & acceleration (main thread)

    private func ingest(_ raw: [RawWin], now: Double) {
        pollDt = lastSampleTime == 0 ? 1.0 / 60 : Float(min(0.5, max(1.0 / 240, now - lastSampleTime)))
        lastSampleTime = now
        var out: [WinState] = []
        out.reserveCapacity(raw.count)
        var next: [UInt32: WinTrack] = [:]
        next.reserveCapacity(raw.count)
        var motion = false

        for rw in raw {
            let r = rw.rect
            var s = WinState(id: rw.id, minX: Float(r.minX), minY: Float(r.minY), maxX: Float(r.maxX), maxY: Float(r.maxY))
            let tr = tracks[rw.id] ?? WinTrack()
            let wv = Float(r.width), hv = Float(r.height)

            if let last = tr.pts.last {
                s.dx = s.minX - last.x
                s.dy = s.minY - last.y
                let resized = abs(wv - tr.w) > 0.5 || abs(hv - tr.h) > 0.5
                s.resized = resized
                let teleport = s.dx * s.dx + s.dy * s.dy > 250 * 250
                if s.dx != 0 || s.dy != 0 || resized { motion = true }
                if resized || teleport {
                    tr.pts.removeAll(keepingCapacity: true)
                    tr.vels.removeAll(keepingCapacity: true)
                }
            } else {
                motion = true
            }
            tr.w = wv
            tr.h = hv
            tr.age += 1
            s.age = tr.age

            tr.pts.append((now, s.minX, s.minY))
            if tr.pts.count > 12 { tr.pts.removeFirst(tr.pts.count - 12) }
            let v = Self.velocity(tr.pts, span: span)
            tr.vels.append((now, v))
            if tr.vels.count > 12 { tr.vels.removeFirst(tr.vels.count - 12) }
            let (a, vPrev) = Self.accel(tr.vels, span: span)
            s.vel = v
            s.acc = a
            s.prevVel = vPrev

            out.append(s)
            next[rw.id] = tr
        }
        if next.count != tracks.count { motion = true }
        if !motion {
            // Same windows; did the stacking order change (a click bringing one forward)?
            if out.count != windows.count { motion = true }
            else { for i in 0..<out.count where out[i].id != windows[i].id { motion = true; break } }
        }
        tracks = next
        windows = out
        anyMotion = motion
    }

    private static func velocity(_ p: [(t: Double, x: Float, y: Float)], span: Double) -> SIMD2<Float> {
        guard p.count >= 2, let last = p.last else { return .zero }
        var k = 0
        for i in stride(from: p.count - 2, through: 0, by: -1) {
            k = i
            if last.t - p[i].t >= span { break }
        }
        let dt = Float(last.t - p[k].t)
        if dt <= 0.0001 { return .zero }
        return SIMD2<Float>(last.x - p[k].x, last.y - p[k].y) / dt
    }

    private static func accel(_ v: [(t: Double, v: SIMD2<Float>)], span: Double) -> (SIMD2<Float>, SIMD2<Float>) {
        guard v.count >= 2, let last = v.last else { return (.zero, v.last?.v ?? .zero) }
        var k = 0
        for i in stride(from: v.count - 2, through: 0, by: -1) {
            k = i
            if last.t - v[i].t >= span { break }
        }
        let dt = Float(last.t - v[k].t)
        if dt <= 0.0001 { return (.zero, v[k].v) }
        return ((last.v - v[k].v) / dt, v[k].v)
    }
}
