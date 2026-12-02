import AppKit

enum Art {
    static let plowFrames = 6

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    // MARK: - Menu bar tree

    /// A little Christmas tree. Template image, so macOS tints it white on a dark
    /// menu bar (and dark on a light one) like every other menu bar icon.
    static func menuBarIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            starPath(center: CGPoint(x: 9, y: 15.9), outer: 2.1, inner: 0.9).fill()
            let tiers: [(CGFloat, CGFloat, CGFloat)] = [(14.4, 10.2, 3.5), (11.9, 6.9, 5.3), (9.1, 3.6, 7.3)]
            for (top, bottom, hw) in tiers {
                let p = NSBezierPath()
                p.move(to: CGPoint(x: 9, y: top))
                p.line(to: CGPoint(x: 9 + hw, y: bottom))
                p.curve(to: CGPoint(x: 9 - hw, y: bottom),
                        controlPoint1: CGPoint(x: 9 + hw * 0.4, y: bottom - 0.9),
                        controlPoint2: CGPoint(x: 9 - hw * 0.4, y: bottom - 0.9))
                p.close()
                p.fill()
            }
            NSBezierPath(roundedRect: NSRect(x: 7.8, y: 0.8, width: 2.4, height: 3.2), xRadius: 0.4, yRadius: 0.4).fill()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Snowfall"
        return img
    }

    static func starPath(center c: CGPoint, outer: CGFloat, inner: CGFloat, points: Int = 5) -> NSBezierPath {
        let p = NSBezierPath()
        for i in 0..<(points * 2) {
            let r = i % 2 == 0 ? outer : inner
            let a = CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(points)
            let pt = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
            if i == 0 { p.move(to: pt) } else { p.line(to: pt) }
        }
        p.close()
        return p
    }

    // MARK: - Snowplow sprite

    /// All animation frames side by side, premultiplied RGBA, top row first.
    static func plowAtlas(scale: CGFloat) -> (data: [UInt8], width: Int, height: Int) {
        let fw = Int(CGFloat(Plow.width) * scale), fh = Int(CGFloat(Plow.height) * scale)
        let W = fw * plowFrames, H = fh
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for f in 0..<plowFrames {
            ctx.saveGState()
            ctx.translateBy(x: CGFloat(f * fw), y: 0)
            ctx.scaleBy(x: scale, y: scale)
            ctx.clip(to: CGRect(x: 0, y: 0, width: CGFloat(Plow.width), height: CGFloat(Plow.height)))
            drawPlow(frame: f)
            ctx.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        let ptr = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (Array(UnsafeBufferPointer(start: ptr, count: W * H * 4)), W, H)
    }

    /// The plow, facing right, in an 84 x 50 pt box (y up, tracks on y = 0).
    static func drawPlow(frame f: Int) {
        let yellow = rgb(0.99, 0.77, 0.15)
        let yellowLight = rgb(1.0, 0.86, 0.36)
        let yellowDark = rgb(0.88, 0.58, 0.07)
        let ink = rgb(0.30, 0.19, 0.06)
        let dark = rgb(0.17, 0.18, 0.21)
        let metal = rgb(0.32, 0.34, 0.39)

        // Exhaust pipe
        metal.setFill()
        NSBezierPath(roundedRect: NSRect(x: 8.6, y: 25, width: 2.8, height: 11.5), xRadius: 0.9, yRadius: 0.9).fill()
        dark.setFill()
        NSBezierPath(rect: NSRect(x: 8.2, y: 35.4, width: 3.6, height: 1.4)).fill()

        // Plow arms
        metal.setFill()
        NSBezierPath(roundedRect: NSRect(x: 53, y: 8.5, width: 13, height: 3.2), xRadius: 1, yRadius: 1).fill()
        NSBezierPath(roundedRect: NSRect(x: 53, y: 17, width: 13, height: 3.2), xRadius: 1, yRadius: 1).fill()
        let piston = NSBezierPath()
        piston.lineWidth = 2.2
        piston.lineCapStyle = .round
        piston.move(to: CGPoint(x: 50, y: 27))
        piston.line(to: CGPoint(x: 64, y: 19))
        metal.setStroke()
        piston.stroke()

        // Body
        let body = NSBezierPath(roundedRect: NSRect(x: 4, y: 11, width: 52, height: 16.5), xRadius: 3.2, yRadius: 3.2)
        NSGradient(starting: yellowLight, ending: yellow)!.draw(in: body, angle: -90)
        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        yellowDark.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 11, width: 60, height: 4.5)).fill()
        dark.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 19.6, width: 60, height: 1.5)).fill()
        for k in 0..<6 {
            yellow.setFill()
            NSBezierPath(rect: NSRect(x: 9 + CGFloat(k) * 7, y: 19.6, width: 3.2, height: 1.5)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        ink.setStroke()
        body.lineWidth = 0.8
        body.stroke()

        // Headlight
        rgb(1, 0.97, 0.78).setFill()
        NSBezierPath(ovalIn: NSRect(x: 53.6, y: 21, width: 3.4, height: 3.2)).fill()

        // Cabin with slanted windshield
        let cabin = NSBezierPath()
        cabin.move(to: CGPoint(x: 15, y: 27))
        cabin.line(to: CGPoint(x: 15, y: 44))
        cabin.line(to: CGPoint(x: 39.5, y: 44))
        cabin.line(to: CGPoint(x: 47, y: 27))
        cabin.close()
        NSGradient(starting: yellowLight, ending: yellow)!.draw(in: cabin, angle: -90)
        cabin.lineWidth = 0.8
        ink.setStroke()
        cabin.stroke()

        let glass = NSBezierPath()
        glass.move(to: CGPoint(x: 18.2, y: 30))
        glass.line(to: CGPoint(x: 18.2, y: 41))
        glass.line(to: CGPoint(x: 37.7, y: 41))
        glass.line(to: CGPoint(x: 42.6, y: 30))
        glass.close()
        NSGradient(starting: rgb(0.70, 0.89, 0.99), ending: rgb(0.33, 0.62, 0.86))!.draw(in: glass, angle: -90)
        NSGraphicsContext.saveGraphicsState()
        glass.addClip()
        rgb(1, 1, 1, 0.55).setFill()
        let glint = NSBezierPath()
        glint.move(to: CGPoint(x: 24, y: 41)); glint.line(to: CGPoint(x: 28, y: 41))
        glint.line(to: CGPoint(x: 23, y: 30)); glint.line(to: CGPoint(x: 19, y: 30)); glint.close()
        glint.fill()
        NSGraphicsContext.restoreGraphicsState()
        ink.setStroke()
        glass.lineWidth = 0.7
        glass.stroke()

        // Roof, snow on the roof, beacon base
        let roof = NSBezierPath(roundedRect: NSRect(x: 13.2, y: 43.2, width: 29, height: 3.2), xRadius: 1.4, yRadius: 1.4)
        yellowDark.setFill(); roof.fill()
        ink.setStroke(); roof.lineWidth = 0.7; roof.stroke()
        let cap = NSBezierPath()
        cap.move(to: CGPoint(x: 13.4, y: 46))
        cap.curve(to: CGPoint(x: 26, y: 46.3), controlPoint1: CGPoint(x: 16, y: 49), controlPoint2: CGPoint(x: 22, y: 48.6))
        cap.line(to: CGPoint(x: 34.5, y: 46.3))
        cap.curve(to: CGPoint(x: 42.2, y: 46), controlPoint1: CGPoint(x: 38, y: 48.4), controlPoint2: CGPoint(x: 41, y: 48))
        cap.close()
        rgb(0.98, 0.99, 1).setFill(); cap.fill()
        dark.setFill()
        NSBezierPath(roundedRect: NSRect(x: 27.8, y: 46.2, width: 4.4, height: 1.8), xRadius: 0.5, yRadius: 0.5).fill()
        rgb(1, 0.5, 0.1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 28.3, y: 47.4, width: 3.4, height: 3.2)).fill()

        // Track
        let track = NSBezierPath(roundedRect: NSRect(x: 5, y: 0.4, width: 50, height: 12.4), xRadius: 6.2, yRadius: 6.2)
        dark.setFill(); track.fill()
        let phase = CGFloat(f) / CGFloat(plowFrames) * 4
        rgb(0.36, 0.37, 0.42).setFill()
        for k in -1..<14 {
            let xb = 9 + CGFloat(k) * 4 - phase
            if xb > 8 && xb < 51 { NSBezierPath(rect: NSRect(x: xb, y: 0.4, width: 1.6, height: 1.3)).fill() }
            let xt = 9 + CGFloat(k) * 4 + phase
            if xt > 8 && xt < 51 { NSBezierPath(rect: NSRect(x: xt, y: 11.5, width: 1.6, height: 1.3)).fill() }
        }

        // Wheels with turning spokes
        let angle = -CGFloat(f) * (2 * .pi / 3) / CGFloat(plowFrames)
        for cx in [12.0, 23.8, 35.6, 47.4] as [CGFloat] {
            let c = CGPoint(x: cx, y: 6.6)
            let wheel = NSBezierPath(ovalIn: NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9))
            rgb(0.80, 0.82, 0.86).setFill(); wheel.fill()
            rgb(0.45, 0.47, 0.52).setStroke(); wheel.lineWidth = 0.8; wheel.stroke()
            let sp = NSBezierPath()
            sp.lineWidth = 1.0
            sp.lineCapStyle = .round
            for s in 0..<3 {
                let a = angle + CGFloat(s) * 2 * .pi / 3
                sp.move(to: c)
                sp.line(to: CGPoint(x: c.x + cos(a) * 3.4, y: c.y + sin(a) * 3.4))
            }
            sp.stroke()
            metal.setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - 1.5, y: c.y - 1.5, width: 3, height: 3)).fill()
        }

        // Blade (curved moldboard)
        let blade = NSBezierPath()
        blade.move(to: CGPoint(x: 63, y: 0.3))
        blade.line(to: CGPoint(x: 81.5, y: 0.3))
        blade.curve(to: CGPoint(x: 77, y: 28), controlPoint1: CGPoint(x: 73, y: 6), controlPoint2: CGPoint(x: 70.5, y: 19))
        blade.line(to: CGPoint(x: 71, y: 28))
        blade.curve(to: CGPoint(x: 63, y: 0.3), controlPoint1: CGPoint(x: 66, y: 18), controlPoint2: CGPoint(x: 64.5, y: 8))
        blade.close()
        NSGradient(starting: rgb(0.93, 0.36, 0.20), ending: rgb(0.78, 0.22, 0.12))!.draw(in: blade, angle: 0)
        NSGraphicsContext.saveGraphicsState()
        blade.addClip()
        rgb(0.25, 0.26, 0.30).setFill()
        NSBezierPath(rect: NSRect(x: 60, y: 0, width: 25, height: 2.2)).fill()
        rgb(1, 1, 1, 0.28).setFill()
        NSBezierPath(rect: NSRect(x: 60, y: 24.5, width: 25, height: 1.2)).fill()
        NSGraphicsContext.restoreGraphicsState()
        rgb(0.42, 0.10, 0.05).setStroke()
        blade.lineWidth = 0.8
        blade.stroke()
    }

    // MARK: - App icon

    static func appIcon(size S: CGFloat) -> CGImage {
        let px = Int(S)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        drawAppIcon(S)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    private static func drawAppIcon(_ S: CGFloat) {
        let inset = S * 0.0977
        let side = S - inset * 2
        let rect = NSRect(x: inset, y: inset * 1.15, width: side, height: side)
        let shape = NSBezierPath(roundedRect: rect, xRadius: side * 0.2237, yRadius: side * 0.2237)

        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor(white: 0, alpha: 0.35)
        sh.shadowBlurRadius = S * 0.025
        sh.shadowOffset = NSSize(width: 0, height: -S * 0.01)
        sh.set()
        rgb(0.10, 0.14, 0.38).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSGradient(colors: [rgb(0.47, 0.55, 0.90), rgb(0.22, 0.28, 0.66), rgb(0.07, 0.10, 0.30)],
                   atLocations: [0, 0.45, 1], colorSpace: .sRGB)!.draw(in: rect, angle: 90)

        var r = FastRNG(seed: 42)
        for _ in 0..<38 {
            let x = rect.minX + CGFloat(r.f()) * side
            let y = rect.minY + side * 0.35 + CGFloat(r.f()) * side * 0.65
            let d = S * (0.004 + 0.008 * CGFloat(r.f()))
            NSColor(white: 1, alpha: 0.35 + 0.5 * CGFloat(r.f())).setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: y, width: d, height: d)).fill()
        }
        // Moon
        let moonRect = NSRect(x: rect.maxX - side * 0.30, y: rect.maxY - side * 0.28, width: side * 0.13, height: side * 0.13)
        NSGraphicsContext.saveGraphicsState()
        let bite = NSBezierPath(rect: rect)
        bite.appendOval(in: moonRect.offsetBy(dx: side * 0.035, dy: side * 0.02))
        bite.windingRule = .evenOdd
        bite.addClip()
        rgb(1, 0.93, 0.70).setFill()
        NSBezierPath(ovalIn: moonRect).fill()
        NSGraphicsContext.restoreGraphicsState()

        // Snow hills
        let back = NSBezierPath(ovalIn: NSRect(x: rect.minX - side * 0.35, y: rect.minY - side * 0.62, width: side * 1.2, height: side * 0.95))
        rgb(0.80, 0.86, 0.97).setFill(); back.fill()
        let hill = NSBezierPath(ovalIn: NSRect(x: rect.minX + side * 0.05, y: rect.minY - side * 0.70, width: side * 1.3, height: side * 0.98))
        NSGradient(starting: rgb(0.98, 0.99, 1), ending: rgb(0.80, 0.87, 0.97))!.draw(in: hill, angle: -90)

        // Tree
        let cx = rect.midX + side * 0.02
        let baseY = rect.minY + side * 0.25
        let tiers: [(CGFloat, CGFloat, CGFloat)] = [(0.74, 0.50, 0.15), (0.62, 0.36, 0.22), (0.49, 0.20, 0.30)]
        for (top, bottom, hw) in tiers.reversed() {
            let t = rect.minY + side * top, b = rect.minY + side * bottom, w = side * hw
            let p = NSBezierPath()
            p.move(to: CGPoint(x: cx, y: t))
            p.line(to: CGPoint(x: cx + w, y: b))
            p.curve(to: CGPoint(x: cx - w, y: b), controlPoint1: CGPoint(x: cx + w * 0.4, y: b - side * 0.035), controlPoint2: CGPoint(x: cx - w * 0.4, y: b - side * 0.035))
            p.close()
            NSGradient(starting: rgb(1, 1, 1), ending: rgb(0.82, 0.88, 0.98))!.draw(in: p, angle: 0)
        }
        _ = baseY
        // Lights on the tree
        var lr = FastRNG(seed: 7)
        let lightColors = [rgb(1, 0.82, 0.35), rgb(1, 0.55, 0.45), rgb(0.55, 0.85, 1)]
        for i in 0..<14 {
            let ty = 0.24 + CGFloat(lr.f()) * 0.46
            let spread = (0.74 - ty) / 0.54 * 0.26
            let x = cx + (CGFloat(lr.f()) * 2 - 1) * side * spread * 0.85
            let y = rect.minY + side * ty
            let d = side * 0.022
            lightColors[i % 3].setFill()
            NSBezierPath(ovalIn: NSRect(x: x - d / 2, y: y - d / 2, width: d, height: d)).fill()
        }
        // Star with glow
        let starC = CGPoint(x: cx, y: rect.minY + side * 0.775)
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = rgb(1, 0.85, 0.3, 0.9)
        glow.shadowBlurRadius = side * 0.05
        glow.set()
        rgb(1, 0.86, 0.33).setFill()
        starPath(center: starC, outer: side * 0.07, inner: side * 0.03).fill()
        NSGraphicsContext.restoreGraphicsState()

        // Falling snow
        var sr = FastRNG(seed: 99)
        for _ in 0..<26 {
            let x = rect.minX + CGFloat(sr.f()) * side
            let y = rect.minY + side * 0.2 + CGFloat(sr.f()) * side * 0.75
            let d = S * (0.008 + 0.014 * CGFloat(sr.f()))
            NSColor(white: 1, alpha: 0.9).setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: y, width: d, height: d)).fill()
        }

        // A tiny snowplow on the hill
        if S >= 64, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            let k = side * 0.19 / CGFloat(Plow.width)
            ctx.translateBy(x: rect.minX + side * 0.08, y: rect.minY + side * 0.085)
            ctx.rotate(by: 0.12)
            ctx.scaleBy(x: k, y: k)
            drawPlow(frame: 0)
            ctx.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    static func appIconImage(points: CGFloat) -> NSImage {
        NSImage(cgImage: appIcon(size: points * 2), size: NSSize(width: points, height: points))
    }

    // MARK: - Build helpers

    static func writePNG(_ img: CGImage, to path: String) {
        let rep = NSBitmapImageRep(cgImage: img)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    static func writeIconset(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let entries: [(String, CGFloat)] = [
            ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
            ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
            ("icon_512x512", 512), ("icon_512x512@2x", 1024),
        ]
        for (name, size) in entries { writePNG(appIcon(size: size), to: "\(dir)/\(name).png") }
    }

    /// Decoration for the bottom-left corner of the installer window (2x resolution).
    static func writeInstallerBackground(to path: String) {
        let W = 1240, H = 836
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ctx.scaleBy(x: 2, y: 2)
        let drift = NSBezierPath(ovalIn: NSRect(x: -120, y: -95, width: 420, height: 150))
        rgb(0.84, 0.89, 0.98).setFill(); drift.fill()
        let drift2 = NSBezierPath(ovalIn: NSRect(x: -60, y: -110, width: 300, height: 150))
        rgb(0.95, 0.97, 1).setFill(); drift2.fill()
        let cx: CGFloat = 92
        for (top, bottom, hw) in [(150.0, 105.0, 26.0), (122.0, 74.0, 38.0), (94.0, 38.0, 52.0)] as [(CGFloat, CGFloat, CGFloat)] {
            let p = NSBezierPath()
            p.move(to: CGPoint(x: cx, y: top))
            p.line(to: CGPoint(x: cx + hw, y: bottom))
            p.curve(to: CGPoint(x: cx - hw, y: bottom), controlPoint1: CGPoint(x: cx + hw * 0.4, y: bottom - 7), controlPoint2: CGPoint(x: cx - hw * 0.4, y: bottom - 7))
            p.close()
            NSGradient(starting: rgb(0.36, 0.47, 0.85), ending: rgb(0.20, 0.28, 0.62))!.draw(in: p, angle: -90)
        }
        rgb(1, 0.80, 0.25).setFill()
        starPath(center: CGPoint(x: cx, y: 156), outer: 11, inner: 4.6).fill()
        var r = FastRNG(seed: 5)
        for _ in 0..<40 {
            let x = CGFloat(r.f()) * 200, y = 30 + CGFloat(r.f()) * 260
            let d = 2 + CGFloat(r.f()) * 3.5
            rgb(0.55, 0.65, 0.92, 0.5).setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: y, width: d, height: d)).fill()
        }
        ctx.saveGState()
        ctx.translateBy(x: 150, y: 8)
        ctx.scaleBy(x: 0.9, y: 0.9)
        drawPlow(frame: 0)
        ctx.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        writePNG(ctx.makeImage()!, to: path)
    }
}
