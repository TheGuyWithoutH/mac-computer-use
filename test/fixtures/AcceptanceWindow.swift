import AppKit

// The screenshot probe uses a fixed sRGB patch, independent of the user's theme.
let probeColor = NSColor(srgbRed: 0.1, green: 0.72, blue: 0.64, alpha: 1)
if CommandLine.arguments.contains("--screens") {
  print(NSScreen.screens.count)
  exit(0)
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--visible-windows",
  let pid = Int(CommandLine.arguments[2]) {
  guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] else { exit(1) }
  print(windows.filter { $0[kCGWindowOwnerPID as String] as? Int == pid }.count)
  exit(0)
}
if CommandLine.arguments.count == 6, CommandLine.arguments[1] == "--pixel" {
  guard let data = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])),
    let image = NSBitmapImageRep(data: data),
    let pixel = image.colorAt(x: Int(CommandLine.arguments[3])!, y: Int(CommandLine.arguments[4])!)?.usingColorSpace(.sRGB)
  else { exit(1) }
  // Display profiles and inactive windows change intensity. Verify two distinct hues.
  let r = pixel.redComponent, g = pixel.greenComponent, b = pixel.blueComponent
  let matches = CommandLine.arguments[5] == "teal"
    ? (g - r > 0.22 && b - r > 0.15 && abs(g - b) < 0.2)
    : (r - g > 0.22 && r - b > 0.22)
  if !matches { print(pixel) }
  exit(matches ? 0 : 1)
}

// A disposable target for real input. The runner reads these observations
// independently of the helper's action response.
final class ProbeView: NSView {
  var drags = 0
  var leftClicks = 0
  var rightClicks = 0
  var lastClickCount = 0
  var lastClickInWindow = CGPoint.zero
  override func mouseDown(with event: NSEvent) {
    leftClicks += 1
    lastClickCount = event.clickCount
    lastClickInWindow = event.locationInWindow
  }
  override func rightMouseDown(with event: NSEvent) { rightClicks += 1 }
  override func mouseDragged(with event: NSEvent) { drags += 1 }
  override func draw(_ rect: NSRect) {
    probeColor.setFill()
    rect.fill()
    NSColor(srgbRed: 0.85, green: 0.12, blue: 0.1, alpha: 1).setFill()
    CGRect(x: bounds.midX + 20, y: bounds.minY, width: bounds.width / 2 - 20, height: bounds.height).fill()
  }
}

final class TestApp: NSObject, NSApplicationDelegate {
  let window = NSWindow(contentRect: NSRect(x: 140, y: 140, width: 420, height: 260),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
  let field = NSTextField(frame: NSRect(x: 15, y: 195, width: 200, height: 32))
  let scroll = NSScrollView(frame: NSRect(x: 15, y: 16, width: 200, height: 150))
  let probe = ProbeView(frame: NSRect(x: 235, y: 40, width: 160, height: 100))
  let output = URL(fileURLWithPath: CommandLine.arguments[1])
  var presses = 0
  var timer: Timer?
  var previous = Data()
  var initialPointer: CGPoint?
  var maxPointerTravel: CGFloat = 0
  var pointerEvents: [String: String] = [:]

  func applicationDidFinishLaunching(_ notice: Notification) {
    let menu = NSMenu()
    let edit = NSMenu(title: "Edit")
    let rootItem = menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "")
    rootItem.submenu = edit
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    NSApp.mainMenu = menu
    NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .scrollWheel, .rightMouseDown, .rightMouseUp]) { event in
      // AppKit raises an exception if a non-wheel event is asked for scroll deltas.
      let detail = event.type == .scrollWheel ? "dy \(event.scrollingDeltaY)" : "clicks \(event.clickCount)"
      self.pointerEvents[String(event.type.rawValue)] = "\(event.windowNumber) @ \(event.locationInWindow), \(detail)"
      return event
    }
    window.title = "Mac Use acceptance"
    let screen = NSScreen.screens[Int(CommandLine.arguments[2])!]
    let x = CommandLine.arguments.contains("--foreground-witness") ? 630 : 80
    window.setFrameOrigin(CGPoint(x: screen.visibleFrame.minX + CGFloat(x), y: screen.visibleFrame.midY - 140))
    let button = NSButton(title: "Count press", target: self, action: #selector(countPress))
    button.frame = NSRect(x: 235, y: 192, width: 160, height: 40)
    button.setAccessibilityIdentifier("countButton")
    field.setAccessibilityIdentifier("testField")
    scroll.setAccessibilityIdentifier("testScroll")
    let content = NSTextView(frame: NSRect(x: 0, y: 0, width: 175, height: 1400))
    content.string = (1...80).map { "Line " + String($0) }.joined(separator: "\n")
    scroll.hasVerticalScroller = true
    scroll.documentView = content
    for view in [button, field, scroll, probe] { window.contentView?.addSubview(view) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.makeFirstResponder(field)
    timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in self.record() }
  }

  @objc func countPress() { presses += 1 }

  func record() {
    let content = window.contentView!
    let probePoint = content.convert(CGPoint(x: probe.frame.midX, y: probe.frame.midY), to: nil)
    let fieldPoint = content.convert(CGPoint(x: field.frame.midX, y: field.frame.midY), to: nil)
    let helperPID = Int(CommandLine.arguments[3])!
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    let overlay = windows.first { $0[kCGWindowOwnerPID as String] as? Int == helperPID }
    let frame = window.frame
    let quartzY = CGDisplayBounds(CGMainDisplayID()).height - frame.maxY
    if let point = CGEvent(source: nil)?.location {
      if let start = initialPointer {
        maxPointerTravel = max(maxPointerTravel, hypot(point.x - start.x, point.y - start.y))
      } else { initialPointer = point }
    }
    let witness: [String: Any] = [
      "pointerTravel": maxPointerTravel, "leftClicks": probe.leftClicks,
      "rightClicks": probe.rightClicks, "lastClickCount": probe.lastClickCount,
      "receivedClickX": probe.lastClickInWindow.x, "receivedClickY": probe.lastClickInWindow.y,
      "overlay": overlay?[kCGWindowBounds as String] as? [String: Any] ?? [:],
      "windowX": frame.minX, "windowY": quartzY, "width": frame.width, "height": frame.height,
      "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
      "presses": presses, "text": field.stringValue, "drags": probe.drags,
      "selection": field.currentEditor()?.selectedRange.length ?? -1,
      "windowNumber": window.windowNumber, "pointerEvents": pointerEvents,
      "scroll": scroll.contentView.bounds.origin.y, "probeX": probePoint.x, "probeY": window.frame.height - probePoint.y,
      "fieldX": fieldPoint.x, "fieldY": window.frame.height - fieldPoint.y,
    ]
    if let data = try? JSONSerialization.data(withJSONObject: witness, options: [.sortedKeys]), data != previous {
      try? data.write(to: output, options: .atomic)
      previous = data
    }
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = TestApp()
app.delegate = delegate
app.run()
