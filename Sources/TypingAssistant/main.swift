import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Preferences.migrateDefaults()
let delegate = AppDelegate()
app.delegate = delegate
app.run()
