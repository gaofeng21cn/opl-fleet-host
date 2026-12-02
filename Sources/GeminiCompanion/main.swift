import AppKit

let app = NSApplication.shared
let delegate = OPLGeminiCompanionMenuDelegate()
app.delegate = delegate
app.run()
