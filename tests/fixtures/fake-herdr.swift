import AppKit

// A stand-in app whose quitting the helper sees as Herdr quitting (its bundle id is passed to the helper in tests).
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
signal(SIGTERM, SIG_IGN)
let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
s.setEventHandler { app.terminate(nil) }
s.resume()
app.run()
