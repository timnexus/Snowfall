import AppKit
import Metal
import QuartzCore
import simd

// Layouts shared with the shaders.
struct PV { var x, y, radius, soft, r, g, b, a: Float }   // soft coloured point (lights, exhaust)
struct SV { var x, y, u, v, alpha: Float }                // textured sprite vertex

struct Uniforms {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>
    var scale: Float
    var pad: Float = 0
}

struct PileParams {
    var x0: Float
    var baseY: Float
    var colW: Float
    var width: Float
    var offset: UInt32
    var n: UInt32
    var cornerR: Float
    var wet: Float = 0          // 0 fresh snow ... 1 slushy, while melting
}

enum DrawCmd {
    case cut(SIMD4<Float>)                      // clear a window's rectangle (minX, minY, maxX, maxY)
    case pile(PileParams, SIMD4<Float>)         // height-map mesh + bounds for culling
    case flakes(Int, Int)
    case points(Int, Int)
    case sprite(Int, Int)
    case balls(Int, Int)
}

// Buffer slots
private let kUniforms = 1, kParams = 2, kHeights = 3, kFlakes = 4, kPoints = 5, kSprites = 6, kBalls = 7

enum Shaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms { float2 origin; float2 size; float scale; float pad; };
    struct PV { packed_float2 pos; float radius; float soft; packed_float4 color; };
    struct SV { packed_float2 pos; packed_float2 uv; float alpha; };
    struct PileParams { float x0; float baseY; float colW; float width; uint offset; uint n; float cornerR; float wet; };

    static float4 toNDC(float2 p, constant Uniforms& u) {
        float2 q = (p - u.origin) / u.size;
        return float4(q.x * 2.0 - 1.0, 1.0 - q.y * 2.0, 0.0, 1.0);
    }

    struct ColorOut { float4 position [[position]]; float4 color; };
    fragment float4 color_fs(ColorOut in [[stage_in]]) { return in.color; }

    // ---- Window cut-out: a rectangle written as fully transparent ----
    constant uchar rectX[6] = {0, 1, 0, 1, 1, 0};
    constant uchar rectY[6] = {0, 0, 1, 0, 1, 1};

    vertex ColorOut rect_vs(uint vid [[vertex_id]],
                            constant Uniforms& u [[buffer(1)]],
                            constant float4& r [[buffer(2)]]) {
        ColorOut o;
        o.position = toNDC(float2(rectX[vid] ? r.z : r.x, rectY[vid] ? r.w : r.y), u);
        o.color = float4(0.0);
        return o;
    }

    // ---- Snow pile generated on the GPU from a height map ----
    // 24 vertices per column: body (6), soft rim (6), feathered fringe (6), side wall at the two ends (6).
    constant uchar pileSide[18]  = {0,1,0, 1,1,0, 0,1,0, 1,1,0, 0,1,0, 1,1,0};
    constant uchar pileLevel[18] = {1,1,0, 1,0,0, 2,2,1, 2,1,1, 3,3,2, 3,2,2};
    constant uchar wallOut[6]    = {0,1,0, 1,1,0};
    constant uchar wallTop[6]    = {1,1,0, 1,0,0};

    static float cornerDip(float xl, float width, float R) {
        if (R <= 0.0) return 0.0;
        float e = min(xl, width - xl);
        if (e >= R) return 0.0;
        float dx = R - e;
        return R - sqrt(max(0.0, R * R - dx * dx));
    }

    vertex ColorOut pile_vs(uint vid [[vertex_id]],
                            constant Uniforms& u [[buffer(1)]],
                            constant PileParams& p [[buffer(2)]],
                            const device float* H [[buffer(3)]]) {
        ColorOut o;
        o.position = float4(-2.0, -2.0, 0.0, 1.0);
        o.color = float4(0.0);
        uint col = vid / 24;
        uint role = vid - col * 24;
        if (col >= p.n) return o;
        uint i = p.offset + col;
        float hc = H[i];
        float hl = col > 0 ? 0.5 * (H[i - 1] + hc) : hc;
        float hr = col + 1 < p.n ? 0.5 * (H[i + 1] + hc) : hc;
        if (hl < 0.06 && hr < 0.06) return o;
        float xa = p.x0 + float(col) * p.colW;
        float xb = xa + p.colW;
        const float3 top = mix(float3(0.975, 0.985, 1.0), float3(0.83, 0.89, 0.97), p.wet);
        const float3 deep = mix(float3(0.78, 0.85, 0.95), float3(0.66, 0.76, 0.9), p.wet);
        const float fade = 1.0 - 0.3 * p.wet;
        if (role < 18) {
            bool side = pileSide[role] != 0;
            uint level = pileLevel[role];
            float x = side ? xb : xa;
            float h = side ? hr : hl;
            float b = p.baseY + cornerDip(x - p.x0, p.width, p.cornerR);
            float y;
            float4 c;
            if (level == 0)      { y = b;           c = float4(mix(top, deep, min(1.0, h / 16.0)), 1.0); }
            else if (level == 1) { y = b - h;       c = float4(top, 1.0); }
            else if (level == 2) { y = b - h - 0.9; c = float4(float3(0.45, 0.53, 0.68) * 0.38, 0.38); }
            else                 { y = b - h - 1.8; c = float4(0.0); }
            o.position = toNDC(float2(x, y), u);
            o.color = c * fade;
            return o;
        }
        bool left = col == 0;
        bool right = col + 1 == p.n;
        if (!left && !right) return o;
        uint r = role - 18;
        float ex = left ? xa : xb;
        float h = left ? hl : hr;
        float b = p.baseY + cornerDip(ex - p.x0, p.width, p.cornerR);
        float x = wallOut[r] ? ex + (left ? -1.2 : 1.2) : ex;
        float y = wallTop[r] ? b - h : b;
        o.position = toNDC(float2(x, y), u);
        o.color = (wallOut[r] ? float4(0.0) : float4(float3(0.42, 0.5, 0.66) * 0.32, 0.32)) * fade;
        return o;
    }

    // ---- Snowflakes and clumps: one point each, halo + core in one sprite ----
    struct FlakeOut {
        float4 position [[position]];
        float size [[point_size]];
        float core;
        float alpha;
        float haloA;
        float soft;
    };

    vertex FlakeOut flake_vs(uint vid [[vertex_id]],
                             constant Uniforms& u [[buffer(1)]],
                             const device float4* F [[buffer(4)]]) {
        float4 q = F[vid];
        bool clump = q.w < 0.0;
        float a = abs(q.w);
        float haloR = clump ? q.z * 1.6 + 0.8 : q.z * 1.7 + 0.6;
        FlakeOut o;
        o.position = toNDC(q.xy, u);
        o.size = clamp(haloR * 2.0 * u.scale + 2.0, 1.0, 256.0);
        o.core = (q.z * 2.0 * u.scale) / o.size;
        o.alpha = a;
        o.haloA = clump ? 0.34 * a : 0.2 * a;
        o.soft = clump ? 0.4 : 0.6;
        return o;
    }

    fragment float4 flake_fs(FlakeOut in [[stage_in]], float2 pc [[point_coord]]) {
        float d = length(pc - 0.5) * 2.0;
        float c = 1.0 - smoothstep(in.core * (1.0 - in.soft), in.core, d);
        float h = 1.0 - smoothstep(in.core * 0.5, 1.0, d);
        float ca = c * in.alpha;
        float ha = h * in.haloA * (1.0 - ca);
        return float4(float3(0.985, 0.99, 1.0) * ca + float3(0.38, 0.46, 0.62) * ha, ca + ha);
    }

    // ---- Coloured soft points (beacon, headlight, exhaust) ----
    struct PointOut {
        float4 position [[position]];
        float size [[point_size]];
        float4 color;
        float soft;
        float edge;
    };

    vertex PointOut point_vs(uint vid [[vertex_id]],
                             constant Uniforms& u [[buffer(1)]],
                             const device PV* v [[buffer(5)]]) {
        PointOut o;
        PV p = v[vid];
        o.position = toNDC(float2(p.pos), u);
        float px = p.radius * 2.0 * u.scale;
        o.size = clamp(px + 2.0, 1.0, 256.0);
        o.edge = px / o.size;
        o.color = float4(p.color);
        o.soft = p.soft;
        return o;
    }

    fragment float4 point_fs(PointOut in [[stage_in]], float2 pc [[point_coord]]) {
        float d = length(pc - 0.5) * 2.0 / max(in.edge, 0.001);
        float m = 1.0 - smoothstep(1.0 - in.soft, 1.0, d);
        float a = in.color.a * m;
        return float4(in.color.rgb * a, a);
    }

    // ---- Snowballs: shaded spheres ----
    struct BallOut {
        float4 position [[position]];
        float size [[point_size]];
        float edge;
        float alpha;
        float px;       // ball diameter in pixels ([[point_size]] is not readable in the fragment stage)
        float lw;       // outline width as a fraction of the radius
    };

    vertex BallOut ball_vs(uint vid [[vertex_id]],
                           constant Uniforms& u [[buffer(1)]],
                           const device float4* B [[buffer(7)]]) {
        float4 q = B[vid];
        float px = q.z * 2.0 * u.scale;
        BallOut o;
        o.position = toNDC(q.xy, u);
        o.size = clamp(px + 2.0, 1.0, 511.0);
        o.edge = px / o.size;
        o.alpha = q.w;
        o.px = px;
        o.lw = 2.4 * u.scale / max(px, 1.0);
        return o;
    }

    fragment float4 ball_fs(BallOut in [[stage_in]], float2 pc [[point_coord]]) {
        float2 v = (pc - 0.5) * 2.0 / max(in.edge, 0.001);
        float d = length(v);
        float aa = 2.0 / max(in.px, 1.0);
        float mask = 1.0 - smoothstep(1.0 - aa, 1.0, d);
        if (mask <= 0.0) discard_fragment();
        // Cartoon look: flat white, one flat shadow crescent, a small highlight, a clean outline.
        float3 c = float3(0.985, 0.99, 1.0);
        float shade = smoothstep(0.92 - aa, 0.92 + aa, length(v - float2(-0.22, -0.26)));
        c = mix(c, float3(0.82, 0.87, 0.96), shade);
        float shine = 1.0 - smoothstep(0.16 - aa, 0.16 + aa, length(v - float2(-0.38, -0.42)));
        c = mix(c, float3(1.0), shine);
        float line = smoothstep(1.0 - in.lw - aa, 1.0 - in.lw + aa, d);
        c = mix(c, float3(0.36, 0.43, 0.58), line);
        float a = mask * in.alpha;
        return float4(c * a, a);
    }

    // ---- Snowplow sprite ----
    struct SpriteOut { float4 position [[position]]; float2 uv; float alpha; };

    vertex SpriteOut sprite_vs(uint vid [[vertex_id]],
                               constant Uniforms& u [[buffer(1)]],
                               const device SV* v [[buffer(6)]]) {
        SpriteOut o;
        o.position = toNDC(float2(v[vid].pos), u);
        o.uv = float2(v[vid].uv);
        o.alpha = v[vid].alpha;
        return o;
    }

    fragment float4 sprite_fs(SpriteOut in [[stage_in]],
                              texture2d<float> tex [[texture(0)]],
                              sampler smp [[sampler(0)]]) {
        return tex.sample(smp, in.uv) * in.alpha;
    }
    """
}

/// GPU buffers for one in-flight frame. The CPU writes straight into them.
final class FrameBuffers {
    var heights: MTLBuffer?
    var flakes: MTLBuffer?
    var points: MTLBuffer?
    var sprites: MTLBuffer?
    var balls: MTLBuffer?

    static func ensure(_ b: inout MTLBuffer?, _ bytes: Int, _ device: MTLDevice) -> MTLBuffer? {
        let need = max(bytes, 256)
        if (b?.length ?? 0) < need {
            b = device.makeBuffer(length: need + need / 2, options: [.storageModeShared, .cpuCacheModeWriteCombined])
        }
        return b
    }
}

/// Turns the simulation into GPU data and an ordered list of draw commands, back to front:
/// background snow, then each window (cut a hole where the window is, then draw the snow
/// sitting on it), then everything that is in front of the apps.
final class FrameBuilder {
    private(set) var cmds: [DrawCmd] = []
    private var points: [PV] = []
    private var sprites: [SV] = []
    private var ballVerts: [SIMD4<Float>] = []
    private var ballsOnWindow: [UInt32: [Int]] = [:]
    private var groundBalls: [Int] = []
    private var freeBalls: [Int] = []

    func build(sim: Simulation, p: SnowParams, fb: FrameBuffers, device: MTLDevice) {
        cmds.removeAll(keepingCapacity: true)
        points.removeAll(keepingCapacity: true)
        sprites.removeAll(keepingCapacity: true)
        ballVerts.removeAll(keepingCapacity: true)
        groupBalls(sim)

        // Height maps of every visible pile and snowbank, packed into one buffer.
        let piles = sim.winPiles
        let boxes = sim.boxes
        var total = 0
        for pl in piles where pl.maxH > 0.05 { total += pl.n }
        for g in sim.grounds { total += g.n }
        guard let hb = FrameBuffers.ensure(&fb.heights, total * 4, device) else { return }
        let hp = hb.contents().bindMemory(to: Float.self, capacity: max(total, 1))
        var off = 0

        // Flakes: background ones from the start of the buffer, front ones from the end.
        let count = sim.ps.count
        guard let fbuf = FrameBuffers.ensure(&fb.flakes, count * 16, device) else { return }
        let fp = fbuf.contents().bindMemory(to: SIMD4<Float>.self, capacity: max(count, 1))
        var back = 0, front = count
        let P = sim.ps.p
        let air = sim.airAlpha
        let shrink = 0.55 + 0.45 * air
        for i in 0..<count {
            let q = P[i]
            let a = q.alpha * air
            let v = SIMD4<Float>(q.x, q.y, q.r * shrink, q.kind == Kind.flake ? a : -a)
            if q.front { front -= 1; fp[front] = v } else { fp[back] = v; back += 1 }
        }

        // 1. Background snow: falls on the desktop, behind every window.
        if back > 0 { cmds.append(.flakes(0, back)) }
        if !p.groundOnTop { addGrounds(sim, hp, &off) }

        // 2. Windows, back to front: cut a hole where each window is (hiding the background
        //    snow and the piles of windows behind it), then draw the snow sitting on top of it.
        if piles.count == boxes.count {
            for wi in stride(from: boxes.count - 1, through: 0, by: -1) {
                let b = boxes[wi]
                cmds.append(.cut(SIMD4(b.minX, b.minY, b.maxX, b.maxY)))
                let pl = piles[wi]
                if pl.maxH > 0.05 && !b.roofed {
                    (hp + off).update(from: pl.h, count: pl.n)
                    let params = PileParams(x0: b.minX, baseY: b.minY, colW: pl.colW, width: pl.width,
                                            offset: UInt32(off), n: UInt32(pl.n), cornerR: min(Pile.cornerR, pl.width * 0.25),
                                            wet: sim.wetness)
                    cmds.append(.pile(params, SIMD4(b.minX - 2, b.minY - pl.maxH - 3, b.maxX + 2, b.minY + Pile.cornerR)))
                    off += pl.n
                }
                if let list = ballsOnWindow[b.id] { addBallGroup(list, sim) }   // snowmen standing on this window
            }
        }

        // 3. Everything in front of the apps: the "snow over apps" share, the same for every window.
        if p.groundOnTop { addGrounds(sim, hp, &off) }
        if front < count { cmds.append(.flakes(front, count - front)) }
        addBallGroup(freeBalls, sim)             // snowballs in your hand or in the air
        if !sim.drops.isEmpty {
            let s = points.count
            for d in sim.drops {
                let a = min(1, d.life / 0.4) * 0.75
                points.append(PV(x: d.x, y: d.y, radius: 1.1, soft: 0.5, r: 0.72, g: 0.84, b: 1.0, a: a))
                points.append(PV(x: d.x, y: d.y - 2.2, radius: 0.8, soft: 0.7, r: 0.72, g: 0.84, b: 1.0, a: a * 0.5))
            }
            cmds.append(.points(s, points.count - s))
        }

        if !points.isEmpty, let pb = FrameBuffers.ensure(&fb.points, points.count * MemoryLayout<PV>.stride, device) {
            points.withUnsafeBytes { pb.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        if !sprites.isEmpty, let sb = FrameBuffers.ensure(&fb.sprites, sprites.count * MemoryLayout<SV>.stride, device) {
            sprites.withUnsafeBytes { sb.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        if !ballVerts.isEmpty, let bb = FrameBuffers.ensure(&fb.balls, ballVerts.count * MemoryLayout<SIMD4<Float>>.stride, device) {
            ballVerts.withUnsafeBytes { bb.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
    }

    // MARK: Snowballs and snowmen

    /// Groups snowballs by what they stand on, so windows in front still hide them.
    private func groupBalls(_ sim: Simulation) {
        ballsOnWindow.removeAll(keepingCapacity: true)
        groundBalls.removeAll(keepingCapacity: true)
        freeBalls.removeAll(keepingCapacity: true)
        let balls = sim.balls
        if balls.isEmpty { return }
        for (i, b) in balls.enumerated() {
            var root = b
            var k = 0
            while root.state == .stacked, k < 5, let j = balls.firstIndex(where: { $0.id == root.below }) {
                root = balls[j]
                k += 1
            }
            if root.state == .resting {
                if root.onWindow != 0 { ballsOnWindow[root.onWindow, default: []].append(i) } else { groundBalls.append(i) }
            } else {
                freeBalls.append(i)
            }
        }
    }

    private func addBallGroup(_ idx: [Int], _ sim: Simulation) {
        if idx.isEmpty { return }
        let balls = sim.balls
        let sc = sim.ballScale
        let order = idx.sorted { balls[$0].y > balls[$1].y }   // bottom ball first
        let s = ballVerts.count
        for i in order {
            let b = balls[i]
            ballVerts.append(SIMD4(b.x, b.y, b.r * sc, 1))
        }
        cmds.append(.balls(s, ballVerts.count - s))
        // Faces, scarves, buttons and arms on every stack of two or three balls.
        let ps = points.count
        for i in order where balls[i].state == .resting {
            var chain = [i]
            var k = i
            for _ in 0..<3 {
                let id = balls[k].id
                guard let up = balls.firstIndex(where: { $0.state == .stacked && $0.below == id }) else { break }
                chain.append(up)
                k = up
            }
            if chain.count >= 2 { addSnowman(chain.map { balls[$0] }, scale: sc) }
        }
        if points.count > ps { cmds.append(.points(ps, points.count - ps)) }
    }

    private func addSnowman(_ st: [SnowBall], scale sc: Float) {
        let head = st[st.count - 1], body = st[st.count - 2]
        let hx = head.x, hy = head.y, rh = head.r * sc
        let bx = body.x, by = body.y, rb = body.r * sc
        if rh < 1.5 { return }
        typealias RGB = (Float, Float, Float)
        let coal: RGB = (0.13, 0.14, 0.18)
        let carrot: RGB = (1.0, 0.55, 0.15)
        let wood: RGB = (0.45, 0.30, 0.18)
        func dot(_ x: Float, _ y: Float, _ r: Float, _ c: RGB, _ soft: Float = 0.3) {
            points.append(PV(x: x, y: y, radius: max(0.7, r), soft: soft, r: c.0, g: c.1, b: c.2, a: 1))
        }
        // Simple stick arms
        for side: Float in [-1, 1] {
            let x0 = bx + side * 0.85 * rb, y0 = by - 0.15 * rb
            let x1 = bx + side * 1.6 * rb, y1 = by - 0.65 * rb
            for k in 0...6 {
                let t = Float(k) / 6
                dot(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t, 0.06 * rb + 0.25, wood)
            }
        }
        // Two buttons
        dot(bx, by - 0.22 * rb, 0.1 * rb, coal)
        dot(bx, by + 0.18 * rb, 0.1 * rb, coal)
        // Dot eyes and a carrot nose
        dot(hx - 0.28 * rh, hy - 0.12 * rh, 0.12 * rh, coal)
        dot(hx + 0.28 * rh, hy - 0.12 * rh, 0.12 * rh, coal)
        for k in 0..<4 {
            let t = Float(k) / 3
            dot(hx + 0.02 * rh + t * 0.55 * rh, hy + 0.16 * rh, (0.14 - 0.09 * t) * rh, carrot, 0.25)
        }
    }

    private func addGrounds(_ sim: Simulation, _ hp: UnsafeMutablePointer<Float>, _ off: inout Int) {
        for g in sim.grounds {
            let dst = hp + off
            dst.update(from: g.h, count: g.n)
            let pl = g.plow
            let mh = pl.moundHeight
            if pl.active && mh > 0 {
                // The mound of snow being pushed in front of the blade.
                let mw = mh * 1.8 + 4
                let xa = pl.dir > 0 ? pl.x - 12 : pl.x - mw
                let xb = pl.dir > 0 ? pl.x + mw : pl.x + 12
                let c0 = max(0, Int((xa - g.x0) * g.invColW))
                let c1 = min(g.n - 1, Int((xb - g.x0) * g.invColW))
                if c0 <= c1 {
                    for c in c0...c1 {
                        let xc = g.x0 + (Float(c) + 0.5) * g.colW
                        let d = (xc - pl.x) * pl.dir
                        if d < -12 || d > mw { continue }
                        let k = d < 0 ? 1 : 1 - (d / mw) * (d / mw)
                        let m = mh * k * (0.94 + 0.06 * fastSin(xc * 0.9))
                        if m > dst[c] { dst[c] = m }
                    }
                }
            }
            cmds.append(.pile(PileParams(x0: g.x0, baseY: g.bottom, colW: g.colW, width: g.width,
                                         offset: UInt32(off), n: UInt32(g.n), cornerR: 0, wet: sim.wetness),
                              SIMD4(g.x0, g.bottom - 200, g.x0 + g.width, g.bottom)))
            off += g.n
            if pl.active { addPlow(pl, g, time: sim.time, alpha: sim.airAlpha) }
        }
        addBallGroup(groundBalls, sim)          // snowmen on the snowbank
        if !sim.puffs.isEmpty {
            let s = points.count
            for f in sim.puffs {
                let k = f.life / f.maxLife
                points.append(PV(x: f.x, y: f.y, radius: f.r0 + (1 - k) * 5, soft: 1, r: 0.78, g: 0.8, b: 0.86, a: 0.32 * k * sim.airAlpha))
            }
            cmds.append(.points(s, points.count - s))
        }
    }

    private func addPlow(_ pl: Plow, _ g: Ground, time: Float, alpha: Float) {
        let frames = Float(Art.plowFrames)
        let f = Float(Int(pl.dist / 1.6) % Art.plowFrames)
        var u0 = f / frames, u1 = (f + 1) / frames
        if pl.dir < 0 { swap(&u0, &u1) }
        let bounce = fastSin(pl.dist * 0.35) * 0.35
        let maxY = g.bottom - Plow.leave + 1.0 + bounce
        let minY = maxY - Plow.height
        let minX = pl.spriteMinX
        let maxX = minX + Plow.width
        let s = sprites.count
        sprites.append(SV(x: minX, y: minY, u: u0, v: 0, alpha: alpha))
        sprites.append(SV(x: maxX, y: minY, u: u1, v: 0, alpha: alpha))
        sprites.append(SV(x: minX, y: maxY, u: u0, v: 1, alpha: alpha))
        sprites.append(SV(x: maxX, y: minY, u: u1, v: 0, alpha: alpha))
        sprites.append(SV(x: maxX, y: maxY, u: u1, v: 1, alpha: alpha))
        sprites.append(SV(x: minX, y: maxY, u: u0, v: 1, alpha: alpha))
        cmds.append(.sprite(s, 6))

        // Flashing beacon + headlight glow.
        let local = { (lx: Float, ly: Float) -> (Float, Float) in
            (minX + (pl.dir > 0 ? lx : Plow.width - lx), maxY - ly)
        }
        let flash = max(0, fastSin(time * 9))
        let (bx, by) = local(30, 49.3)
        let (hx, hy) = local(56.2, 22.5)
        let ps = points.count
        points.append(PV(x: bx, y: by, radius: 10, soft: 1, r: 1, g: 0.55, b: 0.12, a: 0.55 * flash * alpha))
        points.append(PV(x: bx, y: by, radius: 2.0, soft: 0.5, r: 1, g: 0.78, b: 0.35, a: (0.35 + 0.65 * flash) * alpha))
        points.append(PV(x: hx + pl.dir * 2, y: hy, radius: 6, soft: 1, r: 1, g: 0.95, b: 0.7, a: 0.45 * alpha))
        cmds.append(.points(ps, points.count - ps))
    }
}

final class Renderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pilePSO: MTLRenderPipelineState
    private let cutPSO: MTLRenderPipelineState
    private let flakePSO: MTLRenderPipelineState
    private let pointPSO: MTLRenderPipelineState
    private let spritePSO: MTLRenderPipelineState
    private let ballPSO: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let plowTex: MTLTexture
    private let inflight = DispatchSemaphore(value: 3)
    private let ring = [FrameBuffers(), FrameBuffers(), FrameBuffers()]
    private var ringIndex = 0
    let builder = FrameBuilder()

    init() throws {
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue() else {
            throw NSError(domain: "Snowfall", code: 1, userInfo: [NSLocalizedDescriptionKey: "Metal is not available on this Mac."])
        }
        device = dev
        queue = q
        let lib = try dev.makeLibrary(source: Shaders.source, options: nil)

        func pipeline(_ vs: String, _ fs: String, blend: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs)
            d.fragmentFunction = lib.makeFunction(name: fs)
            let ca = d.colorAttachments[0]!
            ca.pixelFormat = .bgra8Unorm
            if blend {
                ca.isBlendingEnabled = true
                ca.rgbBlendOperation = .add
                ca.alphaBlendOperation = .add
                ca.sourceRGBBlendFactor = .one
                ca.sourceAlphaBlendFactor = .one
                ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
                ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try dev.makeRenderPipelineState(descriptor: d)
        }
        pilePSO = try pipeline("pile_vs", "color_fs", blend: true)
        cutPSO = try pipeline("rect_vs", "color_fs", blend: false)
        flakePSO = try pipeline("flake_vs", "flake_fs", blend: true)
        pointPSO = try pipeline("point_vs", "point_fs", blend: true)
        spritePSO = try pipeline("sprite_vs", "sprite_fs", blend: true)
        ballPSO = try pipeline("ball_vs", "ball_fs", blend: true)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        guard let smp = dev.makeSamplerState(descriptor: sd) else {
            throw NSError(domain: "Snowfall", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create sampler."])
        }
        sampler = smp

        let atlas = Art.plowAtlas(scale: 3)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: atlas.width, height: atlas.height, mipmapped: false)
        td.usage = .shaderRead
        guard let tex = dev.makeTexture(descriptor: td) else {
            throw NSError(domain: "Snowfall", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create texture."])
        }
        atlas.data.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, atlas.width, atlas.height), mipmapLevel: 0,
                        withBytes: raw.baseAddress!, bytesPerRow: atlas.width * 4)
        }
        plowTex = tex
    }

    /// Frees the per-frame GPU buffers (after any frame still on the GPU has finished).
    /// They are recreated on the next frame.
    func releaseBuffers() {
        for _ in 0..<ring.count { inflight.wait() }
        for fb in ring {
            fb.heights = nil
            fb.flakes = nil
            fb.points = nil
            fb.sprites = nil
            fb.balls = nil
        }
        for _ in 0..<ring.count { inflight.signal() }
    }

    private static func completion(_ sem: DispatchSemaphore) -> MTLCommandBufferHandler {
        return { _ in sem.signal() }
    }

    func render(sim: Simulation, p: SnowParams, overlays: [Overlay]) {
        if overlays.isEmpty { return }
        if inflight.wait(timeout: .now() + .milliseconds(30)) == .timedOut { return }
        let fb = ring[ringIndex]
        ringIndex = (ringIndex + 1) % ring.count
        builder.build(sim: sim, p: p, fb: fb, device: device)
        guard let cmd = queue.makeCommandBuffer() else { inflight.signal(); return }
        cmd.addCompletedHandler(Self.completion(inflight))
        for ov in overlays {
            guard let drawable = ov.view.metalLayer.nextDrawable() else { continue }
            encode(cmd, target: drawable.texture, rect: ov.quartzRect, scale: Float(ov.view.metalLayer.contentsScale), fb: fb)
            cmd.present(drawable)
        }
        cmd.commit()
    }

    #if SNOWFALL_DEV
    /// Development only: renders one frame for a screen into an offscreen image (1 px per point).
    func snapshot(sim: Simulation, p: SnowParams, rect: CGRect) -> CGImage? {
        let fb = FrameBuffers()
        builder.build(sim: sim, p: p, fb: fb, device: device)
        let w = Int(rect.width), h = Int(rect.height)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: td), let cmd = queue.makeCommandBuffer() else { return nil }
        encode(cmd, target: tex, rect: rect, scale: 1, fb: fb)
        cmd.commit()
        cmd.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    #endif

    private func encode(_ cmd: MTLCommandBuffer, target: MTLTexture, rect: CGRect, scale: Float, fb: FrameBuffers) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: rp) else { return }
        var u = Uniforms(origin: SIMD2(Float(rect.minX), Float(rect.minY)),
                         size: SIMD2(Float(rect.width), Float(rect.height)),
                         scale: scale)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: kUniforms)
        if let b = fb.heights { enc.setVertexBuffer(b, offset: 0, index: kHeights) }
        if let b = fb.flakes { enc.setVertexBuffer(b, offset: 0, index: kFlakes) }
        if let b = fb.points { enc.setVertexBuffer(b, offset: 0, index: kPoints) }
        if let b = fb.sprites { enc.setVertexBuffer(b, offset: 0, index: kSprites) }
        if let b = fb.balls { enc.setVertexBuffer(b, offset: 0, index: kBalls) }

        let sx0 = Float(rect.minX), sy0 = Float(rect.minY), sx1 = Float(rect.maxX), sy1 = Float(rect.maxY)
        var current: ObjectIdentifier?
        func use(_ s: MTLRenderPipelineState) {
            let id = ObjectIdentifier(s)
            if current != id { enc.setRenderPipelineState(s); current = id }
        }
        for c in builder.cmds {
            switch c {
            case let .cut(r):
                if r.z <= sx0 || r.x >= sx1 || r.w <= sy0 || r.y >= sy1 { continue }
                use(cutPSO)
                var rr = r
                enc.setVertexBytes(&rr, length: MemoryLayout<SIMD4<Float>>.stride, index: kParams)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            case let .pile(params, b):
                if b.z <= sx0 || b.x >= sx1 || b.w <= sy0 || b.y >= sy1 { continue }
                use(pilePSO)
                var pp = params
                enc.setVertexBytes(&pp, length: MemoryLayout<PileParams>.stride, index: kParams)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Int(params.n) * 24)
            case let .flakes(s, n):
                use(flakePSO)
                enc.drawPrimitives(type: .point, vertexStart: s, vertexCount: n)
            case let .points(s, n):
                use(pointPSO)
                enc.drawPrimitives(type: .point, vertexStart: s, vertexCount: n)
            case let .balls(s, n):
                use(ballPSO)
                enc.drawPrimitives(type: .point, vertexStart: s, vertexCount: n)
            case let .sprite(s, n):
                use(spritePSO)
                enc.setFragmentTexture(plowTex, index: 0)
                enc.setFragmentSamplerState(sampler, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: s, vertexCount: n)
            }
        }
        enc.endEncoding()
    }
}
