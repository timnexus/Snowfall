import Foundation
import CoreGraphics
import simd

struct FastRNG {
    var s: UInt64
    init(seed: UInt64) { s = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    @inline(__always) mutating func next() -> UInt64 {
        s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s
    }
    /// 0 ..< 1
    @inline(__always) mutating func f() -> Float { Float(next() >> 40) * (1.0 / 16777216.0) }
    @inline(__always) mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * f() }
}

/// Fast sine (max error about 0.001), plenty for flutter and gusts.
@inline(__always) func fastSin(_ x: Float) -> Float {
    var t = x * 0.159154943
    t -= (t + 0.5).rounded(.down)
    let y = 8 * t - 16 * t * abs(t)
    return y * (0.775 + 0.225 * abs(y))
}

enum Kind {
    static let flake: UInt8 = 0    // drifting snowflake
    static let clump: UInt8 = 1    // heavy clump: shaken off, spilled or sprayed by the plow
    static let powder: UInt8 = 2   // short-lived puff when a clump lands
}

struct Particle {
    var x: Float, y: Float, vx: Float, vy: Float
    var r: Float
    var alpha: Float
    var term: Float       // flake: terminal fall speed; clump: air-drag coefficient; powder: lifetime
    var sway: Float
    var phase: Float
    var freq: Float
    var vol: Float        // pt² of snow added where it lands
    var depth: Float      // 0 far ... 1 near
    var life: Float       // clump: time before it may land on a window; powder: time left
    var kind: UInt8
    var front: Bool       // drawn in front of app windows
    var settles: Bool     // can land on top of windows (it is at the windows' depth)
    var screen: UInt8
}

/// Particle pool: plain memory, no copy-on-write or reference counting in the hot loops.
/// Starts small and doubles only when a heavier snowfall needs it; shrinks back when empty.
final class ParticleStore {
    let maxCapacity: Int
    private let minCapacity = 1024
    private(set) var capacity: Int
    private(set) var p: UnsafeMutablePointer<Particle>
    private(set) var count = 0

    init(maxCapacity: Int) {
        self.maxCapacity = maxCapacity
        capacity = minCapacity
        p = .allocate(capacity: minCapacity)
    }
    deinit { p.deallocate() }

    var room: Int { maxCapacity - count }

    @inline(__always) func append(_ q: Particle) {
        if count == capacity && !grow(to: capacity * 2) { return }
        (p + count).initialize(to: q)
        count += 1
    }

    /// Appends only if no reallocation is needed (safe while a loop holds `p`).
    @inline(__always) func appendInPlace(_ q: Particle) {
        guard count < capacity else { return }
        (p + count).initialize(to: q)
        count += 1
    }

    /// Makes sure `n` more particles fit without reallocating.
    func reserve(_ n: Int) {
        if count + n > capacity { _ = grow(to: max(capacity * 2, count + n)) }
    }

    @discardableResult
    private func grow(to wanted: Int) -> Bool {
        let nc = min(maxCapacity, wanted)
        guard nc > capacity else { return false }
        let np = UnsafeMutablePointer<Particle>.allocate(capacity: nc)
        np.moveInitialize(from: p, count: count)
        p.deallocate()
        p = np
        capacity = nc
        return true
    }

    /// Gives memory back once the sky is empty.
    func compact() {
        guard count == 0, capacity > minCapacity else { return }
        p.deallocate()
        p = .allocate(capacity: minCapacity)
        capacity = minCapacity
    }

    @inline(__always) func remove(at i: Int) {
        count -= 1
        if i != count { p[i] = p[count] }
    }

    func removeAll() { count = 0 }

    func removeAll(where pred: (Particle) -> Bool) {
        var i = 0
        while i < count {
            if pred(p[i]) { remove(at: i) } else { i += 1 }
        }
    }
}

/// A drop of melt water running off a window corner.
struct Drop {
    var x: Float, y: Float, vy: Float
    var life: Float
    var floor: Float
}

struct Puff {
    var x: Float, y: Float, vx: Float, vy: Float
    var life: Float, maxLife: Float, r0: Float
}

/// Snow resting on top of one app window: a height map along its top edge.
final class Pile {
    private(set) var h: UnsafeMutablePointer<Float>
    private(set) var base: UnsafeMutablePointer<Float>   // how far the surface dips at the rounded corners
    private(set) var n: Int
    private(set) var colW: Float = 2
    private(set) var invColW: Float = 0.5
    private(set) var width: Float = 0
    var minX: Float, minY: Float
    var spillL: Float = 0, spillR: Float = 0
    var seen = true
    var restless = 30
    var maxH: Float = 0
    var meltRate: Float = 0       // pt/s while melting
    var stashedAt: Double = 0
    static let cornerR: Float = 10

    init(width: Float, minX: Float, minY: Float) {
        self.minX = minX
        self.minY = minY
        n = Pile.columns(for: width)
        h = .allocate(capacity: n)
        h.initialize(repeating: 0, count: n)
        base = .allocate(capacity: n)
        configure(width: width)
    }

    deinit {
        h.deallocate()
        base.deallocate()
    }

    static func columns(for w: Float) -> Int { max(4, Int((w / 2).rounded())) }

    private func configure(width w: Float) {
        width = w
        colW = w / Float(n)
        invColW = 1 / colW
        let R = min(Pile.cornerR, w * 0.25)
        for i in 0..<n {
            let xc = (Float(i) + 0.5) * colW
            let e = min(xc, w - xc)
            if e < R {
                let dx = R - e
                base[i] = R - sqrt(max(0, R * R - dx * dx))
            } else {
                base[i] = 0
            }
        }
    }

    func resize(to w: Float) {
        let old = h, oldN = n, oldW = colW
        n = Pile.columns(for: w)
        let nh = UnsafeMutablePointer<Float>.allocate(capacity: n)
        nh.initialize(repeating: 0, count: n)
        base.deallocate()
        base = .allocate(capacity: n)
        configure(width: w)
        for i in 0..<n {
            let oi = Int((Float(i) + 0.5) * colW / oldW)
            if oi < oldN { nh[i] = old[oi] }
        }
        let keep = Int(w / oldW)
        if keep < oldN { for oi in keep..<oldN { spillR += old[oi] * oldW } }
        old.deallocate()
        h = nh
        restless = 30
    }

    @inline(__always) func touch(_ hv: Float) {
        restless = 30
        if hv > maxH { maxH = hv }
    }

    var total: Float {
        var s: Float = 0
        for i in 0..<n { s += h[i] }
        return s * colW
    }
}

struct Plow {
    var active = false
    var dir: Float = 1
    var x: Float = 0           // x of the blade's front edge
    var carry: Float = 0       // pt² of snow being pushed
    var dist: Float = 0
    var speed: Float = 0
    var cooldown: Float = 2
    var sprayAcc: Float = 0
    var puffAcc: Float = 0
    var checkAcc: Float = 0

    static let width: Float = 84
    static let height: Float = 50
    static let bladeLocal: Float = 80   // blade front, in sprite points from the back
    static let leave: Float = 1.2       // thin layer left behind

    var spriteMinX: Float { dir > 0 ? x - Plow.bladeLocal : x - (Plow.width - Plow.bladeLocal) }
    var moundHeight: Float { carry > 4 ? min(26, 1.5 + carry.squareRoot() * 0.42) : 0 }
}

/// The snowbank along the bottom of one display.
final class Ground {
    let id: CGDirectDisplayID
    let x0: Float, top: Float, bottom: Float, width: Float
    let n: Int
    let colW: Float
    let invColW: Float
    let h: UnsafeMutablePointer<Float>
    var plow = Plow()
    var plowRequested = false
    var restless = 30
    var meltRate: Float = 0

    init(rect: CGRect, id: CGDirectDisplayID) {
        self.id = id
        x0 = Float(rect.minX)
        top = Float(rect.minY)
        bottom = Float(rect.maxY)
        width = Float(rect.width)
        n = max(8, Int((width / 2).rounded()))
        colW = width / Float(n)
        invColW = 1 / colW
        h = .allocate(capacity: n)
        h.initialize(repeating: 0, count: n)
    }
    deinit { h.deallocate() }

    func contains(_ x: Float, _ y: Float) -> Bool {
        x >= x0 && x < x0 + width && y >= top - 40 && y <= bottom
    }
}

/// Flat per-frame copy of what the hot loops need about a window and its pile.
struct WinBox {
    var id: UInt32
    var minX: Float, maxX: Float, minY: Float, maxY: Float
    var band: Float
    var roofed: Bool          // tucked under the menu bar: no snow can reach its top
    var invColW: Float
    var n: Int
    var h: UnsafeMutablePointer<Float>
    var base: UnsafeMutablePointer<Float>
}

struct ScreenInfo {
    var rect: CGRect          // Quartz coordinates
    var id: CGDirectDisplayID
}

final class Simulation {
    let ps = ParticleStore(maxCapacity: 16000)
    private(set) var puffs: [Puff] = []
    private(set) var drops: [Drop] = []

    // Playing with snow (mouse)
    private(set) var balls: [SnowBall] = []
    private var nextBallID = 1
    private(set) var pointerDown = false
    private var px: Float = 0, py: Float = 0            // pointer now (Quartz coordinates)
    private var lastPX: Float = 0, lastPY: Float = 0    // pointer at the previous step
    private var pvx: Float = 0, pvy: Float = 0          // pointer velocity
    private var pTime: Double = 0
    private var heldID = -1
    private var hand: Float = 0                         // snow gathered while brushing, not yet a ball
    /// A snowman is a body and a head.
    static let maxStack = 2
    /// pt² of gathered snow before it turns into a snowball.
    static let ballStart: Float = 100
    /// Snowballs shrink while everything melts.
    var ballScale: Float { melting ? max(0, 1 - meltProgress) : 1 }
    private(set) var piles: [UInt32: Pile] = [:]
    private var stash: [UInt32: Pile] = [:]
    private(set) var winPiles: [Pile] = []    // aligned with the windows passed to step(), front-most first
    private(set) var boxes: [WinBox] = []     // same order
    private(set) var grounds: [Ground] = []
    private(set) var clock: Double = 0
    private(set) var windNow: Float = 0
    private(set) var settling = true
    private var gustAmp: Float = 0
    private var spawnAcc: [Float] = []
    private var rng = FastRNG(seed: UInt64(UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970 * 1000))) | 1)
    private var relaxForward = true
    private var needsPrewarm = true
    private var lastFront: Float = -1

    /// Snow clumps fall under this gravity (pt/s²); air drag sets their top speed.
    static let G: Float = 2600
    /// Share of the non-front flakes that are at the windows' depth and can settle on them.
    /// The rest fall behind the windows and keep snowing on the desktop below them.
    static let settleShare: Float = 0.3

    #if SNOWFALL_DEV
    let demo = ProcessInfo.processInfo.environment["SNOWFALL_DEMO"] != nil
    #else
    let demo = false
    #endif

    /// Seconds, wrapped so Float math stays precise after days of uptime.
    var time: Float { Float(clock.truncatingRemainder(dividingBy: 20000)) }
    var plowActive: Bool { grounds.contains { $0.plow.active } }
    var isActive: Bool {
        ps.count > 0 || !puffs.isEmpty || !drops.isEmpty || plowActive || melting || pointerDown
            || balls.contains { $0.state == .held || $0.state == .falling }
    }

    // Melting
    static let meltDuration: Float = 5
    private(set) var melting = false
    private(set) var meltProgress: Float = 0     // 0 ... 1
    private var meltFadesAir = false
    /// Opacity of everything in the air (flakes, clumps, the plow) while it all melts away after a pause.
    var airAlpha: Float { melting && meltFadesAir ? max(0, 1 - meltProgress) : 1 }
    /// 0 = fresh powder, 1 = slushy (used to tint snow while it melts).
    var wetness: Float { melting ? min(1, meltProgress * 1.4) : 0 }

    // MARK: - Public controls

    func setScreens(_ screens: [ScreenInfo], prewarm: Bool = true) {
        var next: [Ground] = []
        for s in screens {
            if let g = grounds.first(where: { $0.id == s.id }),
               g.width == Float(s.rect.width), g.bottom == Float(s.rect.maxY), g.x0 == Float(s.rect.minX),
               g.top == Float(s.rect.minY) {
                next.append(g)
            } else {
                next.append(Ground(rect: s.rect, id: s.id))
            }
        }
        grounds = next
        spawnAcc = [Float](repeating: 0, count: grounds.count)
        ps.removeAll()
        needsPrewarm = prewarm
    }

    /// True if anything at all is on screen (falling, settled, or the plow).
    var hasVisibleSnow: Bool {
        if isActive || !balls.isEmpty { return true }
        for pl in piles.values where pl.maxH > 0.05 { return true }
        for g in grounds {
            for i in 0..<g.n where g.h[i] > 0.05 { return true }
        }
        return false
    }

    /// Frees everything that is not needed while there is no snow at all.
    func compact() {
        ps.removeAll()
        ps.compact()
        piles.removeAll()
        stash.removeAll()
        winPiles.removeAll()
        boxes.removeAll()
        puffs = []
        drops = []
        balls = []
        heldID = -1
        hand = 0
    }

    func callPlow() {
        for g in grounds { g.plowRequested = true }
    }

    func shakeAllWindows() {
        for pl in winPiles where pl.maxH > 0.05 {
            emitFromPile(pl, frac: 1, vel: SIMD2(0, -60), spread: 0)
        }
    }

    /// Melts all settled snow away over `meltDuration` seconds. With `fadeAir`, the snow in the
    /// air and the plow fade out too (used when snowfall is paused): afterwards the screen is clear.
    func startMelt(fadeAir: Bool) {
        let d = Simulation.meltDuration
        melting = true
        meltProgress = 0
        meltFadesAir = fadeAir
        stash.removeAll()                 // snow on windows in other Spaces: just gone
        for pl in piles.values {
            pl.meltRate = pl.maxH / d     // the deepest spot takes the full time, thin snow goes first
            pl.restless = 30
        }
        for g in grounds {
            var mx: Float = 0
            for i in 0..<g.n where g.h[i] > mx { mx = g.h[i] }
            g.meltRate = mx / d
            g.restless = 30
        }
        settling = true
    }

    /// Snow started again during a melt: stop melting, keep what is left.
    func cancelMelt() {
        guard melting else { return }
        melting = false
        meltProgress = 0
        for pl in piles.values { pl.meltRate = 0 }
        for g in grounds { g.meltRate = 0 }
    }

    private func updateMelt(_ dt: Float) {
        guard melting else { return }
        meltProgress = min(1, meltProgress + dt / Simulation.meltDuration)
        for pl in piles.values where pl.meltRate > 0 {
            let d = pl.meltRate * dt
            let h = pl.h
            var mx: Float = 0
            for i in 0..<pl.n {
                let v = max(0, h[i] - d)
                h[i] = v
                if v > mx { mx = v }
            }
            pl.maxH = mx
            pl.restless = 30
            // Melt water dripping off the corners.
            if mx > 0.3 && meltProgress < 0.9 && pl.seen {
                for left in [true, false] {
                    let c0 = left ? 0 : pl.n - 4
                    var edge: Float = 0
                    for c in max(0, c0)..<min(pl.n, c0 + 4) { edge = max(edge, h[c]) }
                    if edge > 0.2 && rng.f() < dt * 3.5 {
                        let col = left ? 0 : pl.n - 1
                        let x = left ? pl.minX + 2 + rng.f() * 3 : pl.minX + pl.width - 2 - rng.f() * 3
                        let floor = grounds.isEmpty ? pl.minY + 2000 : grounds[screenIndex(x, pl.minY)].bottom
                        drops.append(Drop(x: x, y: pl.minY + pl.base[col] + 1, vy: rng.range(10, 40), life: 1.2, floor: floor))
                    }
                }
            }
        }
        for g in grounds where g.meltRate > 0 {
            let d = g.meltRate * dt
            for i in 0..<g.n { g.h[i] = max(0, g.h[i] - d) }
            g.restless = 30
        }
        if meltFadesAir {
            for g in grounds { g.plow.carry *= max(0, 1 - 3 * dt) }
        }
        if meltProgress >= 1 { finishMelt() }
    }

    private func finishMelt() {
        for pl in piles.values {
            for i in 0..<pl.n { pl.h[i] = 0 }
            pl.spillL = 0
            pl.spillR = 0
            pl.maxH = 0
            pl.meltRate = 0
        }
        for g in grounds {
            for i in 0..<g.n { g.h[i] = 0 }
            g.meltRate = 0
            g.plow.carry = 0
            if meltFadesAir {
                g.plow.active = false
                g.plow.cooldown = 2
            }
        }
        if meltFadesAir {
            ps.removeAll()
            puffs.removeAll()
        } else {
            ps.removeAll { $0.kind != Kind.flake }
        }
        balls.removeAll()
        heldID = -1
        hand = 0
        melting = false
        meltProgress = 0
        settling = true
    }

    private func updateDrops(_ dt: Float) {
        var i = 0
        while i < drops.count {
            drops[i].life -= dt
            drops[i].vy = min(900, drops[i].vy + 1400 * dt)
            drops[i].y += drops[i].vy * dt
            if drops[i].life <= 0 || drops[i].y > drops[i].floor {
                drops[i] = drops[drops.count - 1]
                drops.removeLast()
                continue
            }
            i += 1
        }
    }

    // MARK: - Step

    /// `fresh` is true when `wins` holds a new window-server sample (taken `pollDt` after the previous one).
    func step(dt: Float, wins: [WinState], fresh: Bool, pollDt: Float, p: SnowParams) {
        clock += Double(dt)
        let t = time
        windNow = p.wind * 70
        gustAmp = p.gusts ? 24 + 30 * abs(p.wind) : 0
        if p.gusts {
            windNow += 20 * (0.6 * fastSin(t * 0.13) + 0.4 * fastSin(t * 0.37 + 1.3))
        }
        if needsPrewarm && !grounds.isEmpty {
            needsPrewarm = false
            if p.snowing { prewarm(p) }
            if demo { demoFill(p) }
        }
        if p.frontAmount != lastFront {
            if lastFront >= 0 { rerollLayers(p) }
            lastFront = p.frontAmount
        }
        syncPiles(wins, p)
        if p.settle && fresh { windowMotion(wins, pollDt, p) }
        if p.snowing { spawn(dt, p) }
        integrate(dt, p)
        updatePlay(dt, p)
        relax(wins)
        for g in grounds { updatePlow(g, dt, p) }
        updatePuffs(dt)
        updateMelt(dt)
        updateDrops(dt)
    }

    // MARK: - Windows

    private func syncPiles(_ wins: [WinState], _ p: SnowParams) {
        winPiles.removeAll(keepingCapacity: true)
        boxes.removeAll(keepingCapacity: true)
        let tracksAll = piles.count == wins.count
        if !tracksAll { for pl in piles.values { pl.seen = false } }

        for w in wins {
            let pl: Pile
            if let e = piles[w.id] {
                pl = e
                let dx = w.minX - pl.minX, dy = w.minY - pl.minY
                if dx * dx + dy * dy > 250 * 250 && pl.maxH > 0.05 {
                    // Window jumped (snapped or moved by an app): its snow drops where it was.
                    emitFromPile(pl, frac: 1, vel: .zero, spread: 0)
                }
                if abs(w.width - pl.width) > 0.5 { pl.resize(to: w.width) }
            } else if let s = stash.removeValue(forKey: w.id) {
                // Back from another Space: its snow comes back with it.
                pl = s
                if abs(w.width - pl.width) > 0.5 { pl.resize(to: w.width) }
                pl.restless = 30
                piles[w.id] = pl
            } else {
                pl = Pile(width: w.width, minX: w.minX, minY: w.minY)
                #if SNOWFALL_DEV
                if demo {
                    for i in 0..<pl.n { pl.h[i] = max(0, 8 + 2 * sin(Float(i) * 0.07)) }
                    pl.maxH = 10
                }
                #endif
                piles[w.id] = pl
            }
            pl.minX = w.minX
            pl.minY = w.minY
            pl.seen = true
            winPiles.append(pl)
            let roofed = isRoofed(w)
            if roofed && pl.maxH > 0.05 {
                // Pushed up under the menu bar: the snow on top gets scraped off.
                emitFromPile(pl, frac: 1, vel: .zero, spread: 0)
            }
            boxes.append(WinBox(id: w.id, minX: w.minX, maxX: w.maxX, minY: w.minY, maxY: w.maxY,
                                band: max(4, -w.dy) + 2, roofed: roofed,
                                invColW: pl.invColW, n: pl.n, h: pl.h, base: pl.base))
        }

        if piles.count > wins.count {
            let gone = piles.filter { !$0.value.seen }
            // One or two windows closing or minimizing: their snow falls. Many vanishing at
            // once means a Space switch or hidden app: keep their snow for when they return.
            let drop = gone.count <= 3
            for (id, pl) in gone {
                piles[id] = nil
                if drop {
                    if pl.maxH > 0.05 { emitFromPile(pl, frac: 1, vel: .zero, spread: 0) }
                } else if pl.maxH > 0.05 {
                    pl.stashedAt = clock
                    stash[id] = pl
                }
            }
            if stash.count > 300 {
                stash = stash.filter { clock - $0.value.stashedAt < 1800 }
            }
        }

        if !p.settle {
            for pl in winPiles where pl.maxH > 0.05 {
                emitFromPile(pl, frac: 1, vel: .zero, spread: 0)
            }
        }
    }

    /// A window whose top is up against the menu bar (e.g. maximized): the menu bar is its roof.
    private func isRoofed(_ w: WinState) -> Bool {
        let cx = (w.minX + w.maxX) * 0.5
        for g in grounds where cx >= g.x0 && cx < g.x0 + g.width {
            return w.minY <= g.top + 2
        }
        return false
    }

    /// How snow reacts when a window is dragged or shaken.
    /// Friction holds it while the window speeds up gently; harder pushes make it slide and pour
    /// off the trailing edge; violent jerks break it apart; yanking the window down faster than
    /// gravity leaves the snow hanging in the air.
    private func windowMotion(_ wins: [WinState], _ pollDt: Float, _ p: SnowParams) {
        let G = Simulation.G
        let s = p.shake
        let mu = 3.2 - 2.4 * s                    // friction coefficient
        let cohesion = 22000 - 16000 * s          // pt/s² of jerk that breaks the snow apart
        let liftAt = (1.0 + 0.8 * (1 - s)) * G
        let k = min(4, pollDt * 60)               // effects are tuned per 60 Hz sample
        for i in 0..<min(wins.count, winPiles.count) {
            let w = wins[i]
            let pl = winPiles[i]
            if w.age <= 3 || w.resized { continue }
            let a = w.acc
            let amag = simd_length(a)
            if amag < 1200 { continue }
            if !balls.isEmpty && (amag > cohesion * 0.8 || a.y > liftAt) {
                knockBallsOff(window: w.id, vel: w.prevVel)   // snowballs / snowmen fly off too
            }
            if pl.maxH < 0.05 { continue }

            var f: Float = 0
            if a.y > liftAt { f += min(1, (a.y - liftAt) / (1.5 * G)) }
            if amag > cohesion { f += min(0.5, (amag - cohesion) / (cohesion * 2.5)) }
            f = min(1, f * k)
            if f > 0.002 { emitFromPile(pl, frac: f, vel: w.prevVel, spread: 0.06) }

            let hold = mu * max(0, G - a.y)
            let lat = abs(a.x)
            if lat > hold {
                let rate = min(0.8, (lat - hold) / (G * 3) * k)
                slidePile(pl, dir: a.x > 0 ? -1 : 1, rate: rate, vel: w.prevVel)
            }
        }
    }

    private func slidePile(_ pl: Pile, dir: Int, rate: Float, vel: SIMD2<Float>) {
        let n = pl.n
        let h = pl.h
        var out: Float = 0
        if dir < 0 {
            out = h[0] * rate
            h[0] -= out
            for i in 1..<n {
                let m = h[i] * rate
                h[i] -= m
                h[i - 1] += m
            }
        } else {
            out = h[n - 1] * rate
            h[n - 1] -= out
            for i in stride(from: n - 2, through: 0, by: -1) {
                let m = h[i] * rate
                h[i] -= m
                h[i + 1] += m
            }
        }
        pl.restless = 30
        let v = out * pl.colW
        if v > 0.5 { emitEdge(pl, left: dir < 0, vol: v, vel: vel, out: 40) }
    }

    /// Breaks a fraction of the pile into clumps that keep the window's momentum.
    func emitFromPile(_ pl: Pile, frac: Float, vel: SIMD2<Float>, spread: Float) {
        let total = pl.total * frac
        let room = ps.room - 60
        let h = pl.h
        if total < 0.3 || room <= 0 {
            for i in 0..<pl.n { h[i] *= (1 - frac) }
            pl.restless = 30
            return
        }
        let count = max(1, min(room, min(300, Int(total / 4))))
        let per = total / Float(count)
        var acc: Float = rng.f() * per
        let jitter = 10 + simd_length(vel) * spread
        for i in 0..<pl.n {
            let hv = h[i]
            let m = hv * frac
            if m <= 0 { continue }
            h[i] = hv - m
            acc += m * pl.colW
            while acc >= per {
                acc -= per
                let x = pl.minX + (Float(i) + rng.f()) * pl.colW
                let y = pl.minY + pl.base[i] - hv * rng.range(0.2, 1.0) - 0.5
                spawnClump(x, y,
                           vx: vel.x * rng.range(0.9, 1.05) + rng.range(-jitter, jitter),
                           vy: vel.y + rng.range(-jitter, jitter) - rng.range(0, 45),
                           vol: per * rng.range(0.5, 1.5), cool: 0.1)
            }
        }
        pl.restless = 30
    }

    private func emitEdge(_ pl: Pile, left: Bool, vol: Float, vel: SIMD2<Float>, out: Float) {
        let room = ps.room - 60
        if room <= 0 { return }
        let count = min(room, min(30, max(1, Int(vol / 3))))
        let per = vol / Float(count)
        let col = left ? 0 : pl.n - 1
        let side: Float = left ? -1 : 1
        for _ in 0..<count {
            let x = left ? pl.minX - rng.f() * 1.5 : pl.minX + pl.width + rng.f() * 1.5
            let y = pl.minY + pl.base[col] - pl.h[col] * rng.f() - 1
            spawnClump(x, y, vx: vel.x + side * rng.range(out * 0.5, out * 1.2), vy: vel.y + rng.range(-8, 8),
                       vol: per * rng.range(0.6, 1.4), cool: 0.12)
        }
    }

    @inline(__always)
    private func spawnClump(_ x: Float, _ y: Float, vx: Float, vy: Float, vol: Float, cool: Float) {
        let r = min(3.6, max(0.9, vol.squareRoot() * 0.75))
        let vt = (520 + 110 * r) * rng.range(0.8, 1.2)          // bigger clumps fall faster; each one a bit different
        ps.append(Particle(
            x: x, y: y, vx: vx, vy: vy,
            r: r, alpha: 0.96, term: Simulation.G / (vt * vt),
            sway: 0, phase: 0, freq: 0,
            vol: vol, depth: 1, life: cool,
            kind: Kind.clump, front: true, settles: true, screen: UInt8(screenIndex(x, y))))
    }

    /// A little burst of powder where a heavy clump hits.
    private func splash(_ q: Particle, at y: Float) {
        if q.vol < 2.5 || q.vy < 220 || ps.room < 40 { return }
        let n = q.vol > 6 ? 3 : 2
        for _ in 0..<n {
            let life = rng.range(0.3, 0.55)
            ps.appendInPlace(Particle(
                x: q.x + rng.range(-2, 2), y: y - 1,
                vx: rng.range(-45, 45) + q.vx * 0.15, vy: -rng.range(40, 110),
                r: rng.range(0.6, 1.0), alpha: 0.85, term: life,
                sway: 0, phase: 0, freq: 0, vol: 0, depth: 1, life: life,
                kind: Kind.powder, front: true, settles: false, screen: q.screen))
        }
    }

    private func screenIndex(_ x: Float, _ y: Float) -> Int {
        for (i, g) in grounds.enumerated() where g.contains(x, y) { return i }
        var best = 0
        var bestD = Float.greatestFiniteMagnitude
        for (i, g) in grounds.enumerated() {
            let cx = min(max(x, g.x0), g.x0 + g.width)
            let d = abs(cx - x)
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    // MARK: - Snowfall

    @inline(__always)
    private func assignLayer(_ q: inout Particle, _ p: SnowParams) {
        q.front = rng.f() < p.frontAmount
        q.settles = !q.front && rng.f() < Simulation.settleShare
    }

    private func makeFlake(x: Float, y: Float, screen: Int, p: SnowParams) -> Particle {
        let depth = pow(rng.f(), 1.3)
        let r = (0.9 + 2.4 * depth) * p.flakeSize * rng.range(0.85, 1.15)
        let term = (28 + 70 * depth) * p.fallSpeed * rng.range(0.85, 1.15)
        let rn = r / (2 * max(0.3, p.flakeSize))
        var q = Particle(
            x: x, y: y, vx: windNow, vy: term,
            r: r, alpha: 0.35 + 0.6 * depth, term: term,
            sway: 6 + 16 * depth, phase: rng.f() * 6.283, freq: rng.range(1.2, 3.5),
            vol: 1.4 * p.accumulation * rn * rn, depth: depth, life: 0,
            kind: Kind.flake, front: false, settles: false, screen: UInt8(screen))
        assignLayer(&q, p)
        return q
    }

    /// The "snow over apps" slider changed: re-deal the flakes already in the air.
    private func rerollLayers(_ p: SnowParams) {
        let P = ps.p
        for i in 0..<ps.count where P[i].kind == Kind.flake {
            assignLayer(&P[i], p)
        }
    }

    private func spawnRange(_ g: Ground) -> (Float, Float) {
        let H = g.bottom - g.top
        let ext = min(H, abs(windNow) * H / 45)
        return windNow > 0 ? (g.x0 - ext, g.x0 + g.width) : (g.x0, g.x0 + g.width + ext)
    }

    private func spawn(_ dt: Float, _ p: SnowParams) {
        if spawnAcc.count != grounds.count { spawnAcc = [Float](repeating: 0, count: grounds.count) }
        for (gi, g) in grounds.enumerated() {
            let (lo, hi) = spawnRange(g)
            spawnAcc[gi] += p.intensity * (hi - lo) / 1000 * dt
            while spawnAcc[gi] >= 1 {
                spawnAcc[gi] -= 1
                if ps.room < 400 { spawnAcc[gi] = 0; break }   // keep room for shaken snow
                ps.append(makeFlake(x: rng.range(lo, hi), y: g.top - 4 - rng.f() * 10, screen: gi, p: p))
            }
        }
    }

    /// Fill the sky right away at launch instead of waiting for the first flakes to fall.
    private func prewarm(_ p: SnowParams) {
        for (gi, g) in grounds.enumerated() {
            let H = g.bottom - g.top
            let count = Int(p.intensity * g.width / 1000 * H / 55)
            for _ in 0..<min(count, (ps.maxCapacity - 1000) / max(1, grounds.count)) {
                ps.append(makeFlake(x: rng.range(g.x0, g.x0 + g.width), y: g.top + rng.f() * (H - 30), screen: gi, p: p))
            }
        }
    }

    private func demoFill(_ p: SnowParams) {
        for g in grounds {
            for i in 0..<g.n {
                g.h[i] = p.groundLimit * 0.55 + 3 * sin(Float(i) * 0.05) + 2 * sin(Float(i) * 0.013 + 1)
            }
        }
    }

    // MARK: - Motion & landing

    @inline(__always)
    private static func deposit(_ h: UnsafeMutablePointer<Float>, _ n: Int, _ c: Int, _ dh: Float, _ cap: Float) {
        if c > 0 && c < n - 1 {
            h[c] = min(cap, h[c] + dh * 0.5)
            h[c - 1] = min(cap, h[c - 1] + dh * 0.25)
            h[c + 1] = min(cap, h[c + 1] + dh * 0.25)
        } else {
            h[c] = min(cap, h[c] + dh)
        }
    }

    private struct GroundBox {
        var x0: Float, x1: Float, bottom: Float, invColW: Float
        var n: Int
        var h: UnsafeMutablePointer<Float>
    }

    private func integrate(_ dt: Float, _ p: SnowParams) {
        let nb = boxes.count
        let ng = grounds.count
        if ng == 0 { ps.removeAll(); return }
        let windowCap = p.windowMax
        let groundCap = p.plow ? p.groundLimit * 1.35 : p.groundLimit
        let kFlake = min(1, 2.2 * dt)
        let G = Simulation.G
        let settleScale = 1 / Simulation.settleShare
        let t = time
        let wind = windNow
        let gust = gustAmp
        let gdir: Float = windNow >= 0 ? 1 : -1
        let canSettle = p.settle && nb > 0

        // Vertical band where landing on any window top is possible: lets most particles skip the window loop.
        var bandTop = Float.greatestFiniteMagnitude, bandBot = -Float.greatestFiniteMagnitude
        for b in boxes where !b.roofed {
            bandTop = min(bandTop, b.minY - windowCap - 2)
            bandBot = max(bandBot, b.minY + Pile.cornerR + b.band)
        }
        let gb = grounds.map { GroundBox(x0: $0.x0, x1: $0.x0 + $0.width, bottom: $0.bottom, invColW: $0.invColW, n: $0.n, h: $0.h) }
        var groundHit = [Bool](repeating: false, count: ng)

        ps.reserve(256)   // room for landing splashes, so the loop's pointer stays valid
        boxes.withUnsafeBufferPointer { B in
            let P = ps.p
            var i = 0
            while i < ps.count {
                var q = P[i]
                let prevY = q.y

                if q.kind == Kind.flake {
                    q.phase += q.freq * dt
                    let wl = wind + gust * fastSin(t * 0.8 - gdir * q.x * 0.0035)   // gusts sweep across the screen
                    let tx = wl * (0.55 + 0.45 * q.depth) + q.sway * fastSin(q.phase)
                    q.vx += (tx - q.vx) * kFlake
                    let tv = q.term * (1 + 0.18 * fastSin(q.phase * 1.7 + 1.1))          // flutter
                    q.vy += (tv - q.vy) * kFlake
                } else if q.kind == Kind.clump {
                    // Gravity plus quadratic air drag (relative to the wind).
                    let rvx = q.vx - wind * 0.6
                    let sp = (rvx * rvx + q.vy * q.vy).squareRoot()
                    let d = min(0.9, q.term * sp * dt)
                    q.vx -= rvx * d
                    q.vy += G * dt - q.vy * d
                    q.life -= dt
                } else {
                    q.life -= dt
                    if q.life <= 0 { ps.remove(at: i); continue }
                    q.vx -= q.vx * min(0.9, 3 * dt)
                    q.vy += (450 - 2.5 * q.vy) * dt
                    q.alpha = 0.85 * q.life / q.term
                    q.x += q.vx * dt
                    q.y += q.vy * dt
                    P[i] = q
                    i += 1
                    continue
                }
                q.x += q.vx * dt
                q.y += q.vy * dt

                var landed = false
                var remove = false

                if canSettle && q.settles && q.life <= 0 && q.y >= bandTop && prevY <= bandBot {
                    var wi = 0
                    while wi < nb {
                        let b = B[wi]
                        if !b.roofed && q.x >= b.minX && q.x < b.maxX {
                            let c = min(b.n - 1, max(0, Int((q.x - b.minX) * b.invColW)))
                            let baseY = b.minY + b.base[c]
                            let surf = baseY - b.h[c]
                            if prevY <= baseY + b.band && q.y >= surf {
                                var covered = false
                                let py = surf - 0.5
                                var wj = 0
                                while wj < wi {
                                    let o = B[wj]
                                    if q.x >= o.minX && q.x < o.maxX && py >= o.minY && py < o.maxY { covered = true; break }
                                    wj += 1
                                }
                                if !covered {
                                    let v = q.kind == Kind.flake ? q.vol * settleScale : q.vol
                                    Simulation.deposit(b.h, b.n, c, v * b.invColW, windowCap)
                                    winPiles[wi].touch(b.h[c])
                                    if q.kind == Kind.clump { splash(q, at: surf) }
                                    landed = true
                                    break
                                }
                            }
                        }
                        wi += 1
                    }
                }

                if !landed {
                    var gi = Int(q.screen)
                    if gi >= ng { gi = 0 }
                    var g = gb[gi]
                    if q.x < g.x0 || q.x >= g.x1 {
                        for (k, o) in gb.enumerated() where q.x >= o.x0 && q.x < o.x1 && q.y <= o.bottom {
                            q.screen = UInt8(k); gi = k; g = o; break
                        }
                    }
                    if q.x >= g.x0 && q.x < g.x1 {
                        let c = min(g.n - 1, max(0, Int((q.x - g.x0) * g.invColW)))
                        let surf = g.bottom - g.h[c]
                        if q.y >= surf {
                            Simulation.deposit(g.h, g.n, c, q.vol * g.invColW, groundCap)
                            groundHit[gi] = true
                            if q.kind == Kind.clump { splash(q, at: surf) }
                            landed = true
                        }
                    } else if q.x < g.x0 - 1200 || q.x > g.x1 + 1200 {
                        remove = true
                    }
                    if q.y > g.bottom + 30 { remove = true }
                }

                if landed || remove {
                    ps.remove(at: i)
                } else {
                    P[i] = q
                    i += 1
                }
            }
        }
        for gi in 0..<ng where groundHit[gi] { grounds[gi].restless = 30 }
    }

    // MARK: - Sand-like settling

    private func relax(_ wins: [WinState]) {
        relaxForward.toggle()
        let fwd = relaxForward
        var any = false
        for (i, pl) in winPiles.enumerated() where pl.restless > 0 {
            any = true
            let n = pl.n
            let h = pl.h
            let (moved, mx) = Simulation.relaxField(h, pl.base, n, R: 1.25, rate: 0.3, forward: fwd)
            var spilled: Float = 0
            let hold: Float = 1.6
            if h[0] > hold { let m = (h[0] - hold) * 0.2; h[0] -= m; pl.spillL += m * pl.colW; spilled += m }
            if h[n - 1] > hold { let m = (h[n - 1] - hold) * 0.2; h[n - 1] -= m; pl.spillR += m * pl.colW; spilled += m }
            let vel = i < wins.count ? wins[i].vel : .zero
            if pl.spillL > 3 { let v = pl.spillL; pl.spillL = 0; emitEdge(pl, left: true, vol: v, vel: vel, out: 14) }
            if pl.spillR > 3 { let v = pl.spillR; pl.spillR = 0; emitEdge(pl, left: false, vol: v, vel: vel, out: 14) }
            pl.maxH = mx
            if moved + spilled < 0.002 { pl.restless -= 1 } else { pl.restless = 30 }
        }
        for g in grounds where g.restless > 0 {
            any = true
            let (moved, _) = Simulation.relaxField(g.h, nil, g.n, R: 1.0, rate: 0.3, forward: fwd)
            if moved < 0.002 { g.restless -= 1 } else { g.restless = 30 }
        }
        settling = any
    }

    private static func relaxField(_ h: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>?, _ n: Int,
                                   R: Float, rate: Float, forward: Bool) -> (Float, Float) {
        var moved: Float = 0
        @inline(__always) func pair(_ i: Int, _ d: Float) {
            if d > R {
                let m = min(h[i], (d - R) * rate)
                h[i] -= m; h[i + 1] += m; moved += m
            } else if d < -R {
                let m = min(h[i + 1], (-d - R) * rate)
                h[i + 1] -= m; h[i] += m; moved += m
            }
        }
        if let b {
            if forward {
                for i in 0..<(n - 1) { pair(i, (h[i] - b[i]) - (h[i + 1] - b[i + 1])) }
            } else {
                for i in stride(from: n - 2, through: 0, by: -1) { pair(i, (h[i] - b[i]) - (h[i + 1] - b[i + 1])) }
            }
        } else {
            if forward {
                for i in 0..<(n - 1) { pair(i, h[i] - h[i + 1]) }
            } else {
                for i in stride(from: n - 2, through: 0, by: -1) { pair(i, h[i] - h[i + 1]) }
            }
        }
        var mx: Float = 0
        for i in 0..<n where h[i] > mx { mx = h[i] }
        return (moved, mx)
    }

    // MARK: - Snowplow

    private func updatePlow(_ g: Ground, _ dt: Float, _ p: SnowParams) {
        var pl = g.plow
        if !pl.active {
            pl.cooldown -= dt
            pl.checkAcc += dt
            var go = false
            if g.plowRequested { g.plowRequested = false; go = true }
            if p.plow && pl.cooldown <= 0 && pl.checkAcc > 0.5 {
                pl.checkAcc = 0
                // Come when the bank is deep across the screen, not for one narrow drift
                // (snow sliding off a maximized window piles up at the screen edges).
                var sum: Float = 0
                var over = 0
                for i in 0..<g.n {
                    let v = g.h[i]
                    sum += v
                    if v >= p.groundLimit { over += 1 }
                }
                let mean = sum / Float(g.n)
                if mean >= p.groundLimit * 0.7 || Float(over) >= Float(g.n) * 0.2 { go = true }
            }
            if melting && meltFadesAir { go = false }      // no plow while everything melts away
            if go {
                pl.active = true
                pl.carry = 0
                pl.dist = 0
                pl.speed = 45
                pl.x = pl.dir > 0 ? g.x0 - 4 : g.x0 + g.width + 4
            }
        }

        if pl.active {
            pl.speed = min(125, pl.speed + 80 * dt)
            let old = pl.x
            pl.x += pl.dir * pl.speed * dt
            pl.dist += pl.speed * dt

            let a = min(old, pl.x), b = max(old, pl.x)
            let c0 = max(0, Int(floor((a - g.x0) * g.invColW)))
            let c1 = min(g.n - 1, Int(floor((b - g.x0) * g.invColW)))
            if c0 <= c1 {
                for c in c0...c1 where g.h[c] > Plow.leave {
                    pl.carry += (g.h[c] - Plow.leave) * g.colW
                    g.h[c] = Plow.leave
                }
                g.restless = 30
            }
            if !balls.isEmpty { plowHitsBalls(g, from: a, to: b, dir: pl.dir) }

            // Snow spraying off the top of the pushed mound.
            if pl.carry > 120 {
                pl.sprayAcc += dt * min(45, pl.carry / 250)
                let mh = pl.moundHeight
                while pl.sprayAcc >= 1 && ps.room > 100 {
                    pl.sprayAcc -= 1
                    let vol: Float = 1.6
                    pl.carry -= vol
                    let x = pl.x + pl.dir * rng.range(0, mh * 1.2)
                    let y = g.bottom - mh * rng.range(0.6, 1.0)
                    spawnClump(x, y, vx: pl.dir * rng.range(50, 170), vy: -rng.range(70, 230), vol: vol, cool: 0.2)
                }
            }

            // Exhaust.
            pl.puffAcc += dt
            if pl.puffAcc > 0.11 {
                pl.puffAcc = 0
                let px = pl.spriteMinX + (pl.dir > 0 ? 10 : Plow.width - 10)
                let py = g.bottom - Plow.leave - 37
                puffs.append(Puff(x: px, y: py, vx: -pl.dir * rng.range(10, 25), vy: -rng.range(18, 32), life: 1.3, maxLife: 1.3, r0: rng.range(1.6, 2.4)))
            }

            let pastEdge = pl.dir > 0 ? pl.x > g.x0 + g.width + 6 : pl.x < g.x0 - 6
            if pastEdge { pl.carry = 0 }
            let gone = pl.dir > 0 ? pl.spriteMinX > g.x0 + g.width + 30 : pl.spriteMinX + Plow.width < g.x0 - 30
            if gone {
                pl.active = false
                pl.cooldown = 4
                pl.dir = -pl.dir
            }
        }
        g.plow = pl
    }

    private func updatePuffs(_ dt: Float) {
        var i = 0
        while i < puffs.count {
            puffs[i].life -= dt
            if puffs[i].life <= 0 {
                puffs[i] = puffs[puffs.count - 1]
                puffs.removeLast()
                continue
            }
            puffs[i].x += puffs[i].vx * dt
            puffs[i].y += puffs[i].vy * dt
            puffs[i].vx *= (1 - 0.8 * dt)
            i += 1
        }
    }
}


// MARK: - Playing with snow

enum BallState: UInt8 { case held, falling, resting, stacked }

struct SnowBall {
    var id: Int
    var x: Float, y: Float
    var vx: Float = 0, vy: Float = 0
    var vol: Float
    var r: Float
    var state: BallState
    var onWindow: UInt32 = 0     // resting on this window (0 = on the snowbank)
    var screen: Int = 0
    var localX: Float = 0        // x from the window's left edge
    var below: Int = -1          // stacked on this ball
    var grabDX: Float = 0, grabDY: Float = 0
    var dead = false

    static let maxR: Float = 13          // small snowballs; a snowman is two of them
    static func radius(_ vol: Float) -> Float { min(maxR, (vol / Float.pi).squareRoot()) }
}

extension Simulation {

    // MARK: Pointer (Quartz coordinates)

    func pointerBegan(x: Float, y: Float, now: Double) {
        if pointerDown { pointerEnded(x: px, y: py, now: now) }
        pointerDown = true
        px = x; py = y; lastPX = x; lastPY = y
        pvx = 0; pvy = 0; pTime = now
        hand = 0
        heldID = -1
        if let i = ballIndex(at: x, y) {
            // Pick up the top ball of whatever was clicked (the head of a snowman first).
            let top = topOfStack(i)
            balls[top].state = .held
            balls[top].below = -1
            balls[top].grabDX = top == i ? balls[top].x - x : 0
            balls[top].grabDY = top == i ? balls[top].y - y : 0
            heldID = balls[top].id
        }
    }

    func pointerMoved(x: Float, y: Float, now: Double) {
        guard pointerDown else { return }
        let dt = Float(max(0.004, now - pTime))
        pvx += ((x - px) / dt - pvx) * 0.5
        pvy += ((y - py) / dt - pvy) * 0.5
        px = x; py = y; pTime = now
    }

    func pointerEnded(x: Float, y: Float, now: Double) {
        guard pointerDown else { return }
        if x != px || y != py { pointerMoved(x: x, y: y, now: now) }
        pointerDown = false
        if let i = balls.firstIndex(where: { $0.id == heldID }) { release(i) }
        heldID = -1
        if hand > 1 { flick(hand, x: px, y: py); hand = 0 }
    }

    func pointerCancel() {
        if pointerDown { pointerEnded(x: px, y: py, now: pTime) }
    }

    /// Is there snow (or a snowball) under this point that the mouse can play with?
    func snowHit(x: Float, y: Float, groundOnTop: Bool) -> Bool {
        if melting { return false }
        if ballIndex(at: x, y) != nil { return true }
        for (wi, b) in boxes.enumerated() where !b.roofed && x >= b.minX && x < b.maxX {
            if y < b.minY - 60 || y > b.minY + Pile.cornerR + 4 { continue }
            let c = min(b.n - 1, max(0, Int((x - b.minX) * b.invColW)))
            let hv = b.h[c]
            if hv < 1.5 { continue }
            let baseY = b.minY + b.base[c]
            if y >= baseY - hv - 5 && y <= baseY + 3 && !isCovered(x, y, before: wi) { return true }
        }
        for g in grounds where x >= g.x0 && x < g.x0 + g.width {
            let c = min(g.n - 1, max(0, Int((x - g.x0) * g.invColW)))
            if g.h[c] >= 3 && y >= g.bottom - g.h[c] - 5 && y <= g.bottom {
                if groundOnTop || !isCovered(x, y, before: boxes.count) { return true }
            }
        }
        return false
    }

    // MARK: Per-frame update

    func updatePlay(_ dt: Float, _ p: SnowParams) {
        let moved = px != lastPX || py != lastPY
        if pointerDown {
            if !moved {
                pvx *= max(0, 1 - 10 * dt)
                pvy *= max(0, 1 - 10 * dt)
            }
            if heldID < 0 {
                if moved && !melting { brushSegment(lastPX, lastPY, px, py, p) }
                if hand >= Simulation.ballStart && balls.count < 30 {
                    // Enough snow gathered: it rolls into a snowball under the cursor.
                    balls.append(SnowBall(id: nextBallID, x: px, y: py, vol: hand, r: SnowBall.radius(hand),
                                          state: .held, screen: screenIndex(px, py)))
                    heldID = nextBallID
                    nextBallID += 1
                    hand = 0
                }
            }
        }
        lastPX = px
        lastPY = py
        if balls.isEmpty || grounds.isEmpty { return }
        for i in balls.indices where balls[i].state == .held && (balls[i].id != heldID || !pointerDown) {
            balls[i].state = .falling      // nobody is holding it any more: it drops
            balls[i].vx = 0
            balls[i].vy = 0
        }

        for i in balls.indices where !balls[i].dead && balls[i].state != .stacked {
            updateBall(i, dt, p)
        }
        for _ in 0..<3 {
            for i in balls.indices where !balls[i].dead && balls[i].state == .stacked { followBelow(i) }
        }
        balls.removeAll { $0.dead }
    }

    private func updateBall(_ i: Int, _ dt: Float, _ p: SnowParams) {
        var b = balls[i]
        switch b.state {
        case .held:
            let ox = b.x
            let k = min(1, 30 * dt)
            b.x += (px + b.grabDX - b.x) * k
            b.y += (py + b.grabDY - b.y) * k
            b.screen = screenIndex(b.x, b.y)
            b.y = min(b.y, grounds[b.screen].bottom - b.r * 0.9)   // can't push it through the bottom of the screen
            // Held above a window, it rides on the window's top instead of sinking into it.
            for (wi, w) in boxes.enumerated() where !w.roofed && b.x >= w.minX && b.x < w.maxX && b.y < w.minY {
                if isCovered(b.x, w.minY - 1, before: wi) { continue }
                let c = min(w.n - 1, max(0, Int((b.x - w.minX) * w.invColW)))
                b.y = min(b.y, w.minY + w.base[c] - b.r * 0.9)
                break
            }
            balls[i] = b
            roll(i, dx: b.x - ox, p)

        case .falling:
            let prevBottom = b.y + b.r
            b.vy += Simulation.G * dt
            b.vx -= b.vx * min(1, 0.6 * dt)
            b.x += b.vx * dt
            b.y += b.vy * dt
            balls[i] = b
            landFalling(i, prevBottom: prevBottom)

        case .resting:
            if b.onWindow != 0 {
                guard let wi = boxes.firstIndex(where: { $0.id == b.onWindow }), !boxes[wi].roofed else {
                    // The window closed, minimized or slid under the menu bar.
                    b.state = .falling; b.vx = 0; b.vy = 0
                    balls[i] = b
                    return
                }
                let w = boxes[wi]
                b.localX = max(b.r * 0.3, min(w.maxX - w.minX - b.r * 0.3, b.localX))
                b.x = w.minX + b.localX
                let c = min(w.n - 1, max(0, Int((b.x - w.minX) * w.invColW)))
                b.y = w.minY + w.base[c] - w.h[c] - b.r * 0.85
            } else {
                let g = grounds[min(b.screen, grounds.count - 1)]
                let c = min(g.n - 1, max(0, Int((b.x - g.x0) * g.invColW)))
                b.y = g.bottom - g.h[c] - b.r * 0.85
            }
            balls[i] = b

        case .stacked:
            break
        }
    }

    private func followBelow(_ i: Int) {
        let belowID = balls[i].below
        guard let j = balls.firstIndex(where: { $0.id == belowID && !$0.dead }),
              balls[j].state == .resting || balls[j].state == .stacked else {
            balls[i].state = .falling
            balls[i].vx = 0
            balls[i].vy = 0
            return
        }
        balls[i].x = balls[j].x
        balls[i].y = balls[j].y - balls[j].r - balls[i].r * 0.8
        balls[i].screen = balls[j].screen
    }

    // MARK: Brushing

    private func brushSegment(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, _ p: SnowParams) {
        let dx = x1 - x0, dy = y1 - y0
        let dist = (dx * dx + dy * dy).squareRoot()
        let steps = max(1, min(40, Int(dist / 4)))
        let dirX = dist > 0.001 ? dx / dist : 0
        for s in 1...steps {
            let t = Float(s) / Float(steps)
            brushAt(x0 + dx * t, y0 + dy * t, dirX, p)
        }
    }

    /// The cursor brushes through snow: on windows it is swept off and flies the way you swipe;
    /// on the snowbank it gets pushed along. Part of it gathers in your "hand".
    private func brushAt(_ bx: Float, _ by: Float, _ dirX: Float, _ p: SnowParams) {
        let R: Float = 12
        for (wi, w) in boxes.enumerated() where !w.roofed {
            if bx + R < w.minX || bx - R >= w.maxX { continue }
            if by < w.minY - p.windowMax - R || by > w.minY + Pile.cornerR + R * 0.5 { continue }
            if isCovered(bx, by, before: wi) { continue }
            let c0 = max(0, Int((bx - R - w.minX) * w.invColW))
            let c1 = min(w.n - 1, Int((bx + R - w.minX) * w.invColW))
            if c0 > c1 { continue }
            var took: Float = 0
            for c in c0...c1 {
                let hv = w.h[c]
                if hv <= 0.05 { continue }
                let xc = w.minX + (Float(c) + 0.5) / w.invColW
                let fx = 1 - abs(xc - bx) / R
                if fx <= 0 { continue }
                let baseY = w.minY + w.base[c]
                if by < baseY - hv - R * 0.7 || by > baseY + R * 0.4 { continue }
                let m = hv * 0.45 * fx
                w.h[c] = hv - m
                took += m / w.invColW
            }
            if took > 0 {
                winPiles[wi].restless = 30
                hand += took * 0.4
                flick(took * 0.6, x: bx, y: w.minY - 3)
            }
        }
        let cap = p.plow ? p.groundLimit * 1.35 : p.groundLimit
        for g in grounds where bx >= g.x0 - R && bx < g.x0 + g.width + R {
            if !p.groundOnTop && isCovered(bx, by, before: boxes.count) { continue }
            let c0 = max(0, Int((bx - R - g.x0) * g.invColW))
            let c1 = min(g.n - 1, Int((bx + R - g.x0) * g.invColW))
            if c0 > c1 { continue }
            var took: Float = 0
            for c in c0...c1 {
                let hv = g.h[c]
                if hv <= 0.05 { continue }
                let xc = g.x0 + (Float(c) + 0.5) * g.colW
                let fx = 1 - abs(xc - bx) / R
                if fx <= 0 || by < g.bottom - hv - R * 0.7 { continue }
                let m = hv * 0.35 * fx
                g.h[c] = hv - m
                took += m * g.colW
            }
            if took > 0 {
                g.restless = 30
                hand += took * 0.4
                // Push the rest along, just ahead of the cursor.
                let ahead = bx + dirX * R * 1.4
                let each = took * 0.55 / 5 * g.invColW
                for k in -2...2 {
                    let c = min(g.n - 1, max(0, Int((ahead + Float(k) * g.colW * 1.5 - g.x0) * g.invColW)))
                    g.h[c] = min(cap, g.h[c] + each)
                }
                flick(took * 0.05, x: bx, y: g.bottom - g.h[min(g.n - 1, max(0, Int((bx - g.x0) * g.invColW)))] - 2)
            }
        }
    }

    /// Snow flicked off by the cursor, flying the way you swipe.
    private func flick(_ vol: Float, x: Float, y: Float) {
        if vol < 0.5 || ps.room < 100 { return }
        let count = max(1, min(20, Int(vol / 2.5)))
        let per = vol / Float(count)
        for _ in 0..<count {
            spawnClump(x + rng.range(-4, 4), y + rng.range(-3, 3),
                       vx: pvx * 0.55 + rng.range(-40, 40), vy: min(pvy * 0.4, 0) - rng.range(60, 180),
                       vol: per, cool: 0.15)
        }
    }

    // MARK: Snowballs

    /// Rolling a held ball through snow picks the snow up, so the ball grows.
    private func roll(_ i: Int, dx: Float, _ p: SnowParams) {
        let adx = abs(dx)
        var b = balls[i]
        if adx < 0.15 || b.r >= SnowBall.maxR { return }
        let bottom = b.y + b.r
        let x0 = b.x - b.r * 0.6, x1 = b.x + b.r * 0.6
        let k = min(1, adx / (b.r * 0.5)) * 0.15     // grows gradually: roll longer for a bigger ball
        var gained: Float = 0
        for (wi, w) in boxes.enumerated() where !w.roofed && x1 >= w.minX && x0 < w.maxX {
            if bottom < w.minY - p.windowMax - 2 || b.y > w.minY + Pile.cornerR { continue }
            if isCovered(b.x, w.minY - 1, before: wi) { continue }
            let c0 = max(0, Int((x0 - w.minX) * w.invColW)), c1 = min(w.n - 1, Int((x1 - w.minX) * w.invColW))
            if c0 > c1 { continue }
            var took: Float = 0
            for c in c0...c1 {
                let hv = w.h[c]
                if hv <= 0.05 { continue }
                let pen = bottom - (w.minY + w.base[c] - hv)
                if pen <= 0 { continue }
                let m = min(hv, pen) * k
                w.h[c] = hv - m
                took += m / w.invColW
            }
            if took > 0 { winPiles[wi].restless = 30; gained += took }
        }
        let g = grounds[min(b.screen, grounds.count - 1)]
        let c0 = max(0, Int((x0 - g.x0) * g.invColW)), c1 = min(g.n - 1, Int((x1 - g.x0) * g.invColW))
        if c0 <= c1 {
            var took: Float = 0
            for c in c0...c1 {
                let hv = g.h[c]
                if hv <= 0.05 { continue }
                let pen = bottom - (g.bottom - hv)
                if pen <= 0 { continue }
                let m = min(hv, pen) * k
                g.h[c] = hv - m
                took += m * g.colW
            }
            if took > 0 { g.restless = 30; gained += took }
        }
        if gained > 0 {
            b.vol += gained
            b.r = SnowBall.radius(b.vol)
            balls[i] = b
        }
    }

    /// Puts ball i on ball t as the snowman's head, a bit smaller than the body;
    /// any extra snow crumbles off.
    private func makeHead(_ i: Int, on t: Int) {
        var b = balls[i]
        let maxHead = balls[t].r * 0.72
        if b.r > maxHead {
            let keep = Float.pi * maxHead * maxHead
            let extra = b.vol - keep
            if extra > 1 {
                let n = max(2, min(30, Int(extra / 4)))
                for _ in 0..<n {
                    spawnClump(b.x + rng.range(-b.r, b.r), b.y + rng.range(-b.r * 0.5, b.r * 0.5),
                               vx: rng.range(-60, 60), vy: -rng.range(20, 90), vol: extra / Float(n), cool: 0.1)
                }
            }
            b.vol = keep
            b.r = maxHead
        }
        b.state = .stacked
        b.below = balls[t].id
        b.vx = 0; b.vy = 0
        balls[i] = b
    }

    private func release(_ i: Int) {
        if let t = stackTarget(for: i) {
            makeHead(i, on: t)
            return
        }
        var b = balls[i]
        if let spot = restingSpot(for: b) {
            b.state = .resting
            b.onWindow = spot.window
            b.screen = spot.screen
            b.localX = b.x - spot.minX
            b.vx = 0; b.vy = 0
        } else {
            // Let go in mid-air (or thrown): it falls.
            b.state = .falling
            b.vx = max(-1500, min(1500, pvx))
            b.vy = max(-1500, min(1500, pvy))
        }
        balls[i] = b
    }

    private func restingSpot(for b: SnowBall) -> (window: UInt32, screen: Int, minX: Float)? {
        let bottom = b.y + b.r
        for (wi, w) in boxes.enumerated() where !w.roofed && b.x >= w.minX && b.x < w.maxX {
            let c = min(w.n - 1, max(0, Int((b.x - w.minX) * w.invColW)))
            let baseY = w.minY + w.base[c]
            let surf = baseY - w.h[c]
            if bottom >= surf - 5 && bottom <= baseY + b.r && !isCovered(b.x, surf - 1, before: wi) {
                return (w.id, screenIndex(b.x, b.y), w.minX)
            }
        }
        let gi = screenIndex(b.x, b.y)
        let g = grounds[gi]
        let c = min(g.n - 1, max(0, Int((b.x - g.x0) * g.invColW)))
        if bottom >= g.bottom - g.h[c] - 5 { return (0, gi, 0) }
        return nil
    }

    private func isTop(_ j: Int) -> Bool {
        let id = balls[j].id
        return !balls.contains { !$0.dead && $0.state == .stacked && $0.below == id }
    }

    private func stackHeight(_ j: Int) -> Int {
        var n = 1, k = j
        while balls[k].state == .stacked, let next = balls.firstIndex(where: { $0.id == balls[k].below && !$0.dead }) {
            n += 1; k = next
            if n > 5 { break }
        }
        return n
    }

    private func topOfStack(_ i: Int) -> Int {
        var k = i
        for _ in 0..<5 {
            let id = balls[k].id
            guard let up = balls.firstIndex(where: { !$0.dead && $0.state == .stacked && $0.below == id }) else { break }
            k = up
        }
        return k
    }

    /// A bigger ball to put this one on (that is how a snowman is built).
    private func stackTarget(for i: Int) -> Int? {
        let b = balls[i]
        var best = -1
        var bestD = Float.greatestFiniteMagnitude
        for (j, t) in balls.enumerated() where j != i && !t.dead && (t.state == .resting || t.state == .stacked) {
            if b.r > t.r * 1.15 || !isTop(j) || stackHeight(j) >= Simulation.maxStack { continue }
            let dx = abs(b.x - t.x)
            if dx > t.r * 0.8 { continue }
            let bottom = b.y + b.r, top = t.y - t.r
            if bottom < top - b.r - 8 || bottom > top + t.r * 0.6 { continue }
            if dx < bestD { bestD = dx; best = j }
        }
        return best >= 0 ? best : nil
    }

    private func ballIndex(at x: Float, _ y: Float) -> Int? {
        var best = -1
        var bestY = Float.greatestFiniteMagnitude
        let sc = ballScale
        for (i, b) in balls.enumerated() where !b.dead {
            let r = b.r * sc + 3
            let dx = x - b.x, dy = y - b.y
            if dx * dx + dy * dy > r * r { continue }
            if b.state == .held { return i }
            if b.y < bestY { bestY = b.y; best = i }
        }
        return best >= 0 ? best : nil
    }

    private func landFalling(_ i: Int, prevBottom: Float) {
        var b = balls[i]
        let bottom = b.y + b.r
        let speed = (b.vx * b.vx + b.vy * b.vy).squareRoot()
        // Onto another ball: a gentle drop on a bigger ball stacks it, anything else breaks it.
        for (j, t) in balls.enumerated() where j != i && !t.dead && (t.state == .resting || t.state == .stacked) {
            let top = t.y - t.r
            if abs(b.x - t.x) < t.r * 0.8 && prevBottom <= top + 2 && bottom >= top {
                if b.r <= t.r * 1.15 && isTop(j) && stackHeight(j) < Simulation.maxStack && speed < 700 {
                    makeHead(i, on: j)
                } else {
                    breakBall(i, vx: b.vx * 0.3, vy: -min(220, speed * 0.25))
                }
                return
            }
        }
        for (wi, w) in boxes.enumerated() where !w.roofed && b.x >= w.minX && b.x < w.maxX {
            let c = min(w.n - 1, max(0, Int((b.x - w.minX) * w.invColW)))
            let baseY = w.minY + w.base[c]
            let surf = baseY - w.h[c]
            if prevBottom <= baseY + 2 && bottom >= surf && !isCovered(b.x, surf - 1, before: wi) {
                if speed > 280 {
                    breakBall(i, vx: b.vx * 0.3, vy: -min(220, speed * 0.25))
                } else {
                    b.state = .resting; b.onWindow = w.id; b.localX = b.x - w.minX; b.vx = 0; b.vy = 0
                    balls[i] = b
                }
                return
            }
        }
        let gi = screenIndex(b.x, b.y)
        let g = grounds[gi]
        if b.x >= g.x0 && b.x < g.x0 + g.width {
            let c = min(g.n - 1, max(0, Int((b.x - g.x0) * g.invColW)))
            if bottom >= g.bottom - g.h[c] {
                if speed > 280 {
                    breakBall(i, vx: b.vx * 0.3, vy: -min(220, speed * 0.25))
                } else {
                    b.state = .resting; b.onWindow = 0; b.screen = gi; b.vx = 0; b.vy = 0
                    balls[i] = b
                }
                return
            }
        }
        if b.y > g.bottom + 100 || b.x < g.x0 - 600 || b.x > g.x0 + g.width + 600 { balls[i].dead = true }
    }

    /// The ball bursts into ordinary snow clumps.
    private func breakBall(_ i: Int, vx: Float, vy: Float) {
        let b = balls[i]
        balls[i].dead = true
        let count = max(4, min(120, Int(b.vol / 5)))
        let per = b.vol / Float(count)
        for _ in 0..<count {
            let a = rng.f() * 6.283
            let rr = rng.f().squareRoot() * b.r
            let ox = fastSin(a + 1.5708) * rr, oy = fastSin(a) * rr
            spawnClump(b.x + ox, b.y + oy,
                       vx: vx + ox * 4 + rng.range(-50, 50), vy: vy + oy * 3 - rng.range(20, 140),
                       vol: per * rng.range(0.6, 1.4), cool: 0.05)
        }
    }

    private func breakStack(from i: Int, vx: Float) {
        var k = i
        for _ in 0..<5 {
            let id = balls[k].id
            breakBall(k, vx: vx * rng.range(0.8, 1.2), vy: -rng.range(80, 260))
            guard let up = balls.firstIndex(where: { !$0.dead && $0.state == .stacked && $0.below == id }) else { break }
            k = up
        }
    }

    func knockBallsOff(window id: UInt32, vel: SIMD2<Float>) {
        for i in balls.indices where !balls[i].dead && balls[i].state == .resting && balls[i].onWindow == id {
            balls[i].state = .falling
            balls[i].vx = vel.x
            balls[i].vy = vel.y - 50
        }
    }

    func plowHitsBalls(_ g: Ground, from a: Float, to b: Float, dir: Float) {
        guard let gi = grounds.firstIndex(where: { $0 === g }) else { return }
        for i in balls.indices where !balls[i].dead && balls[i].state == .resting && balls[i].onWindow == 0 && balls[i].screen == gi {
            let ball = balls[i]
            if ball.x + ball.r >= a && ball.x - ball.r <= b {
                breakStack(from: i, vx: dir * rng.range(160, 320))
            }
        }
    }

    private func isCovered(_ x: Float, _ y: Float, before wi: Int) -> Bool {
        var j = 0
        let n = min(wi, boxes.count)
        while j < n {
            let o = boxes[j]
            if x >= o.minX && x < o.maxX && y >= o.minY && y < o.maxY { return true }
            j += 1
        }
        return false
    }
}
