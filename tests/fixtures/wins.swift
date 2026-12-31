import CoreGraphics
import Foundation

// Prints one JSON line per window of the given pid: CG bounds (top-left origin) and whether it is on screen.
let pid = Int(CommandLine.arguments[1]) ?? -1
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerPID as String] as? Int) == pid {
  let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
  let o: [String: Any] = ["x": b["X"] ?? 0, "y": b["Y"] ?? 0, "w": b["Width"] ?? 0, "h": b["Height"] ?? 0,
                          "on": (w[kCGWindowIsOnscreen as String] as? Bool) ?? false, "layer": w[kCGWindowLayer as String] as? Int ?? 0]
  print(String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self))
}
