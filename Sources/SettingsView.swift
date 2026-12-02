import SwiftUI
import ServiceManagement

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

struct SettingsView: View {
    @ObservedObject var s: SnowSettings
    @ObservedObject var power: PowerMonitor
    let callPlow: () -> Void
    let shakeOff: () -> Void
    let meltAll: () -> Void
    @State private var loginOn = LoginItem.isEnabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: Art.appIconImage(points: 56))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Snowfall").font(.title2.weight(.semibold))
                        Text("Snow for your desktop. Look for the tree in the menu bar.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                Toggle("Let it snow", isOn: $s.snowing)
                slider("Amount", $s.intensity, 5...300, "Light", "Blizzard")
                slider("Flake size", $s.flakeSize, 0.5...2.0, "Small", "Big")
                slider("Fall speed", $s.fallSpeed, 0.4...2.0, "Slow", "Fast")
                slider("Wind", $s.wind, -1...1, "Left", "Right")
                Toggle("Gusty wind", isOn: $s.gusts)
            } header: {
                Text("Snowfall")
            }

            Section {
                LabeledContent("Snow over apps") {
                    HStack {
                        Slider(value: $s.frontAmount, in: 0...1)
                        Text("\(Int((s.frontAmount * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Keep the snowbank and plow on top of apps", isOn: $s.groundOnTop)
            } header: {
                Text("Layering")
            } footer: {
                Text("Snow keeps falling on your desktop behind and below your windows, and some settles on top of them. This sets how much of it falls in front of your open apps: the same for every window, so a maximized window only gets a little. The menu bar always stays clear.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Snow settles on top of windows", isOn: $s.settle)
                slider("Max snow on windows", $s.windowMax, 4...40, "Thin", "Deep")
                slider("Shake sensitivity", $s.shake, 0...1, "Sticky", "Loose")
                slider("Pile-up speed", $s.accumulation, 0.2...4, "Slow", "Fast")
                Button("Shake every window clean") { shakeOff() }
            } header: {
                Text("Windows")
            } footer: {
                Text("Drag or shake a window: the harder you move it, the more snow slides and flies off. It all ends up at the bottom of the screen.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Snowbank height limit") {
                    HStack {
                        Slider(value: $s.groundLimit, in: 8...120)
                        Text("\(Int(s.groundLimit.rounded())) pt")
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Send the snowplow when it gets deep", isOn: $s.plow)
                HStack {
                    Button("Call the snowplow now") { callPlow() }
                    Button("Melt all snow") { meltAll() }
                }
            } header: {
                Text("Bottom of the screen")
            } footer: {
                Text(s.plow
                     ? "When the snowbank reaches the limit, a snowplow drives across and pushes it off the screen."
                     : "Without the plow, the snowbank just stops growing at the limit.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Play with snow using the mouse", isOn: $s.interact)
            } header: {
                Text("Play")
            } footer: {
                Text("Hold the mouse button on snow and drag to brush it away; keep going and it rolls into a snowball that grows as you roll it. Let go on the snow to leave it there, or in the air to drop it. Put a smaller ball on a bigger one to build a snowman (the plow will knock it over). While this is on, clicks that land right on snow go to the snow instead of the app behind it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Snow on all displays", isOn: $s.allDisplays)
                Toggle("Slow down to 15 fps when the battery is low", isOn: $s.lowPowerSlowdown)
                Toggle("Open at login", isOn: Binding(
                    get: { loginOn },
                    set: { v in
                        do { try LoginItem.set(v); loginError = nil }
                        catch { loginError = "Couldn't change the login item: \(error.localizedDescription)" }
                        loginOn = LoginItem.isEnabled
                    }))
                if let e = loginError {
                    Text(e).font(.caption).foregroundStyle(.red)
                }
                Button("Reset to defaults") { s.resetToDefaults() }
            } header: {
                Text("General")
            } footer: {
                Text(energyText)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 500, idealWidth: 500, minHeight: 520, idealHeight: 760)
    }

    private var energyText: String {
        let rule = "Turns on by itself in Low Power Mode, or on battery at \(PowerMonitor.lowBatteryPercent)% or less. Snowfall also pauses while a full-screen app is open."
        if !s.lowPowerSlowdown { return "Snowfall always runs at 60 fps. It still pauses while a full-screen app is open." }
        if power.lowPower { return "Running at 15 fps right now because \(power.reason). " + rule }
        return "Running at 60 fps right now. " + rule
    }

    private func slider(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ lo: String, _ hi: String) -> some View {
        LabeledContent(title) {
            Slider(value: v, in: r) {
                EmptyView()
            } minimumValueLabel: {
                Text(lo).font(.caption).foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
            } maximumValueLabel: {
                Text(hi).font(.caption).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
            }
        }
    }
}
