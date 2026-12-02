#if SNOWFALL_DEV
import AppKit

/// Development-only test rig (not in release builds), active when SNOWFALL_TEST=<output folder>.
/// Opens a test window, drags and shakes it on a script, changes settings mid-run, calls the
/// plow, and writes snapshots of the snow layer composited over stand-ins for the windows.
final class DebugHarness {
    private let outDir: String
    private let window: NSWindow
    private var t: Double = 0
    private let origin: NSPoint
    private var shots: [(Double, String)] = [
        (9, "01-background-and-settled"), (13.2, "02-gentle-drag"),
        (14.75, "03-shake"), (15.0, "04-shake"), (15.4, "05-shake"), (16.0, "06-shake"),
        (17.3, "07-after-shake"), (21.0, "08-over-apps-17pct"), (24.0, "09-plow"), (31, "10-end"),
    ]
    private(set) var finished = false
    private var plowCalled = false
    private let meltTest = ProcessInfo.processInfo.environment["SNOWFALL_MELT_TEST"] != nil
    private let playTest = ProcessInfo.processInfo.environment["SNOWFALL_PLAY_TEST"] != nil
    private var phase = 0
    private var segStart: Double = 0
    private var from = (Float(0), Float(0))
    private var cursor = (Float(-100), Float(-100))
    private var meltStarted = false

    init?() {
        guard let dir = ProcessInfo.processInfo.environment["SNOWFALL_TEST"] else { return nil }
        outDir = dir
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let screen = NSScreen.screens[0].frame
        origin = NSPoint(x: screen.minX + 260, y: screen.maxY - 420)
        window = NSWindow(contentRect: NSRect(x: origin.x, y: origin.y, width: 560, height: 260),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Snowfall test window"
        window.isReleasedWhenClosed = false
        let label = NSTextField(labelWithString: "Snowfall test: this window moves by itself for ~30 s")
        label.frame = NSRect(x: 20, y: 110, width: 520, height: 24)
        window.contentView?.addSubview(label)
        window.orderFrontRegardless()
        if playTest {
            shots = [(2.8, "p1-swipe"), (3.9, "p2-ball-on-window"), (6.0, "p3-rolling"), (11.4, "p4-carrying"),
                     (12.6, "p5-snowman"), (15.9, "p6-third-ball-breaks"), (17.45, "p7-drop"), (17.9, "p8-break"),
                     (22.0, "p9-plow"), (22.8, "p9b-plow"), (23.6, "p9c-plow"), (24.4, "p9d-plow"), (25.6, "p9e-plow")]
        }
        if meltTest {
            shots = [(6.9, "m0-before"), (8.0, "m1-1s"), (9.5, "m2-2.5s"), (11.0, "m3-4s"), (12.4, "m4-done")]
        }
    }

    /// Scripted settings for the run (does not touch the saved settings).
    func adjust(_ p: SnowParams) -> SnowParams {
        var q = p
        q.intensity = 140
        q.wind = 0.1
        q.fallSpeed = 1.2
        q.shake = 0.5
        q.frontAmount = t >= 18 ? 0.17 : 0
        if meltTest { q.frontAmount = 0.17; q.snowing = t < 7 }
        if playTest { q.intensity = 25; q.frontAmount = 0; q.plow = true; q.groundOnTop = true; q.settle = true }
        return q
    }

    func tick(dt: Double, sim: Simulation, tracker: WindowTracker, renderer: Renderer, p: SnowParams, screen: CGRect) {
        if finished { return }
        t += dt
        if playTest {
            runPlay(sim: sim, tracker: tracker, screen: screen)
            if let next = shots.first, t >= next.0 {
                shots.removeFirst()
                save(name: next.1, sim: sim, wins: tracker.windows, renderer: renderer, p: p, screen: screen)
            }
            if shots.isEmpty {
                finished = true
                window.orderOut(nil)
                let desc = sim.balls.map { "\($0.state)(r=\(Int($0.r)) x=\(Int($0.x)))" }.joined(separator: " ")
                try? "balls: \(desc)\n".write(toFile: outDir + "/stats.txt", atomically: true, encoding: .utf8)
            }
            return
        }
        if meltTest {
            if t >= 7 && !meltStarted { meltStarted = true; sim.startMelt(fadeAir: true) }
            if t >= 2 && !plowCalled { plowCalled = true; sim.callPlow() }
            if let next = shots.first, t >= next.0 {
                shots.removeFirst()
                save(name: next.1, sim: sim, wins: tracker.windows, renderer: renderer, p: p, screen: screen)
            }
            if shots.isEmpty {
                finished = true
                window.orderOut(nil)
                var g: Float = 0
                if let gr = sim.grounds.first { for i in 0..<gr.n { g = max(g, gr.h[i]) } }
                let pileMax = sim.piles.values.map { $0.maxH }.max() ?? 0
                let log = "particles=\(sim.ps.count) drops=\(sim.drops.count) pileMax=\(pileMax) groundMax=\(g) melting=\(sim.melting) plow=\(sim.plowActive) active=\(sim.isActive)\n"
                try? log.write(toFile: outDir + "/stats.txt", atomically: true, encoding: .utf8)
            }
            return
        }
        var x = origin.x
        if t >= 11 && t < 14 {
            let k = (t - 11) / 3
            x += 220 * (k * k * (3 - 2 * k))                   // smooth, gentle drag
        } else if t >= 14 {
            x += 220
            if t >= 14.5 && t < 16.5 {
                x += 130 * sin((t - 14.5) * 2 * .pi * 4)        // hard shake, 4 Hz
            }
        }
        window.setFrameOrigin(NSPoint(x: x, y: origin.y))
        if t >= 22 && !plowCalled { plowCalled = true; sim.callPlow() }

        if let next = shots.first, t >= next.0 {
            shots.removeFirst()
            save(name: next.1, sim: sim, wins: tracker.windows, renderer: renderer, p: p, screen: screen)
        }
        if shots.isEmpty {
            finished = true
            window.orderOut(nil)
            let pileInfo = sim.piles.values.map { String(format: "%.0f", $0.total) }.joined(separator: ",")
            var g: Float = 0
            if let gr = sim.grounds.first { for i in 0..<gr.n { g += gr.h[i] }; g /= Float(gr.n) }
            let log = "particles=\(sim.ps.count) piles=[\(pileInfo)] groundMean=\(g)\n"
            try? log.write(toFile: outDir + "/stats.txt", atomically: true, encoding: .utf8)
        }
    }

    /// Moves the "mouse" along a scripted path through the play features.
    private func runPlay(sim: Simulation, tracker: WindowTracker, screen: CGRect) {
        let now = CACurrentMediaTime()
        let bottom = Float(screen.maxY)
        let me = tracker.windows.first { $0.id == UInt32(window.windowNumber) }
        func lerp(_ a: (Float, Float), _ b: (Float, Float), _ k: Double) -> (Float, Float) {
            let u = Float(min(1, max(0, k)))
            return (a.0 + (b.0 - a.0) * u, a.1 + (b.1 - a.1) * u)
        }
        func move(_ p: (Float, Float)) { cursor = p; sim.pointerMoved(x: p.0, y: p.1, now: now) }
        func down(_ p: (Float, Float)) { cursor = p; sim.pointerBegan(x: p.0, y: p.1, now: now) }
        func up() { sim.pointerEnded(x: cursor.0, y: cursor.1, now: now) }
        func stackTop() -> SnowBall? {
            // the snowman being built on the snowbank (not the ball on the window)
            guard let base = sim.balls.first(where: { $0.state == .resting && $0.onWindow == 0 }) else { return nil }
            return sim.balls.filter { ($0.state == .resting || $0.state == .stacked) && abs($0.x - base.x) < 2 }.min { $0.y < $1.y }
        }
        func held() -> SnowBall? { sim.balls.first { $0.state == .held } }

        switch phase {
        case 0 where t >= 2.0:                       // 1. swipe along the snow on the test window
            guard let w = me else { return }
            from = (w.minX + 40, w.minY - 4); down(from); segStart = t; phase = 1
        case 1:
            guard let w = me else { return }
            move(lerp(from, (w.minX + 420, w.minY - 4), (t - segStart) / 1.5))
            if t - segStart >= 1.5 { up(); phase = 2 }
        case 2 where t >= 4.5:                       // 2. roll a big ball along the snowbank
            from = (150, bottom - 6); down(from); segStart = t; phase = 3
        case 3:
            move(lerp(from, (620, bottom - 6), (t - segStart) / 3.5))
            if t - segStart >= 3.5 { up(); phase = 4 }
        case 4 where t >= 9.0:                       // 3. a smaller ball ...
            from = (900, bottom - 6); down(from); segStart = t; phase = 5
        case 5:
            move(lerp(from, (1080, bottom - 6), (t - segStart) / 1.4))
            if t - segStart >= 1.4 { from = cursor; segStart = t; phase = 6 }
        case 6:                                      // ... carried over the big one
            guard let top = stackTop(), let h = held() else { return }
            let target = (top.x, top.y - top.r - h.r - 30)
            move(lerp(from, target, (t - segStart) / 1.4))
            if t - segStart >= 1.4 { from = cursor; segStart = t; phase = 7 }
        case 7:
            guard let top = stackTop(), let h = held() else { return }
            move(lerp(from, (top.x, top.y - top.r - h.r * 0.9), (t - segStart) / 0.5))
            if t - segStart >= 0.6 { up(); phase = 8 }
        case 8 where t >= 13.0:                      // 4. a third, smaller ball for the head
            from = (1250, bottom - 6); down(from); segStart = t; phase = 9
        case 9:
            move(lerp(from, (1330, bottom - 6), (t - segStart) / 0.9))
            if t - segStart >= 0.9 { from = cursor; segStart = t; phase = 10 }
        case 10:
            guard let top = stackTop(), let h = held() else { return }
            move(lerp(from, (top.x, top.y - top.r - h.r - 30), (t - segStart) / 1.4))
            if t - segStart >= 1.4 { from = cursor; segStart = t; phase = 11 }
        case 11:
            guard let top = stackTop(), let h = held() else { return }
            move(lerp(from, (top.x, top.y - top.r - h.r - 12), (t - segStart) / 0.5))
            if t - segStart >= 0.6 { up(); phase = 12 }
        case 12 where t >= 16.6:                     // 5. pick up the ball on the window, lift it, let go
            guard let b = sim.balls.first(where: { $0.state == .resting && $0.onWindow != 0 }) else { phase = 14; return }
            from = (b.x, b.y); down(from); segStart = t; phase = 13
        case 13:
            move(lerp(from, (from.0 + 60, from.1 - 120), (t - segStart) / 0.6))
            if t - segStart >= 0.65 { up(); phase = 14 }
        case 14 where t >= 19.0:                     // 6. the plow knocks the snowman over
            sim.callPlow(); phase = 15
        default:
            break
        }
    }

    private func save(name: String, sim: Simulation, wins: [WinState], renderer: Renderer, p: SnowParams, screen: CGRect) {
        if playTest {
            let desc = sim.balls.map { "\($0.state)#\($0.id)(x=\(Int($0.x)) y=\(Int($0.y)) r=\(Int($0.r)) below=\($0.below) win=\($0.onWindow))" }.joined(separator: " ")
            let line = "t=\(String(format: "%.2f", t)) \(name) phase=\(phase) cursor=(\(Int(cursor.0)),\(Int(cursor.1))) \(desc)\n"
            if let h = FileHandle(forWritingAtPath: outDir + "/balls.log") { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
            else { try? line.write(toFile: outDir + "/balls.log", atomically: true, encoding: .utf8) }
        }
        guard let snow = renderer.snapshot(sim: sim, p: p, rect: screen) else { return }
        let W = Int(screen.width), H = Int(screen.height)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let grad = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.12, green: 0.16, blue: 0.40, alpha: 1),
                                                        CGColor(srgbRed: 0.35, green: 0.42, blue: 0.78, alpha: 1)] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])
        let body = CGColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 1)
        let bar = CGColor(srgbRed: 0.24, green: 0.24, blue: 0.27, alpha: 1)
        for w in wins.reversed() {
            let r = CGRect(x: CGFloat(w.minX) - screen.minX, y: CGFloat(H) - (CGFloat(w.maxY) - screen.minY),
                           width: CGFloat(w.maxX - w.minX), height: CGFloat(w.maxY - w.minY))
            let path = CGPath(roundedRect: r, cornerWidth: 10, cornerHeight: 10, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(body)
            ctx.fillPath()
            ctx.saveGState()
            ctx.addPath(path); ctx.clip()
            ctx.setFillColor(bar)
            ctx.fill(CGRect(x: r.minX, y: r.maxY - 28, width: r.width, height: 28))
            ctx.restoreGState()
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(srgbRed: 0.3, green: 0.3, blue: 0.35, alpha: 1))
            ctx.setLineWidth(1)
            ctx.strokePath()
        }
        ctx.draw(snow, in: CGRect(x: 0, y: 0, width: W, height: H))
        if playTest && cursor.0 > 0 {
            let cx = CGFloat(cursor.0) - screen.minX, cy = CGFloat(H) - (CGFloat(cursor.1) - screen.minY)
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.3, blue: 0.3, alpha: 1))
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: cx - 6, y: cy - 6, width: 12, height: 12))
        }
        if let img = ctx.makeImage() { Art.writePNG(img, to: "\(outDir)/\(name).png") }
    }
}
#endif
