import AppKit

// Build-time helpers: the build script asks the app to draw its own icon artwork.
let args = CommandLine.arguments
if args.count >= 3 && args[1] == "--render-icon" {
    Art.writeIconset(to: args[2])
    exit(0)
}
if args.count >= 3 && args[1] == "--render-installer-bg" {
    Art.writeInstallerBackground(to: args[2])
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
