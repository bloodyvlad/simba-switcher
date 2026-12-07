import AppKit

let app = NSApplication.shared
let delegate = SwitcherApp()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
