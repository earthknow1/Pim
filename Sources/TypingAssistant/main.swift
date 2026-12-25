import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Preferences.migrateDefaults()
let delegate = AppDelegate(spokenResult: .voiceOver(), sounds: .voiceOver)
app.delegate = delegate
app.run()
