import Foundation
import Combine

/// Plain snapshot of the settings that the simulation reads every frame.
struct SnowParams {
    var snowing = true
    var intensity: Float = 50       // flakes per second per 1000 pt of screen width
    var flakeSize: Float = 1
    var fallSpeed: Float = 1
    var wind: Float = 0.15          // -1 ... 1
    var gusts = true
    var frontAmount: Float = 0      // 0 = desktop only, 1 = all falling snow over apps
    var groundOnTop = true          // snowbank + plow drawn over apps
    var settle = true               // snow piles up on windows
    var windowMax: Float = 14       // pt
    var shake: Float = 0.5          // 0 sticky ... 1 loose
    var accumulation: Float = 1
    var groundLimit: Float = 20     // pt
    var plow = true
    var interact = true            // play with the snow using the mouse
}

final class SnowSettings: ObservableObject {
    static let shared = SnowSettings()
    private static let d = UserDefaults.standard

    static let defaultValues: [String: Any] = [
        "snowing": true,
        "intensity": 50.0,
        "flakeSize": 1.0,
        "fallSpeed": 1.0,
        "wind": 0.15,
        "gusts": true,
        "frontAmount": 0.0,
        "groundOnTop": true,
        "settle": true,
        "windowMax": 14.0,
        "shake": 0.5,
        "accumulation": 1.0,
        "groundLimit": 20.0,
        "plow": true,
        "allDisplays": true,
        "lowPowerSlowdown": true,
        "interact": true,
    ]

    @Published var snowing: Bool { didSet { Self.d.set(snowing, forKey: "snowing") } }
    @Published var intensity: Double { didSet { Self.d.set(intensity, forKey: "intensity") } }
    @Published var flakeSize: Double { didSet { Self.d.set(flakeSize, forKey: "flakeSize") } }
    @Published var fallSpeed: Double { didSet { Self.d.set(fallSpeed, forKey: "fallSpeed") } }
    @Published var wind: Double { didSet { Self.d.set(wind, forKey: "wind") } }
    @Published var gusts: Bool { didSet { Self.d.set(gusts, forKey: "gusts") } }
    @Published var frontAmount: Double { didSet { Self.d.set(frontAmount, forKey: "frontAmount") } }
    @Published var groundOnTop: Bool { didSet { Self.d.set(groundOnTop, forKey: "groundOnTop") } }
    @Published var settle: Bool { didSet { Self.d.set(settle, forKey: "settle") } }
    @Published var windowMax: Double { didSet { Self.d.set(windowMax, forKey: "windowMax") } }
    @Published var shake: Double { didSet { Self.d.set(shake, forKey: "shake") } }
    @Published var accumulation: Double { didSet { Self.d.set(accumulation, forKey: "accumulation") } }
    @Published var groundLimit: Double { didSet { Self.d.set(groundLimit, forKey: "groundLimit") } }
    @Published var plow: Bool { didSet { Self.d.set(plow, forKey: "plow") } }
    @Published var allDisplays: Bool { didSet { Self.d.set(allDisplays, forKey: "allDisplays") } }
    @Published var lowPowerSlowdown: Bool { didSet { Self.d.set(lowPowerSlowdown, forKey: "lowPowerSlowdown") } }
    @Published var interact: Bool { didSet { Self.d.set(interact, forKey: "interact") } }

    private init() {
        let d = Self.d
        d.register(defaults: Self.defaultValues)
        snowing = d.bool(forKey: "snowing")
        intensity = d.double(forKey: "intensity")
        flakeSize = d.double(forKey: "flakeSize")
        fallSpeed = d.double(forKey: "fallSpeed")
        wind = d.double(forKey: "wind")
        gusts = d.bool(forKey: "gusts")
        frontAmount = d.double(forKey: "frontAmount")
        groundOnTop = d.bool(forKey: "groundOnTop")
        settle = d.bool(forKey: "settle")
        windowMax = d.double(forKey: "windowMax")
        shake = d.double(forKey: "shake")
        accumulation = d.double(forKey: "accumulation")
        groundLimit = d.double(forKey: "groundLimit")
        plow = d.bool(forKey: "plow")
        allDisplays = d.bool(forKey: "allDisplays")
        lowPowerSlowdown = d.bool(forKey: "lowPowerSlowdown")
        interact = d.bool(forKey: "interact")
        d.removeObject(forKey: "batterySaver")   // replaced by the automatic low-battery mode
    }

    func resetToDefaults() {
        snowing = true
        intensity = 50
        flakeSize = 1
        fallSpeed = 1
        wind = 0.15
        gusts = true
        frontAmount = 0
        groundOnTop = true
        settle = true
        windowMax = 14
        shake = 0.5
        accumulation = 1
        groundLimit = 20
        plow = true
        allDisplays = true
        lowPowerSlowdown = true
        interact = true
    }

    var params: SnowParams {
        SnowParams(
            snowing: snowing,
            intensity: Float(intensity),
            flakeSize: Float(flakeSize),
            fallSpeed: Float(fallSpeed),
            wind: Float(wind),
            gusts: gusts,
            frontAmount: Float(frontAmount),
            groundOnTop: groundOnTop,
            settle: settle,
            windowMax: Float(windowMax),
            shake: Float(shake),
            accumulation: Float(accumulation),
            groundLimit: Float(groundLimit),
            plow: plow,
            interact: interact
        )
    }
}
