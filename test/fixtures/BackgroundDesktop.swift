import AppKit

// Disposable-runner fixture. Only the keyboard probe posts system events. It refuses
// to type while any app other than the two supplied fixture processes is frontmost.
func fail(_ reason: String) -> Never {
  FileHandle.standardError.write(Data((reason + "\n").utf8))
  exit(1)
}
let arguments = CommandLine.arguments
// The one-shot controllers run outside the target app. Register their AppKit
// connection to WindowServer without bringing them forward or creating a window.
if ["--keyboard", "--move"].contains(arguments.dropFirst().first ?? "") {
  _ = NSApplication.shared.setActivationPolicy(.prohibited)
  RunLoop.current.add(Port(), forMode: .default)
  RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
}
func frontWindowOwner() -> pid_t? {
  let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  return windows.first { ($0[kCGWindowLayer as String] as? Int) == 0 &&
    ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0 }?[kCGWindowOwnerPID as String] as? pid_t
}
if arguments.count == 5, arguments[1] == "--keyboard" {
  let allowed = Set(arguments[2...3].compactMap { Int32($0) })
  let environment = ProcessInfo.processInfo.environment
  guard environment["GITHUB_ACTIONS"] == "true" || environment["MAC_USE_DISPOSABLE_DESKTOP"] == "1",
    allowed.count == 2, allowed.allSatisfy({
      NSRunningApplication(processIdentifier: $0)?.bundleIdentifier?.hasPrefix("org.example.mac-use-acceptance-") == true
    }) else { fail("The keyboard probe requires two disposable fixture apps in the hosted or opted-in desktop") }
  let stopPath = arguments[4]
  let alphabet = Array("abcdefghjkmnpqrstuvwxyz".utf16)
  let system = AXUIElementCreateSystemWide()
  var sent = ""
  var missingFocusTicks = 0
  while !FileManager.default.fileExists(atPath: stopPath) {
    var focused: CFTypeRef?
    var front: pid_t = 0
    guard sent.count < 1000 else { fail("Keyboard probe timed out") }
    let copy = AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &focused)
    let focusType = focused.map { CFGetTypeID($0) }
    let pidError = focused.flatMap { element in
      CFGetTypeID(element) == AXUIElementGetTypeID() ? AXUIElementGetPid(unsafeBitCast(element, to: AXUIElement.self), &front) : nil
    }
    let workspace = NSWorkspace.shared.frontmostApplication
    let windowOwner = frontWindowOwner()
    let axPID = copy == .success && pidError == .success ? front : nil
    let observed = [axPID, workspace?.processIdentifier, windowOwner].compactMap { $0 }
    let diagnostic = "AX trusted=\(AXIsProcessTrusted()) postAccess=\(CGPreflightPostEventAccess()) copy=\(copy.rawValue) type=\(String(describing: focusType)) pidError=\(String(describing: pidError?.rawValue)) axPID=\(String(describing: axPID)) workspace=\(workspace?.bundleIdentifier ?? "nil")/\(workspace?.processIdentifier ?? 0) windowPID=\(windowOwner ?? 0) allowed=\(allowed.sorted())"
    // If AX is unavailable to this standalone witness, the active app and
    // front normal window must independently agree. Wait across an activation
    // transition; never substitute an arbitrary window's process for keyboard focus.
    let verified = workspace.map { app in
      allowed.contains(app.processIdentifier) && (axPID ?? windowOwner) == app.processIdentifier &&
        observed.allSatisfy { allowed.contains($0) }
    } ?? false
    guard verified else {
      missingFocusTicks += 1
      guard missingFocusTicks <= 50 else { fail("Could not verify disposable keyboard foreground after \(sent.count) keys: " + diagnostic) }
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
      continue
    }
    if sent.isEmpty { FileHandle.standardError.write(Data(("Keyboard probe: " + diagnostic + "\n").utf8)) }
    missingFocusTicks = 0
    let letter = alphabet[sent.count % alphabet.count]
    // One key per tick on the normal system input path, as if a user kept typing.
    for isDown in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: isDown) else { fail("Could not make test key") }
      var codeUnit = letter
      event.flags = []
      event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
      event.post(tap: .cghidEventTap)
    }
    sent += String(UnicodeScalar(letter)!)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
  }
  print(sent)
  exit(0)
}
if arguments.count == 6, arguments[1] == "--move" {
  // Exercise the public, cross-process API a prospective window controller would use.
  guard let pid = Int32(arguments[2]), let x = Double(arguments[4]), let y = Double(arguments[5]) else { fail("Invalid window coordinates") }
  let app = AXUIElementCreateApplication(pid)
  var raw: CFTypeRef?
  let lookup = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw)
  guard lookup == .success, let windows = raw as? [AXUIElement] else {
    fail("Cannot enumerate fixture windows: AX=\(lookup.rawValue) trusted=\(AXIsProcessTrusted()) target=\(pid) front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")")
  }
  let matches = windows.filter { window in
    var title: CFTypeRef?
    return AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success && title as? String == arguments[3]
  }
  guard matches.count == 1 else { fail("Expected exactly one fixture window with the supplied title") }
  var position = CGPoint(x: x, y: y)
  guard let value = AXValueCreate(.cgPoint, &position) else { fail("Invalid AX position") }
  let error = AXUIElementSetAttributeValue(matches[0], kAXPositionAttribute as CFString, value)
  guard error == .success else { fail("Setting fixture AX position failed with \(error.rawValue)") }
  exit(0)
}

final class Document {
  let window: NSWindow
  let field: NSTextField
  init(_ title: String, fieldID: String, value: String, point: NSPoint) {
    window = NSWindow(contentRect: NSRect(origin: point, size: CGSize(width: 390, height: 180)),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    window.title = title
    field = NSTextField(frame: CGRect(x: 20, y: 50, width: 330, height: 38))
    field.setAccessibilityIdentifier(fieldID)
    field.stringValue = value
    window.contentView!.addSubview(field)
    window.initialFirstResponder = field
  }
  var frame: [CGFloat] {
    let rect = window.frame
    return [rect.minX, CGDisplayBounds(CGMainDisplayID()).height - rect.maxY, rect.width, rect.height]
  }
}

final class BackgroundApp: NSObject, NSApplicationDelegate {
  let isWitness = arguments.contains("--foreground-witness")
  let output = URL(fileURLWithPath: arguments[1])
  let helperPID = Int(arguments[2])!
  var primary: Document!
  var secondary: Document?
  var activations = 0, deactivations = 0, overlaySamples = 0, commands = 0
  var initialCaretReady = false
  var lastPointer: CGPoint?
  var maxPointerTravel: CGFloat = 0
  var timer: Timer?

  func applicationDidBecomeActive(_ notification: Notification) { activations += 1 }
  func applicationDidResignActive(_ notification: Notification) { deactivations += 1 }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let visible = NSScreen.screens[0].visibleFrame
    let left = isWitness ? max(visible.minX + 60, visible.maxX - 420) : visible.minX + 30
    primary = Document(isWitness ? "Typing witness" : "Original document", fieldID: "primaryField",
      value: isWitness ? "A|Z" : "original", point: CGPoint(x: left, y: visible.midY - 100))
    activate(primary)
    timer = Timer.scheduledTimer(withTimeInterval: 0.035, repeats: true) { _ in self.record() }
    DispatchQueue.global().async {
      while let line = readLine() { DispatchQueue.main.async { self.command(line) } }
    }
  }

  func activate(_ document: Document) {
    NSApp.activate(ignoringOtherApps: true)
    document.window.makeKeyAndOrderFront(nil)
    document.window.makeFirstResponder(document.field)
  }

  func command(_ line: String) {
    switch line {
    case "create-behind":
      let origin = primary.window.frame.origin
      let document = Document("Agent document", fieldID: "secondaryField", value: "secondary",
        point: CGPoint(x: origin.x + 35, y: origin.y + 40))
      secondary = document
      document.window.order(.below, relativeTo: primary.window.windowNumber)
    case "front-secondary":
      guard let secondary else { fail("No secondary document to activate") }
      activate(secondary)
    case "front-primary":
      activate(primary)
      if isWitness, let editor = primary.field.currentEditor() {
        editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
      }
    default: fail("Unexpected fixture command: \(line)")
    }
    commands += 1
    record()
  }

  func record() {
    guard let primary else { return }
    if isWitness && !initialCaretReady && NSApp.isActive, let editor = primary.field.currentEditor() {
      editor.selectedRange = NSRange(location: 1, length: 0)
      initialCaretReady = true
    }
    if let pointer = CGEvent(source: nil)?.location {
      let origin = lastPointer ?? pointer
      lastPointer = origin
      maxPointerTravel = max(maxPointerTravel, hypot(pointer.x - origin.x, pointer.y - origin.y))
    }
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    if windows.contains(where: { $0[kCGWindowOwnerPID as String] as? Int == helperPID }) { overlaySamples += 1 }
    let selection = primary.field.currentEditor()?.selectedRange ?? NSRange(location: -1, length: 0)
    let state: [String: Any] = [
      "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "", "active": NSApp.isActive,
      "activations": activations, "deactivations": deactivations, "overlaySamples": overlaySamples,
      "pointerTravel": maxPointerTravel, "commands": commands,
      "primaryFrame": primary.frame, "primaryText": primary.field.currentEditor()?.string ?? primary.field.stringValue,
      "keyWindow": NSApp.keyWindow?.title ?? "", "selectionStart": selection.location, "selectionLength": selection.length,
      "secondaryFrame": secondary?.frame ?? [], "secondaryText": secondary?.field.currentEditor()?.string ?? secondary?.field.stringValue ?? "",
    ]
    do { try JSONSerialization.data(withJSONObject: state).write(to: output, options: .atomic) }
    catch { fail("Failed to record fixture state: \(error)") }
  }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = BackgroundApp()
app.delegate = delegate
app.run()
