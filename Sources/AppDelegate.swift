import AppKit
import SwiftUI
import Combine
import QuartzCore
import Metal

/// A transparent, click-through view backed by a Metal layer.
final class MetalOverlayView: NSView {
    let metalLayer = CAMetalLayer()

    init(frame: NSRect, device: MTLDevice) {
        super.init(frame: frame)
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = CGColor.clear
        metalLayer.maximumDrawableCount = 3
        layer = metalLayer
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func updateDrawableSize() {
        let s = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        metalLayer.contentsScale = s
        metalLayer.drawableSize = CGSize(width: max(1, bounds.width * s), height: max(1, bounds.height * s))
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateDrawableSize() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); updateDrawableSize() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); updateDrawableSize() }
    /// 0 = pressed, 1 = dragged, 2 = released. Only called while the overlay accepts the mouse
    /// (which it does only while the cursor is over snow and "Play with snow" is on).
    var onPointer: ((Int) -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? { onPointer == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPointer?(0) }
    override func mouseDragged(with event: NSEvent) { onPointer?(1) }
    override func mouseUp(with event: NSEvent) { onPointer?(2) }

    /// Scrolling and other buttons are meant for the app behind the snow.
    var onPassThrough: (() -> Void)?
    override func scrollWheel(with event: NSEvent) { onPassThrough?() }
    override func rightMouseDown(with event: NSEvent) { onPassThrough?() }
    override func otherMouseDown(with event: NSEvent) { onPassThrough?() }
}

/// A non-activating panel: clicking snow never takes focus away from the app you are using.
final class OverlayWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class Overlay {
    let window: OverlayWindow
    let view: MetalOverlayView
    let quartzRect: CGRect
    let id: CGDirectDisplayID

    init(window: OverlayWindow, view: MetalOverlayView, quartzRect: CGRect, id: CGDirectDisplayID) {
        self.window = window
        self.view = view
        self.quartzRect = quartzRect
        self.id = id
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var snowItem: NSMenuItem!
    private var overlays: [Overlay] = []
    private let settings = SnowSettings.shared
    private let power = PowerMonitor.shared
    private let tracker = WindowTracker()
    private let sim = Simulation()
    private var renderer: Renderer!
    private var settingsWindow: NSWindow?
    private var bag = Set<AnyCancellable>()
    private var rebuildPending = false

    // Frame loop state
    private var link: CADisplayLink?
    private var idleTimer: Timer?
    private var lastTick: CFTimeInterval = 0
    private var lastMotion: CFTimeInterval = 0
    private var lastPollRequest: CFTimeInterval = 0
    private var idleFrames = 0
    private var forceFrames = 3
    private var idleTicks = 0
    private var currentFPS: Float = 0
    private var visible = true      // at least one overlay can be seen (not a full-screen app, not locked)
    private var awake = true        // displays are on
    private var idle = false        // nothing to animate: the display link is stopped
    private var primaryHeight: CGFloat = 0
    private var capturing = false   // the overlay is taking mouse clicks (cursor over snow)
    private var cursorPushed = false
    private var passThroughUntil: CFTimeInterval = 0
    private static let passThroughSeconds: CFTimeInterval = 0.6
    private var deepSleep = false   // no snow at all: overlays, GPU buffers and window watching are gone

    #if SNOWFALL_DEV
    private var harness: DebugHarness?
    private let profiling = ProcessInfo.processInfo.environment["SNOWFALL_PROFILE"] != nil
    private var prof: (Double, Double, Double, Int) = (0, 0, 0, 0)
    private var profMax: Double = 0
    private var profSlow = 0
    private var profStart = CACurrentMediaTime()
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bid = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty { NSApp.terminate(nil); return }
        }

        do {
            renderer = try Renderer()
        } catch {
            let a = NSAlert()
            a.messageText = "Snowfall can't start"
            a.informativeText = error.localizedDescription
            a.runModal()
            NSApp.terminate(nil)
            return
        }

        setupMainMenu()
        setupStatusItem()
        rebuildOverlays()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        nc.addObserver(self, selector: #selector(occlusionChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(sleepNow), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(wakeNow), name: NSWorkspace.screensDidWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(poke), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        ws.addObserver(self, selector: #selector(poke), name: NSWorkspace.didActivateApplicationNotification, object: nil)

        settings.objectWillChange
            .sink { [weak self] in
                DispatchQueue.main.async {
                    self?.poke()
                    self?.updateMenuTitles()
                }
            }
            .store(in: &bag)
        // Pausing melts everything away over 5 seconds; letting it snow again stops the melt.
        settings.$snowing
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] on in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if on {
                        self.sim.cancelMelt()
                        self.wakeUp()
                    } else {
                        self.sim.startMelt(fadeAir: true)
                        self.poke()
                    }
                }
            }
            .store(in: &bag)
        settings.$allDisplays
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.rebuildOverlays() } }
            .store(in: &bag)
        power.$lowPower
            .removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.applyFrameRate() } }
            .store(in: &bag)
        settings.$lowPowerSlowdown
            .removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.applyFrameRate() } }
            .store(in: &bag)

        #if SNOWFALL_DEV
        if ProcessInfo.processInfo.environment["SNOWFALL_OPEN_SETTINGS"] != nil {
            openSettings()
        }
        if ProcessInfo.processInfo.environment["SNOWFALL_CYCLE_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.openSettings() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.settingsWindow?.performClose(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.settings.snowing = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 16) { self.settings.snowing = false }
        }
        harness = DebugHarness()
        if let out = ProcessInfo.processInfo.environment["SNOWFALL_SNAP_UI"] { snapUI(out) }
        #endif
    }

    // MARK: - Menus

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            b.image = Art.menuBarIcon()
            b.toolTip = "Snowfall"
        }
        let menu = NSMenu()
        menu.delegate = self

        let header = NSMenuItem(title: "Snowfall", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        snowItem = NSMenuItem(title: "Pause Snow", action: #selector(toggleSnow), keyEquivalent: "")
        snowItem.target = self
        menu.addItem(snowItem)

        let plow = NSMenuItem(title: "Call the Snowplow", action: #selector(callPlow), keyEquivalent: "")
        plow.target = self
        menu.addItem(plow)

        let shake = NSMenuItem(title: "Shake Snow Off Windows", action: #selector(shakeOff), keyEquivalent: "")
        shake.target = self
        menu.addItem(shake)

        let melt = NSMenuItem(title: "Melt All Snow", action: #selector(meltAll), keyEquivalent: "")
        melt.target = self
        menu.addItem(melt)

        menu.addItem(.separator())
        let prefs = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Snowfall", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
        updateMenuTitles()
    }

    private func setupMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Snowfall", action: #selector(quit), keyEquivalent: "q")
        appItem.submenu = appMenu
        let winItem = NSMenuItem()
        main.addItem(winItem)
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = winMenu
        NSApp.mainMenu = main
    }

    func menuWillOpen(_ menu: NSMenu) { updateMenuTitles() }

    private func updateMenuTitles() {
        snowItem?.title = settings.snowing ? "Pause Snow" : "Let It Snow"
    }

    @objc private func toggleSnow() { settings.snowing.toggle() }
    @objc private func callPlow() { wakeUp(); sim.callPlow(); poke() }
    @objc private func shakeOff() {
        if deepSleep { return }          // no snow anywhere
        sim.shakeAllWindows()
        poke()
    }
    @objc private func meltAll() {
        if deepSleep { return }          // no snow anywhere
        sim.startMelt(fadeAir: !settings.snowing)
        poke()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc func openSettings() {
        if settingsWindow == nil {
            let view = SettingsView(s: settings, power: power,
                                    callPlow: { [weak self] in self?.callPlow() },
                                    shakeOff: { [weak self] in self?.shakeOff() },
                                    meltAll: { [weak self] in self?.meltAll() })
            let host = NSHostingController(rootView: view)
            let w = NSWindow(contentViewController: host)
            w.title = "Snowfall Settings"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 500, height: 720))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Closing Settings frees it (and all of SwiftUI's memory for it); it is rebuilt when reopened.
    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, w === settingsWindow else { return }
        DispatchQueue.main.async { [weak self] in self?.settingsWindow = nil }
    }

    // MARK: - Overlays

    @objc private func screensChanged() {
        if rebuildPending { return }
        rebuildPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.rebuildPending = false
            self?.rebuildOverlays()
        }
    }

    private func destroyOverlays() {
        link?.invalidate()
        link = nil
        for o in overlays {
            o.window.orderOut(nil)
            o.window.contentView = nil
        }
        overlays.removeAll()
    }

    private func rebuildOverlays(prewarm: Bool = true) {
        destroyOverlays()
        let all = NSScreen.screens
        guard let primary = all.first else { return }
        let primaryH = primary.frame.height
        primaryHeight = primaryH
        let screens = settings.allDisplays ? all : [primary]
        var infos: [ScreenInfo] = []
        for sc in screens {
            // Everything below the menu bar: snow never covers the menu bar.
            let full = sc.frame
            let menuBar = max(0, full.maxY - sc.visibleFrame.maxY)
            let f = NSRect(x: full.minX, y: full.minY, width: full.width, height: full.height - menuBar)
            let q = CGRect(x: f.minX, y: primaryH - f.maxY, width: f.width, height: f.height)
            let id = (sc.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            infos.append(ScreenInfo(rect: q, id: id))
            if deepSleep { continue }       // no snow layer while there is no snow
            let win = OverlayWindow(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            win.hidesOnDeactivate = false
            win.becomesKeyOnlyIfNeeded = true
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.ignoresMouseEvents = true
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            win.isReleasedWhenClosed = false
            win.animationBehavior = .none
            let view = MetalOverlayView(frame: NSRect(origin: .zero, size: f.size), device: renderer.device)
            view.onPointer = { [weak self] phase in self?.handlePointer(phase) }
            view.onPassThrough = { [weak self] in self?.stepAside() }
            win.contentView = view
            win.setFrame(f, display: false)
            win.orderFrontRegardless()
            view.updateDrawableSize()
            overlays.append(Overlay(window: win, view: view, quartzRect: q, id: id))
        }
        sim.setScreens(infos, prewarm: prewarm)
        if deepSleep { return }
        visible = true
        startDisplayLink()
        poke()
    }

    // MARK: - Deep sleep (no snow anywhere)

    /// Nothing is on screen and it isn't snowing: drop the full-screen snow layer (the biggest
    /// memory user), the GPU buffers and the particle memory, and stop watching windows.
    private func enterDeepSleep() {
        guard !deepSleep else { return }
        deepSleep = true
        idle = false
        idleTimer?.invalidate()
        idleTimer = nil
        destroyOverlays()
        renderer.releaseBuffers()
        sim.compact()
        tracker.reset()
        malloc_zone_pressure_relief(nil, 0)   // hand freed pages back to macOS
        #if SNOWFALL_DEV
        FileHandle.standardError.write("DEEPSLEEP on\n".data(using: .utf8)!)
        #endif
    }

    /// Snow is needed again (snowfall resumed, or the plow was called).
    private func wakeUp() {
        if deepSleep {
            deepSleep = false
            #if SNOWFALL_DEV
            FileHandle.standardError.write("DEEPSLEEP off\n".data(using: .utf8)!)
            #endif
            rebuildOverlays(prewarm: false)    // fresh snow starts falling from the top
        } else {
            poke()
        }
    }

    // MARK: - Running, pausing, frame rate

    private func startDisplayLink() {
        link?.invalidate()
        link = nil
        currentFPS = 0
        guard let first = overlays.first else { return }
        let l = first.view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        applyFrameRate()
        updateRunState()
    }

    /// 60 fps normally; 15 fps by itself in Low Power Mode or when the battery is low.
    private func applyFrameRate() {
        let fps: Float = settings.lowPowerSlowdown && power.lowPower ? 15 : 60
        if fps != currentFPS {
            currentFPS = fps
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
        }
    }

    /// The display link only runs while the snow can be seen and something is animating.
    /// When idle, a light 10 Hz timer watches for the mouse or windows moving.
    private func updateRunState() {
        let run = visible && awake && !idle
        if !run { endPlay(); releaseMouse() }
        #if SNOWFALL_DEV
        FileHandle.standardError.write("RUNSTATE run=\(run) visible=\(visible) awake=\(awake) idle=\(idle)\n".data(using: .utf8)!)
        #endif
        link?.isPaused = !run
        if visible && awake && idle {
            if idleTimer == nil {
                let t = Timer(timeInterval: 0.1, target: self, selector: #selector(idleCheck), userInfo: nil, repeats: true)
                t.tolerance = 0.05
                RunLoop.main.add(t, forMode: .common)
                idleTimer = t
            }
        } else {
            idleTimer?.invalidate()
            idleTimer = nil
        }
        if run { lastTick = 0 }
    }

    /// Something happened that needs a fresh look: wake up and redraw.
    @objc private func poke() {
        if deepSleep { return }
        forceFrames = max(forceFrames, 3)
        idleFrames = 0
        tracker.requestPoll()
        if idle {
            idle = false
            updateRunState()
        }
    }

    @objc private func idleCheck() {
        idleTicks += 1
        let mouseDown = NSEvent.pressedMouseButtons & 1 != 0
        let fresh = tracker.update()
        if idleTicks % 3 == 0 { tracker.requestPoll() }
        if mouseDown || (fresh && tracker.anyMotion) || effectiveParams().snowing || sim.isActive {
            #if SNOWFALL_DEV
            FileHandle.standardError.write("WAKE mouse=\(mouseDown) motion=\(fresh && tracker.anyMotion) snowing=\(settings.snowing) active=\(sim.isActive)\n".data(using: .utf8)!)
            #endif
            poke()
        }
    }

    private func effectiveParams() -> SnowParams {
        var p = settings.params
        #if SNOWFALL_DEV
        if let h = harness { p = h.adjust(p) }
        if ProcessInfo.processInfo.environment["SNOWFALL_PAUSED"] != nil { p.snowing = false }
        #endif
        return p
    }

    @objc private func occlusionChanged(_ n: Notification) {
        guard let w = n.object as? NSWindow, overlays.contains(where: { $0.window === w }) else { return }
        let vis = overlays.contains { $0.window.occlusionState.contains(.visible) }
        #if SNOWFALL_DEV
        FileHandle.standardError.write("OCCLUSION visible=\(vis)\n".data(using: .utf8)!)
        #endif
        if vis != visible {
            visible = vis
            if vis { poke() }
            updateRunState()
        }
    }

    @objc private func sleepNow() { awake = false; updateRunState() }
    @objc private func wakeNow() { awake = true; poke(); updateRunState() }

    // MARK: - Playing with snow

    private func pointerPosition() -> (Float, Float) {
        let m = NSEvent.mouseLocation
        return (Float(m.x), Float(primaryHeight - m.y))
    }

    private func handlePointer(_ phase: Int) {
        let (x, y) = pointerPosition()
        let now = CACurrentMediaTime()
        switch phase {
        case 0:
            guard settings.interact else { return }
            sim.pointerBegan(x: x, y: y, now: now)
            if !cursorPushed { NSCursor.closedHand.push(); cursorPushed = true }
        case 1:
            sim.pointerMoved(x: x, y: y, now: now)
        default:
            sim.pointerEnded(x: x, y: y, now: now)
            if cursorPushed { NSCursor.pop(); cursorPushed = false }
        }
        poke()
    }

    /// The snow layer lets clicks through everywhere, except right where there is snow
    /// (and only while "Play with snow" is on): there it takes the click for itself.
    private func updateMouseCapture(_ p: SnowParams) {
        var want = false
        var x: Float = 0, y: Float = 0
        if p.interact && visible && awake && CACurrentMediaTime() >= passThroughUntil {
            (x, y) = pointerPosition()
            want = sim.pointerDown || sim.snowHit(x: x, y: y, groundOnTop: p.groundOnTop)
        }
        var scripted = false
        #if SNOWFALL_DEV
        scripted = harness != nil          // the test rig drives the pointer, not the real mouse
        if scripted { releaseMouse(); return }
        #endif
        if sim.pointerDown && !scripted && (!p.interact || NSEvent.pressedMouseButtons & 1 == 0) {
            // Released somewhere we didn't hear about (or the feature was switched off).
            endPlay()
        }
        for ov in overlays {
            let inside = ov.quartzRect.contains(CGPoint(x: CGFloat(x), y: CGFloat(y)))
            let ignore = !(want && (inside || sim.pointerDown))
            if ov.window.ignoresMouseEvents != ignore { ov.window.ignoresMouseEvents = ignore }
        }
        if want != capturing {
            capturing = want
            if want && !sim.pointerDown { NSCursor.openHand.set() }
        }
    }

    /// Lets clicks and scrolling through to the app behind for a moment.
    private func stepAside() {
        if sim.pointerDown { return }
        passThroughUntil = CACurrentMediaTime() + Self.passThroughSeconds
        releaseMouse()
    }

    /// Ends a drag where the pointer last was (missed mouse-up, feature turned off, screen asleep).
    private func endPlay() {
        sim.pointerCancel()
        if cursorPushed { NSCursor.pop(); cursorPushed = false }
    }

    private func releaseMouse() {
        for ov in overlays where !ov.window.ignoresMouseEvents { ov.window.ignoresMouseEvents = true }
        capturing = false
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        var dt = lastTick == 0 ? 1 / max(15, currentFPS) : Float(now - lastTick)
        lastTick = now
        if dt <= 0 || dt > 0.25 { dt = 1 / max(15, currentFPS) }
        dt = min(dt, 0.1)
        #if SNOWFALL_DEV
        let t0 = CACurrentMediaTime()
        #endif

        // Window positions: every frame while the mouse is down or windows are moving,
        // otherwise four times a second (to notice windows opening, closing or switching).
        let fresh = tracker.update()
        if fresh && tracker.anyMotion { lastMotion = now }
        let mouseDown = NSEvent.pressedMouseButtons & 1 != 0
        if mouseDown || now - lastMotion < 0.7 || now - lastPollRequest >= 0.25 {
            tracker.requestPoll()
            lastPollRequest = now
        }
        #if SNOWFALL_DEV
        let t1 = CACurrentMediaTime()
        #endif

        let p = effectiveParams()
        sim.step(dt: dt, wins: tracker.windows, fresh: fresh, pollDt: tracker.pollDt, p: p)
        #if SNOWFALL_DEV
        let t2 = CACurrentMediaTime()
        if let h = harness, let first = overlays.first {
            h.tick(dt: Double(dt), sim: sim, tracker: tracker, renderer: renderer, p: p, screen: first.quartzRect)
            if h.finished { harness = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) } }
        }
        #endif

        updateMouseCapture(p)
        let changed = sim.isActive || sim.settling || (fresh && tracker.anyMotion) || forceFrames > 0
        if forceFrames > 0 { forceFrames -= 1 }
        if changed {
            idleFrames = 0
            renderer.render(sim: sim, p: p, overlays: overlays)
        } else {
            idleFrames += 1
            if idleFrames > 30 && !p.snowing && !mouseDown {
                if sim.hasVisibleSnow {
                    idle = true
                    updateRunState()
                } else {
                    enterDeepSleep()
                }
            }
        }

        #if SNOWFALL_DEV
        if profiling {
            let t3 = CACurrentMediaTime()
            prof.0 += t1 - t0; prof.1 += t2 - t1; prof.2 += t3 - t2; prof.3 += 1
            profMax = max(profMax, t3 - t2)
            if t3 - t0 > 0.008 { profSlow += 1 }
            if t3 - profStart > 5 {
                let n = Double(prof.3)
                FileHandle.standardError.write(String(format: "PROFILE fps=%.0f poll=%.3fms sim=%.3fms render=%.3fms renderMax=%.2fms slowFrames=%d particles=%d wins=%d\n",
                    n / (t3 - profStart), prof.0 / n * 1000, prof.1 / n * 1000, prof.2 / n * 1000, profMax * 1000, profSlow, sim.ps.count, tracker.windows.count).data(using: .utf8)!)
                prof = (0, 0, 0, 0)
                profMax = 0
                profSlow = 0
                profStart = t3
            }
        }
        #endif
    }

    #if SNOWFALL_DEV
    /// Development only: draw the Settings window to a PNG, then quit.
    private func snapUI(_ out: String) {
        openSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if let v = self?.settingsWindow?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + "/settings.png"))
            }
            NSApp.terminate(nil)
        }
    }
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        link?.invalidate()
        idleTimer?.invalidate()
    }
}
