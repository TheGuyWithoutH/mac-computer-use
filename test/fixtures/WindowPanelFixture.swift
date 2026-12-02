import AppKit
import UniformTypeIdentifiers

func stop(_ reason: String) -> Never {
  FileHandle.standardError.write(Data((reason + "\n").utf8))
  exit(1)
}
func json(_ value: Any) throws -> Data {
  try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
}
func frame(_ window: NSWindow) -> [CGFloat] {
  let rect = window.frame
  return [rect.minX, CGDisplayBounds(CGMainDisplayID()).height - rect.maxY, rect.width, rect.height]
}
func rect(_ element: AXUIElement) -> [CGFloat]? {
  func value(_ attribute: String) -> AXValue? {
    guard let raw = attributeValue(element, attribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    return unsafeBitCast(raw, to: AXValue.self)
  }
  guard let position = value(kAXPositionAttribute), let size = value(kAXSizeAttribute) else { return nil }
  var p = CGPoint.zero, s = CGSize.zero
  guard AXValueGetValue(position, .cgPoint, &p), AXValueGetValue(size, .cgSize, &s) else { return nil }
  return [p.x, p.y, s.width, s.height]
}
func attributeValue(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func linkedElement(_ element: AXUIElement, _ name: String) -> AXUIElement? {
  guard let child = attributeValue(element, name), CFGetTypeID(child) == AXUIElementGetTypeID() else { return nil }
  return unsafeBitCast(child, to: AXUIElement.self)
}
func summary(_ element: AXUIElement) -> [String: Any] {
  var info: [String: Any] = [:]
  var pid: pid_t = 0
  if AXUIElementGetPid(element, &pid) == .success { info["pid"] = pid }
  for (label, key) in [("role", kAXRoleAttribute), ("subrole", kAXSubroleAttribute), ("title", kAXTitleAttribute),
                       ("description", kAXDescriptionAttribute), ("id", kAXIdentifierAttribute)] {
    info[label] = attributeValue(element, key as String) as? String
  }
  if let r = rect(element) { info["frame"] = r }
  return info
}
func reportPoint(pid: pid_t, point: CGPoint) throws {
  guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("org.example.mac-use-") == true else {
    stop("Point diagnostics require a running Mac Use fixture")
  }
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  let windows: [[String: Any]] = list.compactMap { row in
    guard let bounds = row[kCGWindowBounds as String] as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point) else { return nil }
    return ["pid": row[kCGWindowOwnerPID as String] ?? -1, "id": row[kCGWindowNumber as String] ?? -1,
            "alpha": row[kCGWindowAlpha as String] ?? -1,
            "layer": row[kCGWindowLayer as String] ?? -1, "bounds": [frame.minX, frame.minY, frame.width, frame.height]]
  }
  // Retain only geometry, roles and process IDs outside the fixture.
  func geometry(_ node: AXUIElement) -> [String: Any] {
    var owner: pid_t = 0
    _ = AXUIElementGetPid(node, &owner)
    var row: [String: Any] = ["pid": owner]
    row["role"] = attributeValue(node, kAXRoleAttribute) as? String
    row["subrole"] = attributeValue(node, kAXSubroleAttribute) as? String
    row["bounds"] = rect(node)
    if owner == pid { row["id"] = attributeValue(node, kAXIdentifierAttribute) as? String }
    return row
  }
  let system = AXUIElementCreateSystemWide(), fixture = AXUIElementCreateApplication(pid)
  AXUIElementSetMessagingTimeout(system, 0.35)
  var hit: AXUIElement?
  let status = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit)
  var path: [[String: Any]] = [], seen: [AXUIElement] = []
  while let node = hit, seen.count < 14, !seen.contains(where: { CFEqual($0, node) }) {
    seen.append(node)
    path.append(geometry(node))
    hit = linkedElement(node, kAXParentAttribute)
  }
  var result: [String: Any] = ["point": [point.x, point.y], "cgFrontToBack": windows, "axHitStatus": status.rawValue, "axHitToRoot": path]
  result["fixtureFocusedWindow"] = linkedElement(fixture, kAXFocusedWindowAttribute).map(geometry)
  result["systemFocusedApp"] = linkedElement(system, kAXFocusedApplicationAttribute).map(geometry)
  FileHandle.standardOutput.write(try json(result))
}

// Inspect only B's attached sheet and the immediate structure of its AXBrowser.
func reportScroll(pid: pid_t, windowID: CGWindowID) throws {
  guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("org.example.mac-use-") == true,
        let cg = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first,
        cg[kCGWindowOwnerPID as String] as? Int32 == pid,
        let dictionary = cg[kCGWindowBounds as String] as? NSDictionary, let window = CGRect(dictionaryRepresentation: dictionary)
  else { stop("Expected a live window owned by this fixture") }
  let app = AXUIElementCreateApplication(pid)
  AXUIElementSetMessagingTimeout(app, 0.5)
  func role(_ node: AXUIElement) -> String { attributeValue(node, kAXRoleAttribute) as? String ?? "" }
  func children(_ node: AXUIElement) -> [AXUIElement] { attributeValue(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
  let frame = [window.minX, window.minY, window.width, window.height]
  let matches = (attributeValue(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { node in
    guard let bounds = rect(node) else { return false }
    return zip(frame, bounds).allSatisfy { abs($0 - $1) <= 2 }
  }
  guard matches.count == 1 else { stop("Expected exactly one fixture AXWindow matching window \(windowID), got \(matches.count)") }
  let sheets = children(matches[0]).filter { role($0) == kAXSheetRole as String }
  guard sheets.count == 1 else { stop("Window \(windowID) has \(sheets.count) direct AXSheets") }
  var browser: AXUIElement?
  func findBrowser(_ node: AXUIElement, _ depth: Int) {
    let kind = role(node)
    if kind == kAXBrowserRole as String { browser = node; return }
    guard depth < 7, ["AXSheet", "AXSplitGroup", "AXGroup", "AXScrollArea"].contains(kind) else { return }
    for child in children(node).prefix(24) where browser == nil { findBrowser(child, depth + 1) }
  }
  findBrowser(sheets[0], 0)
  guard let browser else { stop("No AXBrowser under the addressed sheet") }
  func barInfo(_ bar: AXUIElement) -> [String: Any] {
    var settable = DarwinBoolean(false)
    let status = AXUIElementIsAttributeSettable(bar, kAXValueAttribute as CFString, &settable)
    var info: [String: Any] = ["settableStatus": status.rawValue, "settable": settable.boolValue]
    for (key, attr) in [("value", kAXValueAttribute), ("min", kAXMinValueAttribute), ("max", kAXMaxValueAttribute),
                        ("orientation", kAXOrientationAttribute), ("enabled", kAXEnabledAttribute)] {
      info[key] = attributeValue(bar, attr)
    }
    info["bounds"] = rect(bar)
    return info
  }
  let areas = [browser] + children(browser).prefix(24).filter { role($0) == kAXScrollAreaRole as String }
  let report = areas.map { area -> [String: Any] in
    let direct = children(area).prefix(32)
    var bars = direct.filter { role($0) == kAXScrollBarRole as String }
    for key in [kAXHorizontalScrollBarAttribute, kAXVerticalScrollBarAttribute] {
      if let bar = linkedElement(area, key), !bars.contains(where: { CFEqual($0, bar) }) { bars.append(bar) }
    }
    var item: [String: Any] = ["role": role(area), "bars": bars.map(barInfo),
      "columnFrames": direct.filter { role($0) == kAXScrollAreaRole as String }.compactMap(rect)]
    item["bounds"] = rect(area)
    return item
  }
  FileHandle.standardOutput.write(try json(["windowID": windowID, "areas": report]))
}

// Sample independently of the fixture's AppKit run loop while it services the addressed action.
final class PointerWitness {
  private let queue = DispatchQueue(label: "mac-use.fixture.pointer")
  private var timer: DispatchSourceTimer?
  private var origin = CGPoint.zero, last = CGPoint.zero
  private var maxTravel: CGFloat = 0
  private var samples = 0, missing = 0
  private func sample() {
    guard let point = CGEvent(source: nil)?.location else { missing += 1; return }
    if samples == 0 { origin = point }
    last = point
    maxTravel = max(maxTravel, hypot(point.x - origin.x, point.y - origin.y))
    samples += 1
  }
  func start() -> [String: Any] {
    queue.sync {
      precondition(timer == nil)
      maxTravel = 0
      samples = 0
      missing = 0
      sample()
      let sampler = DispatchSource.makeTimerSource(queue: queue)
      sampler.schedule(deadline: .now(), repeating: .milliseconds(5))
      sampler.setEventHandler { [weak self] in self?.sample() }
      timer = sampler
      sampler.resume()
      return ["origin": [origin.x, origin.y], "samples": samples, "missing": missing]
    }
  }
  func finish() -> [String: Any] {
    queue.sync {
      timer?.cancel()
      timer = nil
      sample()
      return ["origin": [origin.x, origin.y], "last": [last.x, last.y], "maxTravel": maxTravel, "samples": samples, "missing": missing]
    }
  }
}

// Read-only diagnostics for a disposable desktop. Never enumerates the global AX tree.
func reportAX(pid: pid_t) throws {
  guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("org.example.mac-use-") == true
  else { stop("AX diagnostics require a running Mac Use fixture bundle") }
  let root = AXUIElementCreateApplication(pid)
  AXUIElementSetMessagingTimeout(root, 2)
  var raw: CFTypeRef?
  let status = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &raw)
  guard status == .success, let windows = raw as? [AXUIElement] else { stop("AXWindows failed: \(status.rawValue), trusted=\(AXIsProcessTrusted())") }
  var trees: [[String: Any]] = []
  for window in windows {
    var rows: [[String: Any]] = [], visited: [AXUIElement] = []
    var queue: [(AXUIElement, Int?)] = [(window, nil)], cursor = 0
    while cursor < queue.count && rows.count < 256 {
      let (node, parent) = queue[cursor]
      cursor += 1
      if visited.contains(where: { CFEqual($0, node) }) { continue }
      visited.append(node)
      var row = summary(node)
      row["parentIndex"] = parent
      let role = row["role"] as? String, subrole = row["subrole"] as? String
      if role == "AXSheet" || role == "AXWindow" || subrole == "AXDialog" || subrole == "AXSystemDialog" {
        row["reportedParent"] = linkedElement(node, kAXParentAttribute).map(summary)
        row["reportedWindow"] = linkedElement(node, kAXWindowAttribute).map(summary)
      }
      let index = rows.count
      rows.append(row)
      let children = attributeValue(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
      queue.append(contentsOf: children.prefix(256).map { ($0, index) })
    }
    trees.append(["rows": rows, "truncated": cursor < queue.count])
  }
  var result: [String: Any] = ["pid": pid, "windows": trees]
  result["focusedWindow"] = linkedElement(root, kAXFocusedWindowAttribute).map(summary)
  result["mainWindow"] = linkedElement(root, kAXMainWindowAttribute).map(summary)
  FileHandle.standardOutput.write(try json(result))
}

final class Marker: NSView {
  let color: NSColor
  init(color: NSColor) {
    self.color = color
    super.init(frame: NSRect(x: 15, y: 75, width: 72, height: 76))
  }
  required init?(coder: NSCoder) { nil }
  override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
}
final class Document: NSObject {
  let id: String, window: NSWindow, field: NSTextField, marker: Marker
  var presses = 0, openRequests = 0, completions = 0
  var panel: NSOpenPanel?, result: [String: Any] = [:]
  let directory: URL
  init(id: String, frame: NSRect, directory: URL) {
    self.id = id
    self.directory = directory
    window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "Duplicate document title"
    window.isReleasedWhenClosed = false
    field = NSTextField(frame: CGRect(x: 104, y: 110, width: 218, height: 26))
    field.stringValue = "initial-" + id
    field.setAccessibilityIdentifier("sharedText")
    marker = Marker(color: id == "A" ? NSColor(srgbRed: 0.06, green: 0.75, blue: 0.25, alpha: 1)
                                      : NSColor(srgbRed: 0.73, green: 0.08, blue: 0.83, alpha: 1))
    super.init()
    marker.setFrameOrigin(NSPoint(x: 15, y: window.frame.height / 2 - marker.frame.height / 2))
    let label = NSTextField(labelWithString: "Document marker " + id)
    label.setAccessibilityIdentifier("marker" + id)
    label.frame = CGRect(x: 104, y: 152, width: 200, height: 26)
    let button = NSButton(title: "Increment", target: self, action: #selector(increment))
    button.setAccessibilityIdentifier("sharedButton")
    button.frame = CGRect(x: 104, y: 67, width: 100, height: 30)
    let open = NSButton(title: "Open file…", target: self, action: #selector(openFile))
    open.setAccessibilityIdentifier("sharedOpenFile")
    open.frame = CGRect(x: 210, y: 67, width: 105, height: 30)
    for view in [marker, label, field, button, open] { window.contentView!.addSubview(view) }
    window.initialFirstResponder = field
  }
  @objc func increment() { presses += 1 }
  @objc func openFile() {
    guard openRequests == completions else { return }
    openRequests += 1
    result = [:]
    // Let the button's Accessibility action return before AppKit starts its remote picker service.
    DispatchQueue.main.async { self.presentPicker() }
  }
  private func presentPicker() {
    let picker = NSOpenPanel()
    picker.allowsMultipleSelection = false
    picker.canChooseDirectories = false
    picker.canChooseFiles = true
    picker.canCreateDirectories = false
    picker.prompt = "Open fixture file"
    picker.allowedContentTypes = [.plainText]
    picker.directoryURL = directory
    picker.message = "Choose a fixture text file for document " + id
    panel = picker
    picker.beginSheetModal(for: window) { [weak self] response in
      guard let self else { return }
      var outcome: [String: Any] = ["document": id, "response": response == .OK ? "ok" : "cancel", "rawResponse": response.rawValue]
      if response == .OK, let url = picker.url {
        let selected = url.standardizedFileURL.resolvingSymlinksInPath()
        outcome["url"] = selected.absoluteString
        let fixtures = ["alpha.txt", "beta.txt"].map { self.directory.appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath() }
        if fixtures.contains(selected) {
          do { outcome["contentsBase64"] = try Data(contentsOf: selected).base64EncodedString() }
          catch { outcome["readError"] = String(describing: error) }
        }
      }
      completions += 1
      result = outcome
      panel = nil
    }
  }
  var snapshot: [String: Any] {
    let markerCenter = marker.convert(CGPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: nil)
    var state: [String: Any] = ["windowID": window.windowNumber, "title": window.title, "frame": frame(window), "isKey": window.isKeyWindow,
      "markerPoint": [markerCenter.x, window.frame.height - markerCenter.y], "text": field.currentEditor()?.string ?? field.stringValue,
      "presses": presses, "openRequests": openRequests, "completions": completions, "result": result,
      "panelRequested": panel != nil, "sheetCount": window.sheets.count]
    if let sheet = window.attachedSheet { state["attachedSheetID"] = sheet.windowNumber }
    if let panel {
      state["requestedDirectory"] = directory.path
      state["panelDirectory"] = panel.directoryURL?.path
    }
    return state
  }
}
final class Fixture: NSObject, NSApplicationDelegate {
  let output: URL, directory: URL
  var documents: [String: Document] = [:], previous = Data(), commands = 0
  var timer: Timer?
  let pointerWitness = PointerWitness()
  var pointerReport: [String: Any] = [:]
  init(output: URL, directory: URL) { self.output = output; self.directory = directory }
  func makeDocument(_ id: String) -> Document {
    let display = NSScreen.screens[0].visibleFrame
    let bounds = id == "A" ? NSRect(x: display.minX + 24, y: display.midY - 110, width: 365, height: 210) :
      NSRect(x: min(display.minX + 460, display.maxX - 430), y: display.midY - 60, width: 415, height: 246)
    return Document(id: id, frame: bounds, directory: directory)
  }
  func applicationDidFinishLaunching(_ note: Notification) {
    let a = makeDocument("A"), b = makeDocument("B")
    documents = ["A": a, "B": b]
    b.window.orderFront(nil)
    a.window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    record()
    timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in self.record() }
    DispatchQueue.global().async {
      while let line = readLine() { DispatchQueue.main.async { self.command(line) } }
      DispatchQueue.main.async { NSApp.terminate(nil) }
    }
  }
  func command(_ line: String) {
    switch line {
    case "begin pointer witness": pointerReport = pointerWitness.start()
    case "finish pointer witness": pointerReport = pointerWitness.finish()
    case "front A":
      NSApp.activate(ignoringOtherApps: true)
      documents["A"]?.window.makeKeyAndOrderFront(nil)
    case "close B":
      guard let b = documents["B"], b.panel == nil else { stop("Cannot close B with a live panel") }
      b.window.close()
      documents.removeValue(forKey: "B")
    case "reopen B":
      guard documents["B"] == nil, let a = documents["A"] else { stop("Cannot reopen an existing B") }
      let b = makeDocument("B")
      documents["B"] = b
      b.window.order(.below, relativeTo: a.window.windowNumber)
    default: stop("Unknown fixture setup command")
    }
    commands += 1
    record()
  }
  func record() {
    let state: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier, "commands": commands,
      "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
      "documents": documents.mapValues { $0.snapshot }, "pointerWitness": pointerReport]
    do {
      let data = try json(state)
      if data != previous { try data.write(to: output, options: .atomic); previous = data }
    } catch { stop("Cannot record fixture state: \(error)") }
  }
}
let args = CommandLine.arguments
if args.count == 4, args[1] == "--scroll-info", let pid = Int32(args[2]), let id = CGWindowID(args[3]) {
  _ = NSApplication.shared.setActivationPolicy(.prohibited)
  do { try reportScroll(pid: pid, windowID: id) } catch { stop(String(describing: error)) }
  exit(0)
}
if args.count == 5, args[1] == "--point", let pid = Int32(args[2]), let x = Double(args[3]), let y = Double(args[4]),
   x.isFinite, y.isFinite {
  _ = NSApplication.shared.setActivationPolicy(.prohibited)
  do { try reportPoint(pid: pid, point: CGPoint(x: x, y: y)) } catch { stop(String(describing: error)) }
  exit(0)
}
if args.count == 3, args[1] == "--ax", let pid = Int32(args[2]) {
  _ = NSApplication.shared.setActivationPolicy(.prohibited)
  do { try reportAX(pid: pid) } catch { stop(String(describing: error)) }
  exit(0)
}
if args.count == 6, args[1] == "--pixel", let x = Int(args[3]), let y = Int(args[4]), ["A", "B"].contains(args[5]),
   let data = try? Data(contentsOf: URL(fileURLWithPath: args[2])), let bitmap = NSBitmapImageRep(data: data),
   x >= 0 && y >= 0 && x < bitmap.pixelsWide && y < bitmap.pixelsHigh,
   let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
  let (r,g,b) = (c.redComponent,c.greenComponent,c.blueComponent)
  let match = args[5] == "A" ? (g - r > 0.25 && g - b > 0.25) : (r - g > 0.25 && b - g > 0.3)
  guard match else { stop("Wrong window marker at \(x),\(y): \(c)") }
  exit(0)
}
guard args.count == 3 else { stop("Usage: <status.json> <new-input-directory> | --ax <fixture-pid> | --point <fixture-pid> <x> <y> | --pixel <png> <x> <y> A|B") }
let directory = URL(fileURLWithPath: args[2], isDirectory: true)
do {
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  for file in ["alpha", "beta"] {
    try Data(("Mac Use acceptance: " + file + "\n").utf8).write(to: directory.appendingPathComponent(file + ".txt"), options: .withoutOverwriting)
  }
} catch { stop("Fixture requires a new, writable input directory: \(error)") }
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let fixture = Fixture(output: URL(fileURLWithPath: args[1]), directory: directory)
app.delegate = fixture
app.run()
