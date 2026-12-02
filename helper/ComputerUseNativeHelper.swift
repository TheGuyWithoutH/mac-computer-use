import AppKit
import Carbon.HIToolbox
import ApplicationServices
import CoreGraphics
import CoreServices
import Foundation

enum CursorPulse {
  case click, drag, verticalScroll, horizontalScroll

  func size(at progress: CGFloat) -> CGSize {
    let diameter = 9 + 19 * progress
    switch self {
    case .click: return CGSize(width: diameter, height: diameter)
    case .drag: return CGSize(width: 28 - 17 * progress, height: 28 - 17 * progress)
    case .verticalScroll: return CGSize(width: diameter * 0.55, height: diameter)
    case .horizontalScroll: return CGSize(width: diameter, height: diameter * 0.55)
    }
  }
}

final class OverlayCursorView: NSView {
  // Rotation, scaling, pulse feedback and native window placement share the tip.
  static let hotspot = CGPoint(x: 48, y: 48)
  private var scaleAnchor: CGPoint { Self.hotspot }

  var pulseKind: CursorPulse = .click
  var pulseAlpha: CGFloat = 0 {
    didSet {
      needsDisplay = true
    }
  }

  var cursorScale: CGFloat = 1 {
    didSet {
      needsDisplay = true
    }
  }

  var cursorAngle: CGFloat = 0 {
    didSet {
      needsDisplay = true
    }
  }

  var pressed: Bool = false {
    didSet {
      needsDisplay = true
    }
  }

  override var isOpaque: Bool { false }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)

    // Draw feedback around the hotspot in screen axes, even while the arrow turns.
    if pulseAlpha > 0 {
      let size = pulseKind.size(at: 1 - pulseAlpha)
      let rect = NSRect(x: scaleAnchor.x - size.width / 2, y: scaleAnchor.y - size.height / 2,
                        width: size.width, height: size.height)
      let ring = NSBezierPath(ovalIn: rect)
      NSColor(calibratedWhite: 0.1, alpha: pulseAlpha * 0.5).setStroke()
      ring.lineWidth = 3
      ring.stroke()
      NSColor(calibratedWhite: 1, alpha: pulseAlpha * 0.9).setStroke()
      ring.lineWidth = 1.4
      ring.stroke()
    }

    NSGraphicsContext.saveGraphicsState()
    let transform = NSAffineTransform()
    transform.translateX(by: scaleAnchor.x, yBy: scaleAnchor.y)
    transform.rotate(byRadians: cursorAngle)
    transform.scale(by: cursorScale)
    transform.translateX(by: -scaleAnchor.x, yBy: -scaleAnchor.y)
    transform.concat()

    // A single contour gives the rounded point and its two lobes an even rim.
    let arrow = roundedPointerPath()
    if let context = NSGraphicsContext.current?.cgContext {
      context.setShadow(offset: CGSize(width: 0, height: -0.75), blur: 2,
                        color: CGColor(gray: 0, alpha: 0.32))
      context.beginTransparencyLayer(auxiliaryInfo: nil)
      context.saveGState()
      arrow.addClip()
      NSColor(calibratedWhite: pressed ? 0.21 : 0.30, alpha: 0.86).setFill()
      arrow.fill()
      NSColor(calibratedWhite: 0.98, alpha: 0.96).setStroke()
      arrow.lineWidth = 2.5
      arrow.lineJoinStyle = .round
      arrow.stroke()
      context.restoreGState()
      context.endTransparencyLayer()
    }
    NSGraphicsContext.restoreGraphicsState()
  }

  private func roundedPointerPath() -> NSBezierPath {
    // Point units from the leading edge of the upper-left rounded corner.
    // The same coordinate space is used on standard and Retina displays.
    func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
      NSPoint(x: scaleAnchor.x + x, y: scaleAnchor.y - y)
    }
    let path = NSBezierPath()
    path.move(to: point(0, 0))
    path.curve(to: point(3.55, -0.48), controlPoint1: point(0.82, -0.86), controlPoint2: point(2.20, -0.95))
    path.line(to: point(17.00, 4.20))
    path.curve(to: point(17.30, 9.94), controlPoint1: point(20.26, 5.32), controlPoint2: point(20.50, 8.50))
    path.line(to: point(12.55, 12.10))
    path.curve(to: point(12.12, 12.54), controlPoint1: point(12.34, 12.20), controlPoint2: point(12.22, 12.34))
    path.line(to: point(9.65, 17.55))
    path.curve(to: point(4.03, 17.17), controlPoint1: point(8.21, 20.48), controlPoint2: point(5.08, 20.29))
    path.line(to: point(-0.65, 3.35))
    path.curve(to: point(0, 0), controlPoint1: point(-1.10, 1.96), controlPoint2: point(-0.83, 0.84))
    path.close()
    return path
  }
}

struct ObservationCursorMotion {
  let start: CGPoint
  let target: CGPoint
  let travelDuration: TimeInterval
  static let wiggleDuration = 16 * 0.034

  init(from start: CGPoint, to target: CGPoint) {
    self.start = start
    self.target = target
    let distance = hypot(target.x - start.x, target.y - start.y)
    travelDuration = distance < 1 ? 0 : min(0.45, 0.22 + distance / 2400)
  }

  func frame(at elapsed: TimeInterval) -> (point: CGPoint, rotation: CGFloat, finished: Bool) {
    if elapsed < travelDuration {
      let progress = max(0, elapsed) / travelDuration
      let eased = progress * progress * (3 - 2 * progress)
      return (CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased), 0, false)
    }
    let wiggle = (elapsed - travelDuration) / Self.wiggleDuration
    if wiggle >= 1 { return (target, 0, true) }
    return (target, 0.14 * sin(wiggle * 4 * .pi), false)
  }
}

final class ObservationCursorAnimator {
  private var timer: Timer?

  func cancel() {
    timer?.invalidate()
    timer = nil
  }

  func start(_ motion: ObservationCursorMotion, draw: @escaping (CGPoint, CGFloat) -> Void) {
    cancel()
    let began = ProcessInfo.processInfo.systemUptime
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      let frame = motion.frame(at: ProcessInfo.processInfo.systemUptime - began)
      draw(frame.point, frame.rotation)
      if frame.finished { self.cancel() }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  deinit { timer?.invalidate() }
}

final class OverlayCursorController {
  static let shared = OverlayCursorController()
  static let observationAnimation = ObservationCursorAnimator()

  private let size = CGSize(width: 96, height: 96)
  private let hotspot = OverlayCursorView.hotspot
  private let idleHideDelay: TimeInterval = 8
  private let defaultCursorDirection: CGFloat = (3 * .pi) / 4
  private var showing = false
  private var window: NSWindow?
  private var view: OverlayCursorView? {
    window?.contentView as? OverlayCursorView
  }
  private var currentPoint: CGPoint?
  private var hideWorkItem: DispatchWorkItem?
  private var targetWindowID: CGWindowID?
  private var targetWindowLevel: NSWindow.Level = .normal

  private init() {
    NSApplication.shared.setActivationPolicy(.accessory)
  }

  func configure(for entry: WindowEntry?) {
    targetWindowID = entry?.windowID
    targetWindowLevel = .normal
    window?.level = targetWindowLevel
  }

  func showActivity(at point: CGPoint) {
    guard isFinitePoint(point) else {
      return
    }
    animate(to: point, duration: 0.22, settle: false)
    extendVisibility()
  }

  // The read response can return as soon as its screenshot and AX tree are
  // ready. AppKit continues drawing the same cursor between tool requests.
  func showObservation(in entry: WindowEntry, at point: CGPoint) {
    guard isFinitePoint(point) else { return }
    configure(for: entry)
    let start = animationStartPoint(for: point)
    let motion = ObservationCursorMotion(from: start, to: point)
    let heading = movementRotation(from: start, to: point)
    move(to: motion.travelDuration == 0 ? point : start)
    extendVisibility()
    Self.observationAnimation.start(motion) { [weak self] framePoint, rotation in
      guard let self else { return }
      if self.currentPoint != framePoint { self.place(at: framePoint) }
      self.view?.cursorAngle = heading + rotation
    }
  }

  func extendVisibility(after delay: TimeInterval? = nil) {
    scheduleIdleHide(after: delay ?? idleHideDelay)
  }

  func animate(to point: CGPoint, duration: TimeInterval = 0.16) {
    guard isFinitePoint(point) else {
      return
    }
    animate(to: point, duration: duration, settle: true)
  }

  private func animate(to point: CGPoint, duration: TimeInterval, settle: Bool) {
    guard isFinitePoint(point) else {
      return
    }
    cancelHide()
    let start = animationStartPoint(for: point)
    guard isFinitePoint(start) else {
      return
    }
    move(to: start)

    let dx = point.x - start.x
    let dy = point.y - start.y
    let distance = hypot(dx, dy)
    if distance < 1 {
      move(to: point)
      return
    }
    let adjustedDuration = min(0.45, duration + distance / 2400)
    let steps = max(Int(ceil(adjustedDuration * 60)), 1)
    for step in 1...steps {
      let progress = CGFloat(step) / CGFloat(steps)
      let eased = progress * progress * (3 - 2 * progress)
      let next = CGPoint(
        x: start.x + ((point.x - start.x) * eased),
        y: start.y + ((point.y - start.y) * eased)
      )
      move(to: next)
      RunLoop.current.run(until: Date().addingTimeInterval(adjustedDuration / Double(steps)))
    }

    currentPoint = point
    if settle {
      settleRotation()
    }
  }

  func move(to point: CGPoint) {
    guard isFinitePoint(point) else {
      return
    }
    cancelHide()
    place(at: point)
  }

  private func place(at point: CGPoint) {
    let window = ensureWindow()
    window.level = targetWindowLevel
    if let currentPoint {
      view?.cursorAngle = movementRotation(from: currentPoint, to: point)
    }
    let appKitPoint = flippedScreenPoint(point)
    guard isFinitePoint(appKitPoint) else {
      return
    }
    window.setFrameOrigin(NSPoint(x: appKitPoint.x - hotspot.x, y: appKitPoint.y - hotspot.y))
    if let targetWindowID {
      window.order(.above, relativeTo: Int(targetWindowID))
    } else {
      window.orderFront(nil)
    }
    if !showing {
      showing = true
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.12
        window.animator().alphaValue = 1
      }
    }
    currentPoint = point
  }

  func scheduleIdleHide(after delay: TimeInterval? = nil) {
    cancelHide()
    let workItem = DispatchWorkItem { [weak self] in
      guard let self, let window = self.window, self.showing else { return }
      self.showing = false
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.22
        window.animator().alphaValue = 0
      } completionHandler: {
        guard !self.showing else { return }
        window.orderOut(nil)
        self.currentPoint = nil
      }
    }
    hideWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + (delay ?? idleHideDelay), execute: workItem)
  }

  func pulse(_ kind: CursorPulse = .click) {
    _ = ensureWindow()
    view?.pulseKind = kind
    view?.pressed = true
    view?.pulseAlpha = 1
    view?.cursorScale = 0.9

    let steps = 10
    for step in 1...steps {
      let progress = CGFloat(step) / CGFloat(steps)
      let eased = progress < 0.5
        ? 4 * progress * progress * progress
        : 1 - pow(-2 * progress + 2, 3) / 2
      view?.pulseAlpha = 1 - progress
      view?.cursorScale = 0.9 + (0.1 * eased)
      RunLoop.current.run(until: Date().addingTimeInterval(1.0 / 60))
    }

    view?.pressed = false
    view?.pulseAlpha = 0
    view?.cursorScale = 1
  }

  func settleRotation() {
    guard let view else {
      return
    }
    // Rotate home along the short arc regardless of travel direction.
    let startAngle = atan2(sin(view.cursorAngle), cos(view.cursorAngle))
    guard abs(startAngle) > 0.01 else { return }
    let steps = 8
    for step in 1...steps {
      let progress = CGFloat(step) / CGFloat(steps)
      let eased = 1 - pow(1 - progress, 2)
      view.cursorAngle = startAngle * (1 - eased)
      RunLoop.current.run(until: Date().addingTimeInterval(0.022))
    }
    view.cursorAngle = 0
  }

  private func animationStartPoint(for target: CGPoint) -> CGPoint {
    var display = CGDirectDisplayID()
    var count: UInt32 = 0
    guard CGGetDisplaysWithPoint(target, 1, &display, &count) == .success, count > 0 else { return target }
    let start = currentPoint ?? flippedScreenPoint(NSEvent.mouseLocation)
    return overlayAnimationStart(from: start, to: target, on: CGDisplayBounds(display))
  }

  private func movementRotation(from start: CGPoint, to end: CGPoint) -> CGFloat {
    guard isFinitePoint(start), isFinitePoint(end) else {
      return view?.cursorAngle ?? 0
    }
    let dx = end.x - start.x
    let dy = end.y - start.y
    guard hypot(dx, dy) >= 1 else {
      return view?.cursorAngle ?? 0
    }

    let appKitDy = -dy
    let desiredDirection = atan2(appKitDy, dx)
    return desiredDirection - defaultCursorDirection
  }

  private func cancelHide() {
    hideWorkItem?.cancel()
    hideWorkItem = nil
  }

  private func ensureWindow() -> NSWindow {
    if let window {
      return window
    }

    let rect = NSRect(x: 0, y: 0, width: size.width, height: size.height)
    let window = NSPanel(
      contentRect: rect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    window.hidesOnDeactivate = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.level = targetWindowLevel
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    window.alphaValue = 0
    window.contentView = OverlayCursorView(frame: rect)
    self.window = window
    return window
  }
}

// AppKit and Quartz share the primary display's left edge. Their Y origins
// are the bottom and top of that display, even when another display sits above it.
// Both APIs report global logical points, including on mixed-density desktops.
func flippedScreenPoint(_ point: CGPoint, primaryHeight: CGFloat = CGDisplayBounds(CGMainDisplayID()).height) -> CGPoint {
  CGPoint(x: point.x, y: primaryHeight - point.y)
}

func overlayAnimationStart(from previous: CGPoint, to target: CGPoint, on display: CGRect) -> CGPoint {
  if display.contains(previous) { return previous }
  // A newly shown cursor belongs on the target's display from its first frame.
  return CGPoint(x: max(display.minX, target.x - 26), y: min(display.maxY - 1, target.y + 22))
}

func isFinitePoint(_ point: CGPoint) -> Bool {
  point.x.isFinite && point.y.isFinite
}

struct WindowEntry {
  let pid: pid_t
  let windowID: CGWindowID
  let ownerName: String
  let title: String?
  let bounds: CGRect
}

struct AppMetadata {
  let path: String
  let bundleId: String?
  let displayName: String
  let lastUsed: Date?
  let lastUsedRaw: String?
  let useCount: Int?
}

struct Request: Decodable {
  let id: String
  let method: String
  let params: [String: JSONValue]
}

struct Response: Encodable {
  let id: String
  let ok: Bool
  let result: ResultPayload?
  let error: String?
}

struct ResultPayload: Encodable {
  let ok: Bool
  var toolName: String
  let app: AppPayload?
  let snapshot: SnapshotPayload?
  let artifacts: ArtifactsPayload?
  var data: [String: JSONValue]?
  var warnings: [String]
  let meta: MetaPayload
  let error: ErrorPayload?
}

struct AppPayload: Encodable {
  let name: String?
  let bundleId: String?
  let pid: Int?
}

struct SnapshotPayload: Encodable {
  let windowTitle: String?
  let treeText: String
  let elements: [ElementPayload]
  var windowId: CGWindowID?
  var sheets: [SheetPayload]?
}

struct SheetPayload: Encodable {
  let ref: String
  let role: String
  let title: String?
}

struct ElementPayload: Encodable {
  let index: String
  let id: String?
  let role: String?
  let title: String?
  let description: String?
  let value: JSONValue?
  let help: String?
  let enabled: Bool?
  let focused: Bool?
  let settable: Bool?
  let actions: [String]?
  let bounds: BoundsPayload?
}

struct BoundsPayload: Encodable {
  let x: Double
  let y: Double
  let width: Double
  let height: Double
}

struct ArtifactsPayload: Encodable {
  let screenshotMimeType: String?
  let screenshotBase64: String?
}

struct AXSnapshotData {
  let treeText: String
  let elements: [ElementPayload]
  let warnings: [String]
}

struct MetaPayload: Encodable {
  let observedShape: String
  let rawText: String?
}

struct ErrorPayload: Encodable {
  let code: String
  let message: String
  let retryable: Bool
}

enum JSONValue: Codable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case object([String: JSONValue])
  case array([JSONValue])
  case null

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode([String: JSONValue].self) {
      self = .object(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = .null
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .string(let value):
      try container.encode(value)
    case .number(let value):
      try container.encode(value)
    case .bool(let value):
      try container.encode(value)
    case .object(let value):
      try container.encode(value)
    case .array(let value):
      try container.encode(value)
    case .null:
      try container.encodeNil()
    }
  }
}

let decoder = JSONDecoder()
let encoder = JSONEncoder()

let windowEntriesCacheTTL: TimeInterval = 0.2
let appMetadataCacheTTL: TimeInterval = 30
let appActivationDelayMicros: useconds_t = 60_000
let clickIntervalDelayMicros: useconds_t = 20_000
let actionSettleDelayMicros: useconds_t = 60_000
let revealSettleDelayMicros: useconds_t = 35_000
let keyRepeatDelayMicros: useconds_t = 15_000

var cachedWindowEntries: [WindowEntry] = []
var cachedWindowEntriesAt: Date?
var cachedAppMetadataIndex: [String: AppMetadata] = [:]
var cachedAppMetadataAt: Date?

func waitForAsyncResult(
  timeout: TimeInterval,
  pollInterval: TimeInterval = 0.01,
  isFinished: () -> Bool
) -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while !isFinished() {
    if Date() >= deadline {
      return false
    }
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(pollInterval))
  }
  return true
}

func writeResponse(_ response: Response) {
  guard let data = try? encoder.encode(response), let line = String(data: data, encoding: .utf8) else {
    return
  }
  FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func makeErrorResult(toolName: String, code: String, message: String) -> ResultPayload {
  ResultPayload(
    ok: false,
    toolName: toolName,
    app: nil,
    snapshot: nil,
    artifacts: nil,
    data: nil,
    warnings: [],
    meta: MetaPayload(observedShape: "text_error", rawText: message),
    error: ErrorPayload(code: code, message: message, retryable: false)
  )
}

func windowEntries() -> [WindowEntry] {
  if let cachedAt = cachedWindowEntriesAt,
    Date().timeIntervalSince(cachedAt) < windowEntriesCacheTTL
  {
    return cachedWindowEntries
  }

  guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]]
  else {
    return []
  }

  let entries: [WindowEntry] = infoList.compactMap { info -> WindowEntry? in
    guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID > 0 else {
      return nil
    }
    guard let ownerName = info[kCGWindowOwnerName as String] as? String, !ownerName.isEmpty else {
      return nil
    }

    let layer = info[kCGWindowLayer as String] as? Int ?? 0
    if layer != 0 {
      return nil
    }

    guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any] else {
      return nil
    }

    let width = boundsDict["Width"] as? Double ?? 0
    let height = boundsDict["Height"] as? Double ?? 0
    if width < 20 || height < 20 {
      return nil
    }

    let x = boundsDict["X"] as? Double ?? 0
    let y = boundsDict["Y"] as? Double ?? 0
    let bounds = CGRect(x: x, y: y, width: width, height: height)

    let title = info[kCGWindowName as String] as? String
    let windowID = info[kCGWindowNumber as String] as? UInt32 ?? 0
    return WindowEntry(pid: ownerPID, windowID: windowID, ownerName: ownerName, title: title, bounds: bounds)
  }

  cachedWindowEntries = entries
  cachedWindowEntriesAt = Date()
  return entries
}

func refreshWindowEntries() -> [WindowEntry] {
  cachedWindowEntries = []
  cachedWindowEntriesAt = nil
  return windowEntries()
}

func runningApp(for pid: pid_t) -> NSRunningApplication? {
  NSRunningApplication(processIdentifier: pid)
}

func metadataDateFormatter() -> DateFormatter {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
  return formatter
}

func shell(_ launchPath: String, _ arguments: [String]) -> String? {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: launchPath)
  process.arguments = arguments

  let stdout = Pipe()
  process.standardOutput = stdout
  process.standardError = Pipe()

  do {
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      return nil
    }

    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
  } catch {
    return nil
  }
}

func appDisplayName(_ app: NSRunningApplication) -> String {
  app.localizedName ?? app.bundleIdentifier ?? "Unknown App"
}

func normalizeMetadataString(_ raw: Any?) -> String? {
  if let value = raw as? String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != "(null)", trimmed != "null", !trimmed.isEmpty else {
      return nil
    }
    if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2 {
      return String(trimmed.dropFirst().dropLast())
    }
    return trimmed
  }
  return nil
}

func installedApplicationPaths() -> [String] {
  let fileManager = FileManager.default
  let roots = [
    "/Applications",
    "/System/Applications",
    "/System/Applications/Utilities",
    "\(NSHomeDirectory())/Applications",
  ]

  var paths = Set<String>()
  for app in NSWorkspace.shared.runningApplications {
    if let bundlePath = app.bundleURL?.path, bundlePath.hasSuffix(".app") {
      paths.insert(bundlePath)
    }
  }

  for root in roots {
    guard let enumerator = fileManager.enumerator(
      at: URL(fileURLWithPath: root),
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) else {
      continue
    }

    while let url = enumerator.nextObject() as? URL {
      if url.pathExtension == "app" {
        paths.insert(url.path)
        enumerator.skipDescendants()
      }
    }
  }

  return Array(paths)
}

func mdlsMetadata(for appPath: String) -> AppMetadata? {
  guard let output = shell(
    "/usr/bin/mdls",
    [
      "-raw",
      "-name", "kMDItemCFBundleIdentifier",
      "-name", "kMDItemDisplayName",
      "-name", "kMDItemLastUsedDate",
      "-name", "kMDItemUseCount",
      appPath,
    ]
  ) else {
    return nil
  }

  let lines = output
    .split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\0" })
    .map(String.init)
  guard lines.count >= 4 else {
    return nil
  }

  let formatter = metadataDateFormatter()

  let bundleId = normalizeMetadataString(lines[0])
  let displayName = normalizeMetadataString(lines[1]) ?? URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
  let lastUsedRaw = normalizeMetadataString(lines[2])
  let lastUsed = lastUsedRaw.flatMap { formatter.date(from: $0) }
  let useCount = normalizeMetadataString(lines[3]).flatMap(Int.init)

  return AppMetadata(
    path: appPath,
    bundleId: bundleId,
    displayName: displayName,
    lastUsed: lastUsed,
    lastUsedRaw: lastUsedRaw,
    useCount: useCount
  )
}

func mdQueryMetadata(for item: MDItem, formatter: DateFormatter) -> AppMetadata? {
  let path = normalizeMetadataString(MDItemCopyAttribute(item, kMDItemPath as CFString))
  let bundleId = normalizeMetadataString(MDItemCopyAttribute(item, kMDItemCFBundleIdentifier as CFString))
  let displayName = normalizeMetadataString(MDItemCopyAttribute(item, kMDItemDisplayName as CFString))
    ?? path.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
  let lastUsedDate = MDItemCopyAttribute(item, kMDItemLastUsedDate as CFString) as? Date
  let lastUsedRaw = lastUsedDate.map { formatter.string(from: $0) }
  let useCount = (MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? NSNumber)?.intValue

  guard let path, let displayName else {
    return nil
  }

  return AppMetadata(
    path: path,
    bundleId: bundleId,
    displayName: displayName,
    lastUsed: lastUsedDate,
    lastUsedRaw: lastUsedRaw,
    useCount: useCount
  )
}

func mdQueryAppMetadataIndex() -> [String: AppMetadata] {
  let formatter = metadataDateFormatter()
  let queryString = "kMDItemContentType == 'com.apple.application-bundle'"
  let sortingAttrs = [kMDItemLastUsedDate as CFString] as CFArray
  guard let query = MDQueryCreate(kCFAllocatorDefault, queryString as CFString, nil, sortingAttrs) else {
    return [:]
  }

  MDQuerySetSearchScope(query, [kMDQueryScopeComputerIndexed] as CFArray, 0)
  MDQuerySetMaxCount(query, 400)
  guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else {
    return [:]
  }

  var byBundleId: [String: AppMetadata] = [:]
  let resultCount = MDQueryGetResultCount(query)
  if resultCount <= 0 {
    return byBundleId
  }

  for index in 0..<resultCount {
    guard let rawItem = MDQueryGetResultAtIndex(query, index) else {
      continue
    }
    let item = unsafeBitCast(rawItem, to: MDItem.self)
    guard let metadata = mdQueryMetadata(for: item, formatter: formatter),
      let bundleId = metadata.bundleId
    else {
      continue
    }

    if let existing = byBundleId[bundleId] {
      let existingScore = (existing.lastUsed?.timeIntervalSince1970 ?? 0) + Double(existing.useCount ?? 0)
      let metadataScore = (metadata.lastUsed?.timeIntervalSince1970 ?? 0) + Double(metadata.useCount ?? 0)
      if metadataScore > existingScore {
        byBundleId[bundleId] = metadata
      }
    } else {
      byBundleId[bundleId] = metadata
    }
  }

  return byBundleId
}

func appMetadataIndex() -> [String: AppMetadata] {
  if let cachedAt = cachedAppMetadataAt,
    Date().timeIntervalSince(cachedAt) < appMetadataCacheTTL
  {
    return cachedAppMetadataIndex
  }

  var byBundleId = mdQueryAppMetadataIndex()

  if byBundleId.isEmpty {
    for path in installedApplicationPaths() {
      guard let metadata = mdlsMetadata(for: path), let bundleId = metadata.bundleId else {
        continue
      }

      if let existing = byBundleId[bundleId] {
        let existingScore = (existing.lastUsed?.timeIntervalSince1970 ?? 0) + Double(existing.useCount ?? 0)
        let metadataScore = (metadata.lastUsed?.timeIntervalSince1970 ?? 0) + Double(metadata.useCount ?? 0)
        if metadataScore > existingScore {
          byBundleId[bundleId] = metadata
        }
      } else {
        byBundleId[bundleId] = metadata
      }
    }
  }

  cachedAppMetadataIndex = byBundleId
  cachedAppMetadataAt = Date()
  return byBundleId
}

func appIdentityKey(_ app: NSRunningApplication) -> String {
  if let bundleId = app.bundleIdentifier, !bundleId.isEmpty {
    return bundleId
  }
  return appDisplayName(app).lowercased()
}

func appScore(_ app: NSRunningApplication, visiblePIDs: Set<pid_t>, frontmostPID: pid_t?) -> Int {
  var score = 0
  if app.processIdentifier == frontmostPID {
    score += 100
  }
  if visiblePIDs.contains(app.processIdentifier) {
    score += 50
  }
  if app.activationPolicy == .regular {
    score += 20
  }
  if app.bundleIdentifier != nil {
    score += 5
  }
  return score
}

func isLikelyUserFacingApp(_ app: NSRunningApplication, visiblePIDs: Set<pid_t>, frontmostPID: pid_t?) -> Bool {
  let bundleId = app.bundleIdentifier?.lowercased() ?? ""
  let name = appDisplayName(app).lowercased()

  let excludedBundleFragments = [
    ".helper",
    ".agent",
    ".uiagent",
    ".xpc",
    ".daemon",
  ]
  if excludedBundleFragments.contains(where: { bundleId.contains($0) }) {
    return false
  }

  let excludedBundleIDs = [
    "com.apple.windowmanager",
    "com.apple.dock",
    "com.apple.systemuiserver",
  ]
  if excludedBundleIDs.contains(bundleId) {
    return false
  }

  if app.processIdentifier == frontmostPID || visiblePIDs.contains(app.processIdentifier) {
    return true
  }

  guard app.activationPolicy == .regular else {
    return false
  }

  let excludedNameFragments = [
    " helper",
    "agent",
    "server",
    "pty-host",
    "filewatcher",
    "shared-process",
    "notification",
    "windowmanager",
    "systemuiserver",
    "control center",
    "centre de contrôle",
    "centre de notifications",
    "dock",
    "spotlight",
    "storeuid",
    "wifi",
    "wi-fi",
  ]
  if excludedNameFragments.contains(where: { name.contains($0) }) {
    return false
  }

  return true
}

func listAppsResult() -> ResultPayload {
  let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
  let visiblePIDs = Set(windowEntries().map(\.pid))
  let metadataByBundleId = appMetadataIndex()
  var uniqueApps: [String: NSRunningApplication] = [:]

  for app in NSWorkspace.shared.runningApplications {
    guard !app.isTerminated else {
      continue
    }
    guard app.bundleIdentifier != nil || app.localizedName != nil else {
      continue
    }
    guard isLikelyUserFacingApp(app, visiblePIDs: visiblePIDs, frontmostPID: frontmostPID) else {
      continue
    }

    let key = appIdentityKey(app)
    if let existing = uniqueApps[key] {
      if appScore(app, visiblePIDs: visiblePIDs, frontmostPID: frontmostPID) > appScore(existing, visiblePIDs: visiblePIDs, frontmostPID: frontmostPID) {
        uniqueApps[key] = app
      }
    } else {
      uniqueApps[key] = app
    }
  }

  var appObjects: [[String: JSONValue]] = Array(uniqueApps.values)
    .sorted {
      let leftScore = appScore($0, visiblePIDs: visiblePIDs, frontmostPID: frontmostPID)
      let rightScore = appScore($1, visiblePIDs: visiblePIDs, frontmostPID: frontmostPID)
      if leftScore != rightScore {
        return leftScore > rightScore
      }
      let leftName = appDisplayName($0)
      let rightName = appDisplayName($1)
      return leftName.localizedCaseInsensitiveCompare(rightName) == .orderedAscending
    }
    .map { app in
      let metadata = app.bundleIdentifier.flatMap { metadataByBundleId[$0] }
      var object: [String: JSONValue] = [
        "name": .string(metadata?.displayName ?? appDisplayName(app)),
        "bundleId": app.bundleIdentifier.map(JSONValue.string) ?? .null,
        "pid": .number(Double(app.processIdentifier)),
        "running": .bool(true),
        "frontmost": .bool(app.processIdentifier == frontmostPID),
        "visible": .bool(visiblePIDs.contains(app.processIdentifier)),
      ]
      if let lastUsedRaw = metadata?.lastUsedRaw {
        object["lastUsed"] = .string(lastUsedRaw)
      }
      if let useCount = metadata?.useCount {
        object["uses"] = .number(Double(useCount))
      }
      return object
    }

  let knownBundleIds = Set(appObjects.compactMap { object -> String? in
    if case .string(let bundleId)? = object["bundleId"] {
      return bundleId
    }
    return nil
  })

  let recentNonRunning = metadataByBundleId.values
    .filter { metadata in
      guard let bundleId = metadata.bundleId, metadata.lastUsed != nil else {
        return false
      }
      return !knownBundleIds.contains(bundleId)
    }
    .sorted {
      if $0.lastUsed != $1.lastUsed {
        return ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast)
      }
      return ($0.useCount ?? 0) > ($1.useCount ?? 0)
    }
    .prefix(20)

  for metadata in recentNonRunning {
    var object: [String: JSONValue] = [
      "name": .string(metadata.displayName),
      "bundleId": metadata.bundleId.map(JSONValue.string) ?? .null,
      "running": .bool(false),
      "frontmost": .bool(false),
      "visible": .bool(false),
    ]
    if let lastUsedRaw = metadata.lastUsedRaw {
      object["lastUsed"] = .string(lastUsedRaw)
    }
    if let useCount = metadata.useCount {
      object["uses"] = .number(Double(useCount))
    }
    appObjects.append(object)
  }

  let apps = appObjects
    .sorted { left, right in
      let leftRunning = if case .bool(let value)? = left["running"] { value } else { false }
      let rightRunning = if case .bool(let value)? = right["running"] { value } else { false }
      if leftRunning != rightRunning {
        return leftRunning && !rightRunning
      }

      let leftFrontmost = if case .bool(let value)? = left["frontmost"] { value } else { false }
      let rightFrontmost = if case .bool(let value)? = right["frontmost"] { value } else { false }
      if leftFrontmost != rightFrontmost {
        return leftFrontmost && !rightFrontmost
      }

      let leftVisible = if case .bool(let value)? = left["visible"] { value } else { false }
      let rightVisible = if case .bool(let value)? = right["visible"] { value } else { false }
      if leftVisible != rightVisible {
        return leftVisible && !rightVisible
      }

      let leftLastUsed = left["lastUsed"].flatMap { if case .string(let value) = $0 { value } else { nil } } ?? ""
      let rightLastUsed = right["lastUsed"].flatMap { if case .string(let value) = $0 { value } else { nil } } ?? ""
      if leftLastUsed != rightLastUsed {
        return leftLastUsed > rightLastUsed
      }

      let leftUses = left["uses"].flatMap { if case .number(let value) = $0 { value } else { nil } } ?? 0
      let rightUses = right["uses"].flatMap { if case .number(let value) = $0 { value } else { nil } } ?? 0
      if leftUses != rightUses {
        return leftUses > rightUses
      }

      let leftName = left["name"].flatMap { if case .string(let value) = $0 { value } else { nil } } ?? ""
      let rightName = right["name"].flatMap { if case .string(let value) = $0 { value } else { nil } } ?? ""
      return leftName.localizedCaseInsensitiveCompare(rightName) == .orderedAscending
    }
    .map(JSONValue.object)

  let rawText = apps.compactMap { value -> String? in
    guard case .object(let object) = value else { return nil }
    guard case .string(let name)? = object["name"] else { return nil }
    let bundleText: String
    if case .string(let bundleId)? = object["bundleId"] {
      bundleText = bundleId
    } else {
      bundleText = "<unknown>"
    }
    var flags: [String] = []
    if case .bool(true)? = object["running"] {
      flags.append("running")
    }
    if case .string(let lastUsed)? = object["lastUsed"] {
      flags.append("last-used=\(String(lastUsed.prefix(10)))")
    }
    if case .number(let uses)? = object["uses"] {
      flags.append("uses=\(Int(uses))")
    }
    return "\(name) — \(bundleText) [\(flags.joined(separator: ", "))]"
  }.joined(separator: "\n")

  return ResultPayload(
    ok: true,
    toolName: "list_apps",
    app: nil,
    snapshot: nil,
    artifacts: nil,
    data: ["apps": .array(apps)],
    warnings: [],
    meta: MetaPayload(observedShape: "text", rawText: rawText),
    error: nil
  )
}

func resolveApp(_ ref: String) -> NSRunningApplication? {
  let runningApps = NSWorkspace.shared.runningApplications
  if let exactBundle = NSRunningApplication.runningApplications(withBundleIdentifier: ref).first {
    return exactBundle
  }
  if let exact = runningApps.first(where: { $0.bundleIdentifier == ref || $0.localizedName == ref }) {
    return exact
  }
  let lowered = ref.lowercased()
  return runningApps.first {
    $0.bundleIdentifier?.lowercased() == lowered || $0.localizedName?.lowercased() == lowered
  }
}

func resolveWindowEntry(_ ref: String) -> WindowEntry? {
  let lowered = ref.lowercased()
  return windowEntries().first { entry in
    let ownerMatch = entry.ownerName.lowercased() == lowered
    let titleMatch = entry.title?.lowercased() == lowered
    return ownerMatch || titleMatch
  }
}

func windowInfo(for pid: pid_t) -> WindowEntry? {
  let candidates = windowEntries().filter { $0.pid == pid }
  guard candidates.count > 1 else { return candidates.first }
  let focused = runningApp(for: pid).map(axRootElement(for:))
  return selectWindow(candidates, focusedBounds: focused.flatMap(axBounds),
                      focusedTitle: focused.flatMap { axString($0, kAXTitleAttribute as String) })
}

func selectWindow(_ candidates: [WindowEntry], focusedBounds: BoundsPayload?, focusedTitle: String?) -> WindowEntry? {
  if let bounds = focusedBounds {
    let matches = candidates.filter {
      abs($0.bounds.minX - bounds.x) <= 1 && abs($0.bounds.minY - bounds.y) <= 1 &&
      abs($0.bounds.width - bounds.width) <= 1 && abs($0.bounds.height - bounds.height) <= 1
    }
    if let match = matches.first(where: { $0.title == focusedTitle }) ?? matches.first { return match }
  }
  if let title = focusedTitle, !title.isEmpty {
    let matches = candidates.filter { $0.title == title }
    if matches.count == 1 { return matches[0] }
  }
  return candidates.max {
    let leftArea = $0.bounds.width * $0.bounds.height
    let rightArea = $1.bounds.width * $1.bounds.height
    return leftArea == rightArea ? $0.windowID < $1.windowID : leftArea < rightArea
  }
}

func resolvedWindowInfo(appRef: String) -> WindowEntry? {
  (resolveApp(appRef).flatMap { windowInfo(for: $0.processIdentifier) }) ?? resolveWindowEntry(appRef)
}

func windowCenter(_ entry: WindowEntry) -> CGPoint {
  CGPoint(x: entry.bounds.midX, y: entry.bounds.midY)
}

func observationPoint(in entry: WindowEntry, elements: [ElementPayload]) -> CGPoint {
  var editable: CGPoint?
  for element in elements {
    guard let bounds = element.bounds, bounds.width > 0, bounds.height > 0 else { continue }
    let point = keyboardFocusPoint(role: element.role, bounds: bounds)
    guard entry.bounds.contains(point) else { continue }
    if element.focused == true { return point }
    if editable == nil && (element.settable == true || element.role == kAXTextFieldRole as String || element.role == kAXTextAreaRole as String) {
      editable = point
    }
  }
  return editable ?? windowCenter(entry)
}

func quartzDisplayFrames() -> [CGRect] {
  let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
  return NSScreen.screens.map { screen in
    let frame = screen.frame
    let origin = flippedScreenPoint(CGPoint(x: frame.minX, y: frame.maxY), primaryHeight: primaryHeight)
    return CGRect(origin: origin, size: frame.size)
  }
}

func stageManagerDisplay(for thumbnail: CGRect, displays: [CGRect]) -> CGRect? {
  guard !thumbnail.isEmpty, thumbnail.width <= 340, thumbnail.height <= 220 else { return nil }
  let center = CGPoint(x: thumbnail.midX, y: thumbnail.midY)
  if let display = displays.first(where: { $0.contains(center) }) {
    return thumbnail.minX < display.minX + 180 ? display : nil
  }
  // Hidden strips have been observed up to one thumbnail-width left of the screen.
  return displays.first {
    center.y >= $0.minY && center.y < $0.maxY && thumbnail.minX >= $0.minX - 340 && thumbnail.maxX <= $0.minX
  }
}

func stageButtonDistance(thumbnail: CGRect, button: CGRect, display: CGRect, displays: [CGRect]) -> CGFloat? {
  guard stageManagerDisplay(for: button, displays: displays) == display else { return nil }
  let overlapY = min(thumbnail.maxY, button.maxY) - max(thumbnail.minY, button.minY)
  guard overlapY >= min(thumbnail.height, button.height) / 2 else { return nil }
  // A visible thumbnail and action button should share the same part of the strip.
  if thumbnail.midX >= display.minX && button.midX >= display.minX && !button.intersects(thumbnail) { return nil }
  return hypot(thumbnail.midX - button.midX, thumbnail.midY - button.midY)
}

func windowManagerPID() -> pid_t? {
  let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] ?? []
  return infoList.compactMap { info -> pid_t? in
    guard (info[kCGWindowOwnerName as String] as? String) == "WindowManager" else {
      return nil
    }
    return info[kCGWindowOwnerPID as String] as? pid_t
  }.first
}

func axElementArray(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
  (axValue(element, attribute) as? [AXUIElement]) ?? []
}

func axFrame(_ element: AXUIElement) -> CGRect? {
  guard let value = axTypedValue(element, "AXFrame") else {
    return nil
  }

  var rect = CGRect.zero
  guard AXValueGetValue(value, .cgRect, &rect) else {
    return nil
  }
  return rect
}

func collectStageManagerButtons(_ element: AXUIElement, into output: inout [AXUIElement], depth: Int = 0) {
  if depth > 8 {
    return
  }

  if axActions(element).contains("AXAddToStage") {
    output.append(element)
  }

  for child in axElementArray(element, kAXChildrenAttribute as String) {
    collectStageManagerButtons(child, into: &output, depth: depth + 1)
  }
  for child in axElementArray(element, "AXContents") {
    collectStageManagerButtons(child, into: &output, depth: depth + 1)
  }
  for child in axElementArray(element, "AXWindows") {
    collectStageManagerButtons(child, into: &output, depth: depth + 1)
  }
}

func stageManagerButton(for entry: WindowEntry, display: CGRect, displays: [CGRect]) -> AXUIElement? {
  guard let pid = windowManagerPID() else {
    return nil
  }

  let root = AXUIElementCreateApplication(pid)
  var buttons: [AXUIElement] = []
  collectStageManagerButtons(root, into: &buttons)
  let matches = buttons.compactMap { button -> (element: AXUIElement, distance: CGFloat)? in
    guard let frame = axFrame(button),
      let distance = stageButtonDistance(thumbnail: entry.bounds, button: frame, display: display, displays: displays)
    else { return nil }
    return (button, distance)
  }
  return matches.min { $0.distance < $1.distance }?.element
}

func addStageManagerThumbnailToCurrentStack(entry: WindowEntry, display: CGRect, displays: [CGRect]) -> WindowEntry? {
  guard let button = stageManagerButton(for: entry, display: display, displays: displays) else { return nil }
  let previousFrontmost = frontmostPID().flatMap { NSRunningApplication(processIdentifier: $0) }
  let addError = AXUIElementPerformAction(button, "AXAddToStage" as CFString)
  usleep(appActivationDelayMicros)

  var refreshedEntry = refreshWindowEntries().first { $0.windowID == entry.windowID && $0.pid == entry.pid }
  if addError == .success, let currentEntry = refreshedEntry, stageManagerDisplay(for: currentEntry.bounds, displays: displays) == display {
    _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
    usleep(appActivationDelayMicros)
    refreshedEntry = refreshWindowEntries().first { $0.windowID == entry.windowID && $0.pid == entry.pid }
  }

  if let previousFrontmost, let current = frontmostPID(), current != previousFrontmost.processIdentifier,
    current == entry.pid || current == windowManagerPID() {
    _ = activateForInput(previousFrontmost)
  }

  return refreshedEntry
}

struct WindowCapture {
  let entry: WindowEntry
  let image: ArtifactsPayload?
  let warning: String?
}

func captureStageThumbnail(_ entry: WindowEntry, displays: [CGRect], backgroundOnly: Bool = false,
                          readFullSize: () -> ArtifactsPayload?, materialize: () -> WindowEntry?,
                          capture: (WindowEntry) -> ArtifactsPayload?) -> WindowCapture {
  if let image = readFullSize() {
    return WindowCapture(entry: entry, image: image, warning: nil)
  }
  guard !backgroundOnly else {
    return WindowCapture(entry: entry, image: nil,
      warning: "A full-size screenshot was unavailable in the background. The window was left on its current stage.")
  }
  let refreshed = materialize() ?? entry
  if stageManagerDisplay(for: refreshed.bounds, displays: displays) != nil ||
    (refreshed.bounds.width <= entry.bounds.width + 1 && refreshed.bounds.height <= entry.bounds.height + 1) {
    return WindowCapture(entry: refreshed, image: nil,
      warning: "Only thumbnail-sized window bounds were available. Bring the window onto the current stage and refresh before using screenshot coordinates.")
  }
  let image = capture(refreshed)
  return WindowCapture(entry: refreshed, image: image,
    warning: image == nil ? "The window bounds changed, but a full-size screenshot could not be verified. Refresh the window state before using screenshot coordinates." : nil)
}

func readWindowCapture(app: NSRunningApplication?, entry: WindowEntry, backgroundOnly: Bool, exactWindow: AXUIElement? = nil) -> WindowCapture {
  let displays = quartzDisplayFrames()
  guard let display = stageManagerDisplay(for: entry.bounds, displays: displays) else {
    var warning: String?
    let image = captureWindowScreenshot(entry, backgroundOnly: backgroundOnly) { warning = $0 }
    return WindowCapture(entry: entry, image: image, warning: warning)
  }
  return captureStageThumbnail(entry, displays: displays, backgroundOnly: backgroundOnly, readFullSize: {
    guard let app, app.processIdentifier == entry.pid else { return nil }
    let window = exactWindow ?? axRootElement(for: app)
    if let title = entry.title, !title.isEmpty, let axTitle = axString(window, kAXTitleAttribute as String),
      !axTitle.isEmpty, axTitle != title { return nil }
    guard axString(window, kAXRoleAttribute as String) == kAXWindowRole as String,
      let bounds = axBounds(window) else { return nil }
    // An ordinary small foreground window can also happen to sit at the screen edge.
    let isSmallForegroundWindow = frontmostPID() == entry.pid &&
      abs(bounds.x - entry.bounds.minX) <= 1 && abs(bounds.y - entry.bounds.minY) <= 1 &&
      abs(bounds.width - entry.bounds.width) <= 1 && abs(bounds.height - entry.bounds.height) <= 1
    guard isSmallForegroundWindow ||
      (bounds.width > entry.bounds.width + 1 && bounds.height > entry.bounds.height + 1) else { return nil }
    return captureWindowScreenshot(entry, verifying: CGSize(width: bounds.width, height: bounds.height), backgroundOnly: backgroundOnly)
  }, materialize: {
    guard app?.processIdentifier == entry.pid else { return nil }
    return addStageManagerThumbnailToCurrentStack(entry: entry, display: display, displays: displays)
  }, capture: { captureWindowScreenshot($0, verifying: $0.bounds.size) })
}

func screenPoint(forScreenshotPoint point: CGPoint, windowBounds: CGRect) -> CGPoint {
  CGPoint(x: windowBounds.minX + point.x, y: windowBounds.minY + point.y)
}

func axValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
  var value: CFTypeRef?
  let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
  guard error == .success else {
    return nil
  }
  return value
}

func axElementValue(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
  guard let value = axValue(element, attribute) else {
    return nil
  }
  return unsafeBitCast(value, to: AXUIElement.self)
}

func axTypedValue(_ element: AXUIElement, _ attribute: String) -> AXValue? {
  guard let value = axValue(element, attribute) else {
    return nil
  }
  return unsafeBitCast(value, to: AXValue.self)
}

func axString(_ element: AXUIElement, _ attribute: String) -> String? {
  axValue(element, attribute) as? String
}

func axBool(_ element: AXUIElement, _ attribute: String) -> Bool? {
  axValue(element, attribute) as? Bool
}

func axChildren(_ element: AXUIElement) -> [AXUIElement] {
  (axValue(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
}

func axParent(_ element: AXUIElement) -> AXUIElement? {
  axElementValue(element, kAXParentAttribute as String)
}

func axActions(_ element: AXUIElement) -> [String] {
  var actions: CFArray?
  let error = AXUIElementCopyActionNames(element, &actions)
  guard error == .success, let actions else {
    return []
  }
  return actions as? [String] ?? []
}

func axBounds(_ element: AXUIElement) -> BoundsPayload? {
  guard let positionValue = axTypedValue(element, kAXPositionAttribute as String),
    let sizeValue = axTypedValue(element, kAXSizeAttribute as String)
  else {
    return nil
  }

  var point = CGPoint.zero
  var size = CGSize.zero
  guard AXValueGetValue(positionValue, .cgPoint, &point), AXValueGetValue(sizeValue, .cgSize, &size) else {
    return nil
  }

  return BoundsPayload(x: point.x, y: point.y, width: size.width, height: size.height)
}

func axIsSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
  var settable: DarwinBoolean = false
  let error = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
  return error == .success && settable.boolValue
}

func axRootElement(for app: NSRunningApplication) -> AXUIElement {
  let appElement = AXUIElementCreateApplication(app.processIdentifier)
  if let focusedWindow = axElementValue(appElement, kAXFocusedWindowAttribute as String) {
    return focusedWindow
  }
  if let mainWindow = axElementValue(appElement, kAXMainWindowAttribute as String) {
    return mainWindow
  }
  return appElement
}

func axFocusedElement(for app: NSRunningApplication) -> AXUIElement? {
  let appElement = AXUIElementCreateApplication(app.processIdentifier)
  if let focusedElement = axElementValue(appElement, kAXFocusedUIElementAttribute as String) {
    return focusedElement
  }
  return nil
}

// Values belong to one visit in one AX traversal. The same sample determines
// presentation, semantic identity and the emitted payload for that node.
final class AXPresentationNode {
  let element: AXUIElement
  private(set) var readable = true
  private static let names: [String] = [
    kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute, kAXIdentifierAttribute,
    kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute,
    kAXEnabledAttribute, kAXFocusedAttribute, kAXPositionAttribute, kAXSizeAttribute
  ]
  private static let attributes = names as CFArray
  private var values: [String: AnyObject] = [:]
  lazy var actions = axActions(element)

  init(_ element: AXUIElement) {
    self.element = element
    var output: CFArray?
    let status = AXUIElementCopyMultipleAttributeValues(element, Self.attributes, [], &output)
    if status == .success, let array = output as? [AnyObject], array.count == Self.names.count {
      for (name, value) in zip(Self.names, array) {
        let type = CFGetTypeID(value)
        if type == CFNullGetTypeID() { continue }
        if type == AXValueGetTypeID(), AXValueGetType(unsafeBitCast(value, to: AXValue.self)) == .axError { continue }
        values[name] = value
      }
    } else if status == .notImplemented {
      // Some providers implement individual attributes but not the batch call.
      for name in Self.names { values[name] = axValue(element, name) }
    } else {
      readable = false
    }
  }

  func string(_ attribute: String) -> String? { values[attribute] as? String }
  func flag(_ attribute: String) -> Bool? { values[attribute] as? Bool }
  var value: CFTypeRef? { values[kAXValueAttribute as String] }
  var role: String? { string(kAXRoleAttribute as String) }

  var bounds: BoundsPayload? {
    guard let p = values[kAXPositionAttribute as String], let s = values[kAXSizeAttribute as String],
      CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &point),
      AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size) else { return nil }
    return BoundsPayload(x: point.x, y: point.y, width: size.width, height: size.height)
  }
}

struct AXChildPage {
  var elements: [AXUIElement] = []
  var earlierColumns = Set<Int>()
  var truncated = false
  var unreadable = false
}

// One lookahead distinguishes a complete list from a truncated one. Never copy
// an entire rows/children array just to count it or throw most of it away.
func axChildPage(_ element: AXUIElement, _ attribute: String = kAXChildrenAttribute as String,
                 start: Int = 0, limit: Int) -> AXChildPage {
  guard limit > 0 else { return AXChildPage() }
  var values: CFArray?
  let status = AXUIElementCopyAttributeValues(element, attribute as CFString, start, limit + 1, &values)
  guard status == .success, let list = values as? [AnyObject] else {
    return AXChildPage(unreadable: status == .cannotComplete || status == .invalidUIElement || status == .notImplemented)
  }
  let children = list.prefix(limit).compactMap { value -> AXUIElement? in
    guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return unsafeBitCast(value, to: AXUIElement.self)
  }
  return AXChildPage(elements: children, truncated: list.count > limit)
}

func snapshotText(_ raw: String?) -> String? {
  guard let raw else { return nil }
  let words = raw.split(whereSeparator: { $0.isWhitespace })
  return words.isEmpty ? nil : words.joined(separator: " ")
}

func displayRoleName(_ element: AXPresentationNode, role: String?) -> String {
  if let label = snapshotText(element.string(kAXRoleDescriptionAttribute as String)) {
    return label
  }
  guard let role else { return "element" }
  let subrole = element.string(kAXSubroleAttribute as String).map { NSAccessibility.Subrole(rawValue: $0) }
  if let label = snapshotText(NSAccessibility.Role(rawValue: role).description(with: subrole)) {
    return label
  }
  return role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
}

func displayActionName(_ action: String) -> String? {
  switch action {
  case kAXRaiseAction:
    return "Raise"
  case kAXPressAction:
    return nil
  case kAXConfirmAction:
    return "Confirm"
  case kAXCancelAction:
    return "Cancel"
  case kAXShowMenuAction:
    return "ShowMenu"
  case kAXPickAction:
    return "Pick"
  default:
    if action.hasPrefix("AXScroll") {
      return nil
    }
    if action.hasPrefix("AX") {
      return String(action.dropFirst(2))
    }
    return action
  }
}

func hasMeaningfulPresentationMetadata(_ element: AXPresentationNode) -> Bool {
  let title = element.string(kAXTitleAttribute as String)
  let description = element.string(kAXDescriptionAttribute as String)
  let help = element.string(kAXHelpAttribute as String)
  let value = formattedAXValue(element.value)
  let identifier = element.string(kAXIdentifierAttribute as String)
  let focused = element.flag(kAXFocusedAttribute as String) == true

  if !(title?.isEmpty ?? true) || !(description?.isEmpty ?? true) || !(help?.isEmpty ?? true) || !(value?.isEmpty ?? true) || focused {
    return true
  }

  guard let identifier else {
    return false
  }

  let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty else {
    return false
  }

  let lowered = trimmed.lowercased()
  if lowered.hasPrefix("group") || lowered.hasPrefix("toolbar") || lowered.hasPrefix("scrollarea") {
    return false
  }

  return true
}

func hasMeaningfulSecondaryAction(_ element: AXPresentationNode) -> Bool {
  element.actions.contains { action in
    switch action {
    case kAXShowMenuAction, kAXRaiseAction:
      return false
    default:
      return !action.hasPrefix("AXScroll")
    }
  }
}

func formattedAXValue(_ value: CFTypeRef?) -> String? {
  if let stringValue = value as? String, !stringValue.isEmpty {
    return stringValue
  }
  if let numberValue = value as? NSNumber {
    return numberValue.stringValue
  }
  if let boolValue = value as? Bool {
    return boolValue ? "true" : "false"
  }
  return nil
}

func axElementSummary(_ element: ElementPayload, roleLabel: String, value rawValue: String?) -> String {
  let title = snapshotText(element.title)
  let description = snapshotText(element.description)
  let value = snapshotText(rawValue)
  let help = snapshotText(element.help)

  var line = roleLabel
  var flags: [String] = []
  if element.enabled == false { flags.append("disabled") }
  if element.settable == true { flags.append("settable") }
  if element.focused == true { flags.append("focused") }
  if !flags.isEmpty {
    line += " (\(flags.joined(separator: ", ")))"
  }

  let name = title ?? (element.role == kAXStaticTextRole as String ? value : nil)
  if let name { line += " \(name)" }
  if let description, description != name { line += " Description: \(description)" }
  var details: [String] = []
  if let value, value != name, value != description { details.append("Value: \(value)") }
  if let help, help != name, help != description, help != value { details.append("Help: \(help)") }
  if let id = element.id { details.append("ID: \(id)") }
  let actions = (element.actions ?? []).compactMap(displayActionName(_:))
  if !actions.isEmpty { details.append("Secondary Actions: \(actions.joined(separator: ", "))") }
  return ([line] + details).joined(separator: ", ")
}

func semanticIDComponent(from rawValue: String?) -> String? {
  guard let rawValue else {
    return nil
  }

  let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty else {
    return nil
  }

  if trimmed.rangeOfCharacter(from: CharacterSet.alphanumerics.inverted) == nil {
    return trimmed
  }

  let words = trimmed
    .components(separatedBy: CharacterSet.alphanumerics.inverted)
    .filter { !$0.isEmpty }

  guard !words.isEmpty else {
    return nil
  }

  let component = words
    .map { word in
      let lowered = word.lowercased()
      return lowered.prefix(1).uppercased() + lowered.dropFirst()
    }
    .joined()

  return component.isEmpty ? nil : component
}

func baseSemanticID(for element: AXPresentationNode) -> String {
  let role = element.string(kAXRoleAttribute as String) ?? "AXElement"
  if role == kAXWindowRole {
    return "main"
  }

  if let component = semanticIDComponent(from: element.string(kAXIdentifierAttribute as String)) {
    return component
  }
  if let component = semanticIDComponent(from: element.string(kAXDescriptionAttribute as String)) {
    return component
  }
  if let component = semanticIDComponent(from: element.string(kAXTitleAttribute as String)) {
    return component
  }
  if let component = semanticIDComponent(from: element.string(kAXHelpAttribute as String)) {
    return component
  }
  if let value = element.value as? String,
    let component = semanticIDComponent(from: value),
    !component.isEmpty
  {
    return component
  }

  return semanticIDComponent(from: role.replacingOccurrences(of: "AX", with: "")) ?? "Element"
}

func nextSemanticID(for element: AXPresentationNode, usedIDs: inout [String: Int]) -> String {
  let base = baseSemanticID(for: element)
  let key = base.lowercased()
  let nextCount = (usedIDs[key] ?? 0) + 1
  usedIDs[key] = nextCount
  return nextCount == 1 ? base : "\(base)\(nextCount)"
}

func shouldPresentElement(_ element: AXPresentationNode, childCount: Int) -> Bool {
  let role = element.string(kAXRoleAttribute as String) ?? ""

  if role == kAXGroupRole {
    if !hasMeaningfulPresentationMetadata(element) && !hasMeaningfulSecondaryAction(element) {
      return false
    }
    if childCount == 1 && !hasMeaningfulSecondaryAction(element) {
      return false
    }
  }

  if role == kAXToolbarRole {
    return hasMeaningfulPresentationMetadata(element) || childCount > 0
  }

  if role == kAXSplitterRole {
    return hasMeaningfulPresentationMetadata(element)
  }

  if role == kAXScrollAreaRole {
    return hasMeaningfulPresentationMetadata(element) || childCount > 0
  }

  return true
}

// Column view exposes every folder on the path as an AXScrollArea, starting at
// the disk root. Visit the current directory and the sheet's own controls while
// the bounded snapshot still has room. Index lookup uses this same ordering.
// The last sibling scroll area is the current column. A single wrapping
// scroll area stays expanded, as do the controls beside the directory columns.
func orderedSheetChildren<Element>(parent: String?, inColumnBrowser: Bool = false,
                                   children: [Element], role: (Element) -> String?) -> [(element: Element, earlierColumn: Bool)] {
  if parent == kAXBrowserRole as String || (inColumnBrowser && parent == kAXScrollAreaRole as String) {
    let classified = children.map { (element: $0, column: role($0) == kAXScrollAreaRole as String) }
    let columns = classified.reversed().filter(\.column)
    return columns.enumerated().map { ($0.element.element, $0.offset > 0) } +
      classified.filter { !$0.column }.map { ($0.element, false) }
  }
  let first: (String?) -> Bool
  switch parent {
  case "AXSheet":
    first = { $0 != "AXSplitGroup" && $0 != kAXGroupRole as String && $0 != kAXScrollAreaRole as String }
  case "AXSplitGroup":
    first = { $0 == kAXBrowserRole as String || $0 == "AXSplitGroup" }
  default: return children.map { ($0, false) }
  }
  let ranked = children.map { (element: $0, first: first(role($0))) }
  return (ranked.filter(\.first) + ranked.filter { !$0.first }).map { ($0.element, false) }
}

func isSheetCollection(_ role: String?) -> Bool {
  role == kAXListRole as String || role == kAXOutlineRole as String || role == kAXTableRole as String
}

func earlierColumnChildren(_ collection: AXUIElement) -> [AXUIElement] {
  func page(_ attribute: String, _ limit: Int) -> [AXUIElement] {
    axChildPage(collection, attribute, limit: limit).elements
  }
  var result: [AXUIElement] = []
  func add(_ child: AXUIElement) {
    if !result.contains(where: { CFEqual($0, child) }) { result.append(child) }
  }
  // AXSelectedChildren names direct children. Some table providers instead
  // expose AXSelectedRows, which can contain proxies outside this collection.
  for child in page(kAXSelectedChildrenAttribute as String, 120) { add(child) }
  for row in page(kAXSelectedRowsAttribute as String, 120) where axParent(row).map({ CFEqual($0, collection) }) == true { add(row) }
  var visible = page(kAXVisibleChildrenAttribute as String, 16)
  if visible.isEmpty { visible = page(kAXChildrenAttribute as String, 16) }
  let controls: Set<String> = [kAXScrollBarRole as String, kAXButtonRole as String, kAXMenuButtonRole as String,
                               kAXPopUpButtonRole as String, "AXColumnHeader", "AXHeader"]
  let attributes = [kAXSelectedAttribute, kAXRoleAttribute] as CFArray
  for child in visible {
    var output: CFArray?
    let status = AXUIElementCopyMultipleAttributeValues(child, attributes, [], &output)
    if status == .success, let values = output as? [AnyObject], values.count == 2 {
      if values[0] as? Bool == true || controls.contains(values[1] as? String ?? "") { add(child) }
    } else if status == .notImplemented {
      if axBool(child, kAXSelectedAttribute as String) == true || controls.contains(axString(child, kAXRoleAttribute as String) ?? "") { add(child) }
    }
  }
  for attribute in [kAXHeaderAttribute, kAXVerticalScrollBarAttribute, kAXHorizontalScrollBarAttribute] {
    if let value = axValue(collection, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() {
      let child = unsafeBitCast(value, to: AXUIElement.self)
      if axParent(child).map({ CFEqual($0, collection) }) == true { add(child) }
    }
  }
  return result
}

// Replace only entries identified by the provider's AXRows relation. The
// bounded children prefix retains its non-row controls and their relative order.
func visibleTableChildren(_ table: AXUIElement, prefix: [AXUIElement], limit: Int) -> [AXUIElement]? {
  let rows = axChildPage(table, kAXRowsAttribute as String, limit: limit).elements
  guard !rows.isEmpty else { return nil }
  let sampledRows = Set(rows)
  let sampledChildren = Set(prefix)
  let isRow = prefix.map(sampledRows.contains)
  guard isRow.contains(true) else { return nil }
  let visible = axChildPage(table, kAXVisibleRowsAttribute as String, limit: limit).elements
  guard !visible.isEmpty, Set(visible).count == visible.count else { return nil }
  // A provider can expose row proxies outside its immediate AXChildren.
  // Insert a new row only when its AX parent confirms this exact table.
  func isDirectChild(_ item: AXUIElement) -> Bool {
    guard let parent = axValue(item, kAXParentAttribute as String),
      CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
    return CFEqual(parent, table)
  }
  guard visible.allSatisfy({ row in
    if sampledChildren.contains(row) { return sampledRows.contains(row) }
    return isDirectChild(row)
  }) else { return nil }
  // Some tables place their header after every row. AXHeader exposes it without
  // enumerating the offscreen rows. Keep only a confirmed direct child.
  let availableRowSlots = limit - isRow.filter { !$0 }.count
  var header: AXUIElement?
  if availableRowSlots > 1, let value = axValue(table, kAXHeaderAttribute as String),
    CFGetTypeID(value) == AXUIElementGetTypeID() {
    let candidate = unsafeBitCast(value, to: AXUIElement.self)
    if !sampledChildren.contains(candidate), !visible.contains(candidate), isDirectChild(candidate) { header = candidate }
  }
  let room = availableRowSlots - (header == nil ? 0 : 1)
  var result: [AXUIElement] = []
  var emittedRows = false
  for (child, row) in zip(prefix, isRow) {
    if !row { result.append(child) }
    else if !emittedRows {
      result.append(contentsOf: visible.prefix(room))
      emittedRows = true
    }
  }
  if let header { result.append(header) }
  return result
}

// A sheet can nest its confirmation buttons beside an arbitrarily large file
// browser. Visit its shallow controls before traversing any deep subtree.
func traverseAXTree<Node>(root: Node, shallowDepth: Int?, maxDeferred: Int = .max, isFull: () -> Bool, visit: (Node) -> [Node]) {
  var deferred: [Node] = []
  func walk(_ node: Node, depth: Int, shallow: Bool) {
    guard !isFull() else { return }
    let children = visit(node)
    if shallow && depth == shallowDepth {
      deferred.append(contentsOf: children.prefix(maxDeferred - deferred.count))
    } else {
      for child in children {
        if isFull() { break }
        walk(child, depth: depth + 1, shallow: shallow)
      }
    }
  }
  walk(root, depth: 0, shallow: shallowDepth != nil)
  for child in deferred {
    if isFull() { break }
    walk(child, depth: 0, shallow: false)
  }
}

func presentationChildren(_ node: AXPresentationNode, inSheet: Bool, inColumnBrowser: Bool, compactColumn: Bool, limit: Int) -> AXChildPage {
  let role = node.role
  let collection = isSheetCollection(role)
  if compactColumn {
    let selected = earlierColumnChildren(node.element)
    return AXChildPage(elements: Array(selected.prefix(limit)), truncated: selected.count > limit)
  }
  if inSheet && collection {
    let visible = axChildPage(node.element, kAXVisibleChildrenAttribute as String, limit: limit)
    if !visible.elements.isEmpty { return visible }
  }
  var page = axChildPage(node.element, limit: limit)
  if inSheet {
    if page.truncated && (role == kAXBrowserRole as String || (inColumnBrowser && role == kAXScrollAreaRole as String)) {
      // The current directory is the last column. Include the tail, but keep
      // the start of ordinary non-column lists inside the same browser.
      var count = 0
      if AXUIElementGetAttributeValueCount(node.element, kAXChildrenAttribute as CFString, &count) == .success, count > limit {
        let tailStart = count - limit
        let tail = axChildPage(node.element, start: tailStart, limit: limit)
        if !tail.elements.isEmpty {
          page.elements = Array(page.elements.prefix(min(tailStart, page.elements.count))) + tail.elements
        }
      }
    }
    let ordered = orderedSheetChildren(parent: role, inColumnBrowser: inColumnBrowser, children: page.elements) {
      axString($0, kAXRoleAttribute as String)
    }
    let retained = ordered.prefix(limit)
    page.elements = retained.map(\.element)
    page.earlierColumns = Set(retained.enumerated().compactMap { $0.element.earlierColumn ? $0.offset : nil })
  } else if collection && page.truncated,
    let visible = visibleTableChildren(node.element, prefix: page.elements, limit: limit) {
    page.elements = visible
  }
  return page
}

struct AXTraversalResult {
  var warnings: [String] = []
  var providerFailed = false
}

func walkPresentedAXTree(
  root: AXUIElement,
  maxDepth: Int = 12,
  maxPresentedElements: Int = 400,
  maxChildrenPerNode: Int = 120,
  maxVisitedElements: Int = 1600,
  visitor: (_ node: AXPresentationNode, _ index: String, _ semanticID: String, _ depth: Int, _ ancestors: [AXUIElement]) -> Bool
) -> AXTraversalResult {
  var nextIndex = 0
  var visited = 0
  var stopped = false
  var usedIDs: [String: Int] = [:]
  var result = AXTraversalResult()
  let rootNode = AXPresentationNode(root)
  let isSheet = rootNode.role == kAXSheetRole as String
  typealias Node = (element: AXUIElement, ancestors: [AXUIElement], presentedDepth: Int, inColumnBrowser: Bool, earlierColumn: Bool)
  let first: Node = (root, [], 0, false, false)

  func warn(_ warning: String) {
    if !result.warnings.contains(warning) { result.warnings.append(warning) }
  }

  func isFull() -> Bool {
    if stopped || result.providerFailed { return true }
    if nextIndex >= maxPresentedElements {
      warn("Accessibility tree truncated at its limit of \(maxPresentedElements) presented elements.")
      return true
    }
    if visited >= maxVisitedElements {
      warn("Accessibility tree truncated after visiting \(maxVisitedElements) nodes, including hidden groups.")
      return true
    }
    return false
  }

  traverseAXTree(root: first, shallowDepth: isSheet ? 3 : nil, maxDeferred: maxVisitedElements, isFull: isFull) { path in
    visited += 1
    let node = path.ancestors.isEmpty ? rootNode : AXPresentationNode(path.element)
    guard node.readable else {
      result.providerFailed = true
      warn("Accessibility traversal stopped because node metadata could not be read.")
      return []
    }
    let inBrowser = path.inColumnBrowser || node.role == kAXBrowserRole as String
    let compact = path.earlierColumn && isSheetCollection(node.role)
    let page = presentationChildren(node, inSheet: isSheet, inColumnBrowser: inBrowser, compactColumn: compact, limit: maxChildrenPerNode)
    if compact {
      let message = "Earlier file-picker columns are truncated to their selected path items and navigation controls."
      if !result.warnings.contains(message) { result.warnings.insert(message, at: 0) }
    }
    if page.truncated { warn("Accessibility tree truncated for large child lists.") }
    if page.unreadable {
      result.providerFailed = true
      warn("Accessibility traversal stopped because a child list could not be read.")
    }
    let present = shouldPresentElement(node, childCount: page.elements.count)
    let currentDepth = present ? path.presentedDepth : max(path.presentedDepth - 1, 0)
    if present {
      let index = String(nextIndex)
      nextIndex += 1
      let id = nextSemanticID(for: node, usedIDs: &usedIDs)
      if !visitor(node, index, id, currentDepth, path.ancestors) { stopped = true }
    }
    guard !page.elements.isEmpty, !isFull() else { return [] }
    guard path.ancestors.count < maxDepth else {
      warn("Accessibility tree truncated at its depth limit.")
      return []
    }
    let ancestors = path.ancestors + [node.element]
    return page.elements.enumerated().compactMap { index, child in
      if ancestors.contains(where: { CFEqual($0, child) }) {
        warn("Accessibility tree truncated a cyclic child reference.")
        return nil
      }
      return (child, ancestors, currentDepth + 1, inBrowser, page.earlierColumns.contains(index) || (path.earlierColumn && !compact))
    }
  }
  return result
}

func buildAXSnapshot(root: AXUIElement, maxElements: Int = 400) -> AXSnapshotData {
  var elements: [ElementPayload] = []
  var lines: [String] = []
  let traversal = walkPresentedAXTree(root: root, maxPresentedElements: maxElements) { element, index, semanticID, depth, _ in
    let value = element.value
    let normalizedValue: JSONValue?
    if let stringValue = value as? String {
      normalizedValue = .string(stringValue)
    } else if let boolValue = value as? Bool {
      normalizedValue = .bool(boolValue)
    } else if let numberValue = value as? NSNumber {
      normalizedValue = .number(numberValue.doubleValue)
    } else {
      normalizedValue = nil
    }

    let actions = element.actions
    let payload = ElementPayload(
      index: index,
      id: semanticID,
      role: element.string(kAXRoleAttribute as String),
      title: element.string(kAXTitleAttribute as String),
      description: element.string(kAXDescriptionAttribute as String),
      value: normalizedValue,
      help: element.string(kAXHelpAttribute as String),
      enabled: element.flag(kAXEnabledAttribute as String),
      focused: element.flag(kAXFocusedAttribute as String),
      settable: axIsSettable(element.element, kAXValueAttribute as String),
      actions: actions.isEmpty ? nil : actions,
      bounds: element.bounds
    )
    elements.append(payload)
    let label = displayRoleName(element, role: payload.role)
    let summary = axElementSummary(payload, roleLabel: label, value: formattedAXValue(value))
    lines.append("\(String(repeating: "\t", count: depth))\(index) \(summary)")
    return true
  }

  if lines.isEmpty {
    let snapshot = AXSnapshotData(
      treeText: "",
      elements: elements,
      warnings: traversal.warnings + ["Accessibility tree extraction returned no visible elements."]
    )
    return snapshot
  }

  let snapshot = AXSnapshotData(treeText: lines.joined(separator: "\n"), elements: elements, warnings: traversal.warnings)
  return snapshot
}

func axElementByIndex(for app: NSRunningApplication, index targetIndex: String) -> AXUIElement? {
  axPathByIndex(root: axRootElement(for: app), index: targetIndex)?.last
}

// Numeric traversal indices are unique and canonical. Semantic references can
// collide with generated suffixes, so their lookup still scans the entire tree.
func lookupPresentationLimit(_ reference: String) -> Int? {
  guard !reference.isEmpty else { return nil }
  guard reference.allSatisfy({ "0123456789".contains($0) }) else { return 400 }
  guard let index = Int(reference), (0..<400).contains(index), String(index) == reference else { return nil }
  return index + 1
}

func axPathByIndex(root: AXUIElement, index targetIndex: String) -> [AXUIElement]? {
  var found: [AXUIElement]?
  var ambiguous = false
  // All-digit references are traversal indices, including when an app labels a button "1".
  let isIndex = !targetIndex.isEmpty && targetIndex.allSatisfy { "0123456789".contains($0) }
  guard let limit = lookupPresentationLimit(targetIndex) else { return nil }
  let traversal = walkPresentedAXTree(root: root, maxPresentedElements: limit) { element, index, semanticID, _, ancestors in
    if (isIndex ? index : semanticID) == targetIndex {
      ambiguous = found != nil
      found = ancestors + [element.element]
      if isIndex { return false }
    }
    return true
  }
  return ambiguous || traversal.providerFailed ? nil : found
}

func centerPoint(for bounds: BoundsPayload) -> CGPoint? {
  guard bounds.width > 0, bounds.height > 0 else {
    return nil
  }
  return CGPoint(x: bounds.x + bounds.width / 2, y: bounds.y + bounds.height / 2)
}

func axBoundsForInteraction(_ element: AXUIElement) -> BoundsPayload? {
  var remaining = 400
  func find(_ node: AXUIElement, depth: Int) -> BoundsPayload? {
    guard remaining > 0, depth <= 12 else { return nil }
    remaining -= 1
    if let bounds = axBounds(node), bounds.width > 0, bounds.height > 0 { return bounds }
    for child in axChildPage(node, limit: min(20, remaining)).elements {
      if let bounds = find(child, depth: depth + 1) { return bounds }
    }
    return nil
  }
  return find(element, depth: 0)
}

func resolveElementTarget(
  appRef: String,
  elementIndex: String
) -> (app: NSRunningApplication, element: AXUIElement, bounds: BoundsPayload, point: CGPoint)? {
  guard let app = resolveApp(appRef) else {
    return nil
  }
  guard let element = axElementByIndex(for: app, index: elementIndex),
    let bounds = axBoundsForInteraction(element),
    let point = centerPoint(for: bounds)
  else {
    return nil
  }
  return (app: app, element: element, bounds: bounds, point: point)
}

func isScrollableRole(_ role: String?) -> Bool {
  switch role {
  case kAXScrollAreaRole, "AXWebArea":
    return true
  default:
    return false
  }
}

func scrollArea(for element: AXUIElement) -> AXUIElement? {
  var current: AXUIElement? = element
  var depth = 0

  while let candidate = current, depth < 12 {
    let role = axString(candidate, kAXRoleAttribute as String)
    if isScrollableRole(role) { return candidate }

    current = axParent(candidate)
    depth += 1
  }

  return nil
}

func primaryAXAction(for element: AXUIElement) -> String? {
  let actions = axActions(element)
  return [kAXPressAction as String, kAXPickAction as String].first { actions.contains($0) }
}

func preferredKeyboardFocusElement(for app: NSRunningApplication) -> AXUIElement? {
  if let focused = axFocusedElement(for: app), axBounds(focused) != nil {
    return focused
  }

  let root = axRootElement(for: app)
  var candidate: AXUIElement?
  var visited = 0

  func score(_ element: AXUIElement) -> Int {
    let role = axString(element, kAXRoleAttribute as String) ?? ""
    let settable = axIsSettable(element, kAXValueAttribute as String)
    var score = 0

    if settable {
      score += 5
    }
    if role == kAXTextFieldRole as String || role == kAXTextAreaRole as String {
      score += 5
    }
    if role == kAXComboBoxRole as String || role == "AXSearchField" {
      score += 4
    }

    return score
  }

  func walk(_ element: AXUIElement, depth: Int) {
    if candidate != nil || depth > 8 || visited >= 400 {
      return
    }

    visited += 1
    if score(element) >= 5, axBounds(element) != nil {
      candidate = element
      return
    }

    for child in axChildPage(element, limit: min(40, 400 - visited)).elements {
      walk(child, depth: depth + 1)
      if candidate != nil {
        return
      }
    }
  }

  walk(root, depth: 0)
  return candidate
}

func keyboardFocusPoint(for element: AXUIElement, bounds: BoundsPayload) -> CGPoint {
  keyboardFocusPoint(role: axString(element, kAXRoleAttribute as String), bounds: bounds)
}

func keyboardFocusPoint(role: String?, bounds: BoundsPayload) -> CGPoint {
  let isLargeTextInput = (role == kAXTextAreaRole as String || role == "AXWebArea") && bounds.width > 180 && bounds.height > 80
  if isLargeTextInput {
    return CGPoint(
      x: bounds.x + min(max(bounds.width * 0.08, 24), 96),
      y: bounds.y + min(max(bounds.height * 0.08, 24), 44)
    )
  }

  return CGPoint(x: bounds.x + (bounds.width / 2), y: bounds.y + (bounds.height / 2))
}

func focusPoint(for appRef: String) -> CGPoint? {
  if let app = resolveApp(appRef) {
    if let focusedElement = preferredKeyboardFocusElement(for: app), let bounds = axBounds(focusedElement) {
      return keyboardFocusPoint(for: focusedElement, bounds: bounds)
    }
  }

  if let entry = resolvedWindowInfo(appRef: appRef) {
    return CGPoint(x: entry.bounds.midX, y: entry.bounds.midY)
  }

  return nil
}

func revealInteractionPoint(_ point: CGPoint) {
  OverlayCursorController.shared.animate(to: point, duration: 0.14)
  OverlayCursorController.shared.pulse()
  RunLoop.current.run(until: Date().addingTimeInterval(Double(revealSettleDelayMicros) / 1_000_000))
}

func getAppStateResult(appRef: String, backgroundOnly: Bool = false, maxElements: Int = 400) -> ResultPayload {
  let app = resolveApp(appRef)
  var entry = app.flatMap { windowInfo(for: $0.processIdentifier) }
  if entry == nil && (app == nil || !backgroundOnly) { entry = resolveWindowEntry(appRef) }
  return getAppStateResult(appRef: appRef, resolvedApp: app, resolvedEntry: entry, backgroundOnly: backgroundOnly, maxElements: maxElements)
}

func getAppStateResult(
  appRef: String,
  resolvedApp: NSRunningApplication?,
  resolvedEntry: WindowEntry?,
  backgroundOnly: Bool = false,
  exactWindow: AXUIElement? = nil,
  sheet: AXUIElement? = nil,
  sheets: [SheetPayload]? = nil,
  maxElements: Int = 400
) -> ResultPayload {
  guard let pid = resolvedEntry?.pid ?? (backgroundOnly ? resolvedApp?.processIdentifier : nil) else {
    return makeErrorResult(toolName: "get_app_state", code: "app_not_found", message: "appNotFound(\"\(appRef)\")")
  }

  let app = resolvedApp ?? runningApp(for: pid)
  let capture = sheet == nil ? resolvedEntry.map {
    readWindowCapture(app: app, entry: $0, backgroundOnly: backgroundOnly, exactWindow: exactWindow)
  } : nil
  let title = resolvedEntry?.title
  let bundleId = app?.bundleIdentifier ?? appRef
  let appName = app?.localizedName ?? resolvedEntry?.ownerName ?? appRef
  let screenshot = capture?.image
  let axSnapshot = (sheet ?? exactWindow ?? app.map(axRootElement(for:))).map { buildAXSnapshot(root: $0, maxElements: maxElements) }
  if !backgroundOnly, let entry = capture?.entry {
    OverlayCursorController.shared.showObservation(in: entry, at: observationPoint(in: entry, elements: axSnapshot?.elements ?? []))
  }
  let bodyText = axSnapshot?.treeText ?? ""
  let treeText = bodyText.isEmpty
    ? "App=\(bundleId) (pid \(pid))\nWindow: \"\(title ?? "<unknown>")\", App: \(appName)."
    : "App=\(bundleId) (pid \(pid))\nWindow: \"\(title ?? "<unknown>")\", App: \(appName).\n\(bodyText)"
  let rawText = "Computer Use state (CUA App Version: 750)\n<app_state>\n\(treeText)\n\n</app_state>"

  let result = ResultPayload(
    ok: true,
    toolName: "get_app_state",
    app: AppPayload(name: appName, bundleId: app?.bundleIdentifier, pid: Int(pid)),
    snapshot: SnapshotPayload(windowTitle: title, treeText: treeText, elements: axSnapshot?.elements ?? [],
      windowId: resolvedEntry?.windowID, sheets: sheets),
    artifacts: screenshot,
    data: nil,
    warnings: (axSnapshot?.warnings ?? ["Accessibility tree extraction is unavailable for this app instance."]) + [
      sheet != nil ? "This snapshot contains the attached sheet’s Accessibility tree." : capture?.warning ?? (resolvedEntry == nil
        ? "WindowServer reported no matching on-screen application window for PID \(pid)."
        : (screenshot == nil ? "Window capture was unavailable. Check Screen Recording with check_permissions and make sure the target window is visible." : nil))
    ].compactMap { $0 },
    meta: MetaPayload(observedShape: "state+image", rawText: rawText),
    error: nil
  )
  return result
}

func pngData(from image: CGImage) -> Data? {
  let bitmapRep = NSBitmapImageRep(cgImage: image)
  return bitmapRep.representation(using: .png, properties: [:])
}

// Drain stdout while the child is writing. A normal base64 PNG can exceed the pipe buffer.
private final class CaptureStderr {
  var data = Data()
  let finished = DispatchSemaphore(value: 0)

  func drain(_ handle: FileHandle) {
    defer { finished.signal() }
    while let chunk = try? handle.read(upToCount: 4096), !chunk.isEmpty {
      data.append(chunk.prefix(1024 - data.count))
    }
  }
}

func captureHelperOutput(arguments: [String], onFailure: ((String) -> Void)? = nil) -> String? {
  let executable = URL(fileURLWithPath: CommandLine.arguments[0])
  let process = Process()
  process.executableURL = executable.deletingLastPathComponent().appendingPathComponent("WindowCaptureHelper")
  process.arguments = arguments
  let pipe = Pipe()
  process.standardOutput = pipe
  let errors = Pipe()
  process.standardError = errors
  do {
    try process.run()
  } catch {
    onFailure?("The capture helper could not start.")
    return nil
  }
  let diagnostics = CaptureStderr()
  DispatchQueue.global().async { diagnostics.drain(errors.fileHandleForReading) }

  let timeout = DispatchWorkItem {
    if process.isRunning { process.terminate() }
  }
  DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: timeout)
  defer { timeout.cancel() }
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  diagnostics.finished.wait()
  guard process.terminationStatus == 0 else {
    // Only expose the helper's own diagnostics, never arbitrary framework output.
    let reason = String(decoding: diagnostics.data, as: UTF8.self).split(separator: "\n").last {
      $0.hasPrefix("screen capture ") || $0 == "Screen Recording permission is missing" || $0 == "Unable to prohibit capture helper activation"
    }
    onFailure?("Capture helper \(process.terminationReason == .uncaughtSignal ? "signal" : "exit") \(process.terminationStatus). \(reason ?? "No capture diagnostic.")")
    return nil
  }
  return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
}

// One bounded request at a time. The child inherits only its end of the socket,
// so EOF also tears it down when the parent exits without running cleanup code.
final class CaptureWorker {
  let executable: URL
  let timeout: TimeInterval
  private let lock = NSLock()
  private var process: Process?
  private var socket: FileHandle?

  init(executable: URL, timeout: TimeInterval = 3) {
    self.executable = executable
    self.timeout = timeout
  }
  private func discard() {
    if let child = process, child.isRunning { kill(child.processIdentifier, SIGKILL) }
    try? socket?.close()
    process = nil
    socket = nil
  }
  deinit { discard() }

  private func connection() -> Int32? {
    if let child = process, child.isRunning, let socket { return socket.fileDescriptor }
    discard()
    var fds = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return nil }
    let owner = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
    let worker = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
    defer { try? worker.close() }
    var on: Int32 = 1
    guard fds.allSatisfy({ fcntl($0, F_SETFD, FD_CLOEXEC) != -1 }),
      setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return nil }
    let child = Process()
    child.executableURL = executable
    child.arguments = ["--session"]
    child.standardInput = worker
    child.standardOutput = worker
    child.standardError = FileHandle.nullDevice
    do { try child.run() } catch { return nil }
    process = child
    socket = owner
    return owner.fileDescriptor
  }

  private func readExactly(_ count: Int, fd: Int32, deadline: TimeInterval) -> Data? {
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: min(count, 64 * 1024))
    while result.count < count {
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { return nil }
      var interest = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let ready = poll(&interest, 1, Int32(ceil(1000 * remaining)))
      if ready < 0 && errno == EINTR { continue }
      guard ready > 0 else { return nil }
      let n = recv(fd, &buffer, min(buffer.count, count - result.count), MSG_DONTWAIT)
      if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
      guard n > 0 else { return nil }
      result.append(contentsOf: buffer.prefix(n))
    }
    return result
  }

  func capture(_ entry: WindowEntry, verifying size: CGSize?, backgroundOnly: Bool) -> Data? {
    let expected = size ?? entry.bounds.size
    guard entry.pid > 0, entry.windowID > 0, expected.width.isFinite, expected.height.isFinite,
      expected.width > 0, expected.height > 0, expected.width <= 32768, expected.height <= 32768,
      expected.width * expected.height <= 64 * 1024 * 1024 else { return nil }
    guard lock.try() else { return nil }
    defer { lock.unlock() }
    let id = UUID().uuidString
    let rect = entry.bounds
    var ticket: [String: Any] = ["id": id, "pid": entry.pid, "windowID": entry.windowID,
      "bounds": [rect.origin.x, rect.origin.y, rect.width, rect.height], "backgroundOnly": backgroundOnly]
    if let size { ticket["verifiedSize"] = [size.width, size.height] }
    guard var request = try? JSONSerialization.data(withJSONObject: ticket), request.count < 1023 else { return nil }
    request.append(10)
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    guard let fd = connection() else { return nil }
    var valid = false
    defer { if !valid { discard() } }
    let sent = request.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
    // UUID + PID + window ID form the prefix. The final field is the 10-digit PNG byte count and LF.
    let prefix = id + String(format: " %010u %010u ", UInt32(entry.pid), entry.windowID)
    let lengthStart = prefix.utf8.count
    let lengthEnd = lengthStart + 10
    guard sent == request.count, let header = readExactly(lengthEnd + 1, fd: fd, deadline: deadline),
      header.starts(with: prefix.utf8), header.last == 10,
      let count = Int(String(decoding: header[lengthStart..<lengthEnd], as: UTF8.self)), (45...128 * 1024 * 1024).contains(count),
      let png = readExactly(count, fd: fd, deadline: deadline), capturePNGMatches(png, expected: expected) else { return nil }
    valid = true
    return png
  }
}

let windowCaptureWorker = CaptureWorker(executable: URL(fileURLWithPath: CommandLine.arguments[0])
  .deletingLastPathComponent().appendingPathComponent("WindowCaptureHelper"))

func capturePNGDimensions(_ png: Data) -> CGSize? {
  guard (45...128 * 1024 * 1024).contains(png.count),
    png.starts(with: [137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]),
    png.suffix(12).elementsEqual([0,0,0,0,73,69,78,68,174,66,96,130]) else { return nil }
  let width = png[16..<20].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
  let height = png[20..<24].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
  return width > 0 && height > 0 ? CGSize(width: Int(width), height: Int(height)) : nil
}

func capturePNGMatches(_ png: Data, expected: CGSize) -> Bool {
  guard let size = capturePNGDimensions(png) else { return false }
  return abs(size.width - expected.width) <= 1 && abs(size.height - expected.height) <= 1
}

func captureWindowScreenshot(_ entry: WindowEntry, verifying size: CGSize? = nil, backgroundOnly: Bool = false,
                            onFailure: (String) -> Void = { _ in }) -> ArtifactsPayload? {
  if backgroundOnly {
    // The one-shot helper checks the Screen Recording grant before initializing nonactivating AppKit.
    var arguments = ["--pid", String(entry.pid), "--window-id", String(entry.windowID), "--background-only"]
    if let size { arguments += ["--verify-size", String(Double(size.width)), String(Double(size.height))] }
    var reason: String?
    let target = "PID \(entry.pid) window \(entry.windowID) at \(entry.bounds)"
    guard let base64 = captureHelperOutput(arguments: arguments, onFailure: { reason = $0 }) else {
      onFailure("Could not capture \(target). \(reason ?? "No response.")")
      return nil
    }
    let png = Data(base64Encoded: base64)
    guard let png, capturePNGMatches(png, expected: size ?? entry.bounds.size) else {
      let raster = png.flatMap(capturePNGDimensions).map { "\($0.width)×\($0.height)" } ?? "invalid"
      onFailure("Could not capture \(target). Helper exited 0. PNG dimensions \(raster), expected \(size ?? entry.bounds.size).")
      return nil
    }
    return ArtifactsPayload(screenshotMimeType: "image/png", screenshotBase64: base64)
  }
  guard let png = windowCaptureWorker.capture(entry, verifying: size, backgroundOnly: false) else { return nil }
  return ArtifactsPayload(screenshotMimeType: "image/png", screenshotBase64: png.base64EncodedString())
}

func mouseButton(from rawValue: String?) -> CGMouseButton {
  switch rawValue {
  case "right":
    return .right
  case "middle":
    return .center
  default:
    return .left
  }
}

func accessibilityOwner(_ system: AXUIElement, _ attribute: CFString) -> (pid: pid_t?, status: AXError) {
  var value: CFTypeRef?
  let status = AXUIElementCopyAttributeValue(system, attribute, &value)
  guard status == .success else { return (nil, status) }
  guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return (nil, .noValue) }
  var pid: pid_t = 0
  let lookup = AXUIElementGetPid(unsafeBitCast(value, to: AXUIElement.self), &pid)
  return (lookup == .success && pid > 0 ? pid : nil, lookup)
}

// NSRunningApplication.isActive is cached until AppKit delivers changes. Query
// the system accessibility server for the process currently receiving input.
func frontmostPID() -> pid_t? {
  accessibilityOwner(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString).pid
}

func activateForInput(_ app: NSRunningApplication) -> Bool {
  if frontmostPID() == app.processIdentifier { return true }
  _ = app.activate()
  return waitForAsyncResult(timeout: 0.5) { frontmostPID() == app.processIdentifier }
}

func withActivatedApp(
  appRef: String,
  restorePreviousFocus: Bool = true,
  action: (NSRunningApplication) -> Bool
) -> Bool {
  let previousFrontmost = frontmostPID().flatMap { NSRunningApplication(processIdentifier: $0) }
  let targetEntry = resolvedWindowInfo(appRef: appRef)
  guard let targetApp = resolveApp(appRef) ?? targetEntry.flatMap({ runningApp(for: $0.pid) }) else {
    return false
  }

  guard activateForInput(targetApp) else { return false }

  OverlayCursorController.shared.configure(for: targetEntry)
  if let targetEntry {
    OverlayCursorController.shared.showActivity(at: windowCenter(targetEntry))
  }
  let result = action(targetApp)

  if restorePreviousFocus, let previousFrontmost,
    previousFrontmost.processIdentifier != targetApp.processIdentifier, frontmostPID() == targetApp.processIdentifier {
    _ = activateForInput(previousFrontmost)
  }

  return result
}

func mouseEventTypes(for button: CGMouseButton) -> (down: NSEvent.EventType, up: NSEvent.EventType) {
  switch button {
  case .right: return (.rightMouseDown, .rightMouseUp)
  case .center: return (.otherMouseDown, .otherMouseUp)
  default: return (.leftMouseDown, .leftMouseUp)
  }
}

private var pointerEventNumber = 0

func nextPointerEventNumber() -> Int {
  pointerEventNumber = pointerEventNumber == Int(Int32.max) ? 1 : pointerEventNumber + 1
  return pointerEventNumber
}

func pointerWindowReady(_ window: WindowEntry, in app: NSRunningApplication) -> Bool {
  guard app.processIdentifier == window.pid, frontmostPID() == window.pid, !app.isTerminated else { return false }
  // Activation can replace, move or close the window used to resolve the snapshot.
  return refreshWindowEntries().contains { $0.windowID == window.windowID && $0.pid == window.pid && $0.bounds == window.bounds }
}

func windowPointerEvent(_ type: NSEvent.EventType, at point: CGPoint, in window: WindowEntry,
                        number: Int, clicks: Int = 1, pressure: Float = 0) -> CGEvent? {
  guard window.bounds.contains(point) else { return nil }
  // The foreign window number identifies the receiver; its NSWindow is not
  // available in this process. Encode a window-relative, top-left Quartz point
  // through AppKit's primary-screen Y conversion and preserve the native event.
  let relative = CGPoint(x: point.x - window.bounds.minX, y: point.y - window.bounds.minY)
  return NSEvent.mouseEvent(with: type, location: flippedScreenPoint(relative), modifierFlags: [],
    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.windowID),
    context: nil, eventNumber: number, clickCount: clicks, pressure: pressure)?.cgEvent
}

func postClick(at point: CGPoint, in app: NSRunningApplication, window: WindowEntry,
               button: CGMouseButton = .left, clickCount: Int = 1) -> Bool {
  guard pointerWindowReady(window, in: app) else { return false }
  let types = mouseEventTypes(for: button)
  for ordinal in 1...clickCount {
    let number = nextPointerEventNumber()
    guard let down = windowPointerEvent(types.down, at: point, in: window, number: number, clicks: ordinal, pressure: 1),
      let up = windowPointerEvent(types.up, at: point, in: window, number: number, clicks: ordinal),
      frontmostPID() == window.pid else { return false }
    down.postToPid(window.pid)
    up.postToPid(window.pid)
    usleep(clickIntervalDelayMicros)
  }
  return true
}

func clickResult(params: [String: JSONValue]) -> ResultPayload {
  guard case .string(let appRef)? = params["app"] else {
    return makeErrorResult(toolName: "click", code: "internal_error", message: "Missing app parameter")
  }

  let clickCount: Int
  if case .number(let rawCount)? = params["click_count"] {
    clickCount = max(Int(rawCount), 1)
  } else {
    clickCount = 1
  }

  let buttonName: String?
  if case .string(let rawButton)? = params["mouse_button"] {
    buttonName = rawButton
  } else {
    buttonName = nil
  }

  let button = mouseButton(from: buttonName)

  let location: CGPoint
  let pointerWindow: WindowEntry
  if case .string(let elementIndex)? = params["element_index"] {
    guard let app = resolveApp(appRef) else {
      return makeErrorResult(toolName: "click", code: "app_not_found", message: "appNotFound(\"\(appRef)\")")
    }
    guard let element = axElementByIndex(for: app, index: elementIndex) else {
      return makeErrorResult(toolName: "click", code: "invalid_element", message: "\(elementIndex) is an invalid element ID")
    }
    if axBool(element, kAXEnabledAttribute as String) == false {
      return makeErrorResult(toolName: "click", code: "unsupported_action", message: "The target element is disabled.")
    }

    if button == .left, clickCount == 1, let action = primaryAXAction(for: element) {
      let status = AXUIElementPerformAction(element, action as CFString)
      switch status {
      case .success:
        if let bounds = axBounds(element), let point = centerPoint(for: bounds) {
          OverlayCursorController.shared.configure(for: windowInfo(for: app.processIdentifier))
          OverlayCursorController.shared.animate(to: point)
          OverlayCursorController.shared.pulse()
        }
        OverlayCursorController.shared.extendVisibility()
        usleep(actionSettleDelayMicros)
        return getAppStateResult(appRef: appRef)
      case .actionUnsupported, .notImplemented:
        break
      default:
        // A timed-out app may already have performed the action. Never replay it as a click.
        return makeErrorResult(toolName: "click", code: "accessibility_error", message: "Accessibility returned \(status.rawValue) for \(action). Inspect the app before retrying.")
      }
    }

    guard let bounds = axBoundsForInteraction(element), let point = centerPoint(for: bounds) else {
      return makeErrorResult(toolName: "click", code: "invalid_element", message: "The target element has no clickable bounds.")
    }
    guard let window = windowInfo(for: app.processIdentifier) else {
      return makeErrorResult(toolName: "click", code: "invalid_element", message: "The target element has no visible window.")
    }
    location = point
    pointerWindow = window
  } else if case .number(let xValue)? = params["x"], case .number(let yValue)? = params["y"] {
    guard let window = resolvedWindowInfo(appRef: appRef) else {
      return makeErrorResult(toolName: "click", code: "app_not_found", message: "appNotFound(\"\(appRef)\")")
    }
    location = screenPoint(forScreenshotPoint: CGPoint(x: xValue, y: yValue), windowBounds: window.bounds)
    pointerWindow = window
  } else {
    return makeErrorResult(toolName: "click", code: "unsupported_action", message: "Click requires element_index or x/y coordinates.")
  }

  let success = withActivatedApp(appRef: appRef) { targetApp in
    OverlayCursorController.shared.animate(to: location)
    let posted = postClick(at: location, in: targetApp, window: pointerWindow, button: button, clickCount: clickCount)
    OverlayCursorController.shared.pulse()
    OverlayCursorController.shared.extendVisibility()
    return posted
  }
  guard success else {
    return makeErrorResult(toolName: "click", code: "accessibility_error", message: "Could not focus the target or deliver the pointer click.")
  }
  usleep(actionSettleDelayMicros)
  return getAppStateResult(appRef: appRef)
}

func dragResult(params: [String: JSONValue]) -> ResultPayload {
  guard case .string(let appRef)? = params["app"] else {
    return makeErrorResult(toolName: "drag", code: "internal_error", message: "Missing app parameter")
  }
  guard case .number(let fromX)? = params["from_x"],
    case .number(let fromY)? = params["from_y"],
    case .number(let toX)? = params["to_x"],
    case .number(let toY)? = params["to_y"]
  else {
    return makeErrorResult(toolName: "drag", code: "internal_error", message: "Missing drag coordinates")
  }

  let from = CGPoint(x: fromX, y: fromY)
  let to = CGPoint(x: toX, y: toY)
  guard let window = resolvedWindowInfo(appRef: appRef) else {
    return makeErrorResult(toolName: "drag", code: "app_not_found", message: "appNotFound(\"\(appRef)\")")
  }
  let fromScreen = screenPoint(forScreenshotPoint: from, windowBounds: window.bounds)
  let toScreen = screenPoint(forScreenshotPoint: to, windowBounds: window.bounds)
  let success = withActivatedApp(appRef: appRef) { targetApp in
    OverlayCursorController.shared.animate(to: fromScreen, duration: 0.14)
    let number = nextPointerEventNumber()
    guard pointerWindowReady(window, in: targetApp),
      let down = windowPointerEvent(.leftMouseDown, at: fromScreen, in: window, number: number, pressure: 1),
      let up = windowPointerEvent(.leftMouseUp, at: toScreen, in: window, number: number) else { return false }
    down.postToPid(window.pid)
    var lastPoint = fromScreen
    let steps = 12
    for index in 1...steps {
      let progress = Double(index) / Double(steps)
      let point = CGPoint(x: fromScreen.x + (toScreen.x - fromScreen.x) * progress,
                          y: fromScreen.y + (toScreen.y - fromScreen.y) * progress)
      guard frontmostPID() == window.pid,
        let movement = windowPointerEvent(.leftMouseDragged, at: point, in: window, number: number, pressure: 1)
      else {
        // Balance the original down in the original receiver if focus changes.
        if !targetApp.isTerminated,
          let release = windowPointerEvent(.leftMouseUp, at: lastPoint, in: window, number: number) {
          release.postToPid(window.pid)
        }
        return false
      }
      movement.postToPid(window.pid)
      lastPoint = point
      OverlayCursorController.shared.move(to: point)
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    up.postToPid(window.pid)
    OverlayCursorController.shared.pulse(.drag)
    OverlayCursorController.shared.extendVisibility()
    return true
  }

  if !success {
    return makeErrorResult(toolName: "drag", code: "internal_error", message: "Could not deliver the drag to the focused target window.")
  }

  usleep(actionSettleDelayMicros)
  return getAppStateResult(appRef: appRef)
}

func postKeyPair(to pid: pid_t, keyCode: CGKeyCode, flags: CGEventFlags = [], text: String? = nil) -> Bool {
  guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
    let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
  else { return false }

  keyDown.flags = flags
  keyUp.flags = flags
  if let text {
    let units = Array(text.utf16)
    keyDown.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    keyUp.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
  }
  guard frontmostPID() == pid else { return false }
  // Address both halves to the same process even if the user changes focus.
  keyDown.postToPid(pid)
  keyUp.postToPid(pid)
  return true
}

func modifierFlags(from parts: ArraySlice<String>) -> CGEventFlags? {
  var flags: CGEventFlags = []
  for part in parts {
    switch part.lowercased() {
    case "cmd", "command", "super": flags.insert(.maskCommand)
    case "ctrl", "control": flags.insert(.maskControl)
    case "alt", "option": flags.insert(.maskAlternate)
    case "shift": flags.insert(.maskShift)
    default: return nil
    }
  }
  return flags
}

// Command can select a different mapping (e.g. Dvorak - QWERTY ⌘). Resolve
// the named key against that table, then preserve the caller's other modifiers.
func printableKey(for key: String, flags: CGEventFlags, source: TISInputSource) -> (code: CGKeyCode, flags: CGEventFlags)? {
  guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
  let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
  guard let bytes = CFDataGetBytePtr(data) else { return nil }
  let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
  let command = flags.contains(.maskCommand) ? UInt32(cmdKey >> 8) : 0
  let keyboardType = UInt32(LMGetKbdType())
  for impliedShift in [false, true] {
    let mods = command | (impliedShift ? UInt32(shiftKey >> 8) : 0)
    // A numbered shortcut belongs on the main keyboard, not the numeric keypad.
    for code: UInt16 in 0..<128 where !(65...92).contains(code) {
      var deadKey: UInt32 = 0
      var length = 0
      var units = [UniChar](repeating: 0, count: 8)
      let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), mods, keyboardType,
                                  OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, units.count, &length, &units)
      if status == noErr, length > 0, String(decoding: units.prefix(length), as: UTF16.self).lowercased() == key.lowercased() {
        return (code, impliedShift ? flags.union(.maskShift) : flags)
      }
    }
  }
  return nil
}

func namedKeyCode(for rawKey: String) -> CGKeyCode? {
  switch rawKey.lowercased() {
  case "return", "enter": return 36
  case "tab": return 48
  case "space": return 49
  case "delete", "backspace": return 51
  case "escape", "esc": return 53
  case "left": return 123
  case "right": return 124
  case "down": return 125
  case "up": return 126
  default: return nil
  }
}

func typeTextResult(params: [String: JSONValue]) -> ResultPayload {
  guard case .string(let appRef)? = params["app"] else {
    return makeErrorResult(toolName: "type_text", code: "internal_error", message: "Missing app parameter")
  }
  guard case .string(let text)? = params["text"] else {
    return makeErrorResult(toolName: "type_text", code: "internal_error", message: "Missing text parameter")
  }

  guard resolveApp(appRef) != nil || resolvedWindowInfo(appRef: appRef) != nil else {
    return makeErrorResult(toolName: "type_text", code: "app_not_found", message: "appNotFound(\"\(appRef)\")")
  }
  var postedCharacters = 0
  let success = withActivatedApp(appRef: appRef, restorePreviousFocus: true) { targetApp in
    if let point = focusPoint(for: appRef) { revealInteractionPoint(point) }

    for (index, character) in text.enumerated() {
      if !postKeyPair(to: targetApp.processIdentifier, keyCode: 0, text: String(character)) {
        return false
      }
      postedCharacters += 1
      if index % 30 == 0 {
        OverlayCursorController.shared.extendVisibility()
      }
      RunLoop.current.run(until: Date().addingTimeInterval(Double(keyRepeatDelayMicros) / 1_000_000))
    }
    OverlayCursorController.shared.extendVisibility()
    return true
  }

  if !success {
    return makeErrorResult(toolName: "type_text", code: "accessibility_error", message: "Could not focus the target or finish typing. Sent \(postedCharacters) characters; inspect the field before retrying.")
  }

  usleep(actionSettleDelayMicros)
  return getAppStateResult(appRef: appRef)
}

func pressKeyResult(params: [String: JSONValue]) -> ResultPayload {
  guard case .string(let appRef)? = params["app"] else {
    return makeErrorResult(toolName: "press_key", code: "internal_error", message: "Missing app parameter")
  }
  guard case .string(let keySpec)? = params["key"] else {
    return makeErrorResult(toolName: "press_key", code: "internal_error", message: "Missing key parameter")
  }

  let parts = keySpec.split(separator: "+").map(String.init)
  guard let rawKey = parts.last, !rawKey.isEmpty else {
    return makeErrorResult(toolName: "press_key", code: "internal_error", message: "Invalid key parameter")
  }

  guard resolveApp(appRef) != nil || resolvedWindowInfo(appRef: appRef) != nil else {
    return makeErrorResult(toolName: "press_key", code: "app_not_found", message: "appNotFound(\"\(appRef)\")")
  }
  guard let requestedFlags = modifierFlags(from: parts.dropLast()[...]) else {
    return makeErrorResult(toolName: "press_key", code: "unsupported_action", message: "Unknown modifier in key specification: \(keySpec)")
  }
  let namedCode = namedKeyCode(for: rawKey)
  guard namedCode != nil || rawKey.count == 1 else {
    return makeErrorResult(toolName: "press_key", code: "unsupported_action", message: "Unsupported key specification: \(keySpec)")
  }
  var missingLayoutKey = false
  let success = withActivatedApp(appRef: appRef, restorePreviousFocus: true) { targetApp in
    if let point = focusPoint(for: appRef) { revealInteractionPoint(point) }
    // macOS can switch input sources with the foreground document.
    var flags = requestedFlags
    var code = namedCode
    if code == nil, let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let match = printableKey(for: rawKey, flags: flags, source: source) {
      code = match.code
      flags = match.flags
    }
    guard code != nil || flags.isEmpty else {
      missingLayoutKey = true
      return false
    }
    let posted = postKeyPair(to: targetApp.processIdentifier, keyCode: code ?? 0, flags: flags, text: code == nil ? rawKey : nil)
    OverlayCursorController.shared.extendVisibility()
    if posted { RunLoop.current.run(until: Date().addingTimeInterval(Double(actionSettleDelayMicros) / 1_000_000)) }
    return posted
  }

  if missingLayoutKey {
    return makeErrorResult(toolName: "press_key", code: "unsupported_action", message: "Key specification is unavailable in the active keyboard layout: \(keySpec)")
  }
  if !success {
    return makeErrorResult(
      toolName: "press_key",
      code: "accessibility_error",
      message: "Could not focus the target or deliver key specification: \(keySpec)"
    )
  }

  return getAppStateResult(appRef: appRef)
}

func backgroundOnlyRefusal(_ tool: String, _ reason: String) -> ResultPayload {
  makeErrorResult(toolName: tool, code: "requires_foreground", message: reason)
}

struct ForegroundObservation {
  let workspace: pid_t?
  let focusedApp: pid_t?
  let focusedElement: pid_t?
  let windowOwner: pid_t?

  func verifiesBackground(target: pid_t, targetActive: Bool) -> Bool {
    guard target > 0, !targetActive, let workspace, workspace > 0, workspace != target else { return false }
    let independent = [focusedApp, focusedElement, windowOwner].compactMap { $0 }
    return !independent.isEmpty && independent.allSatisfy { $0 == workspace }
  }
}

func visibleFrontWindowOwner(_ windows: [[String: Any]]) -> pid_t? {
  // WindowServer returns on-screen windows in front-to-back order. Ignore menus,
  // transparent surfaces and other levels, which do not identify the key app.
  let front = windows.first {
    ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.normalWindow)) &&
      (($0[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0) > 0
  }
  return front?[kCGWindowOwnerPID as String] as? pid_t
}

func initializeQuietAppKit() -> Bool {
  if NSApp != nil { return true }
  let app = NSApplication.shared
  return app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited)
}

func backgroundTargetRefusal(_ target: NSRunningApplication) -> ResultPayload? {
  guard initializeQuietAppKit() else {
    return backgroundOnlyRefusal("set_value", "Could not start a nonactivating focus observer. No value was written.")
  }
  // AppKit updates running-application properties on the main run loop. The
  // input reader waits for this entire handler, so no other request can nest here.
  RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.015))
  let system = AXUIElementCreateSystemWide()
  let app = accessibilityOwner(system, kAXFocusedApplicationAttribute as CFString)
  let element = accessibilityOwner(system, kAXFocusedUIElementAttribute as CFString)
  let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  let observed = ForegroundObservation(workspace: NSWorkspace.shared.frontmostApplication?.processIdentifier,
    focusedApp: app.pid, focusedElement: element.pid, windowOwner: visibleFrontWindowOwner(windows))
  let active = target.isActive
  let terminated = target.isTerminated
  guard !terminated && observed.verifiesBackground(target: target.processIdentifier, targetActive: active) else {
    func pid(_ value: pid_t?) -> String { value.map(String.init) ?? "unknown" }
    return backgroundOnlyRefusal("set_value",
      "Background focus could not be verified. No value was written. " +
      "target=\(target.processIdentifier) active=\(active) terminated=\(terminated) workspace=\(pid(observed.workspace)) " +
      "AXApp=\(pid(app.pid))(\(app.status.rawValue)) AXElement=\(pid(element.pid))(\(element.status.rawValue)) " +
      "frontWindow=\(pid(observed.windowOwner))")
  }
  return nil
}

func setBackgroundValue(appRef: String, elementIndex: String, value: String) -> ResultPayload {
  let ref = appRef.lowercased()
  let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
  let bundles = running.filter { $0.bundleIdentifier?.lowercased() == ref }
  let matches = bundles.isEmpty ? running.filter { $0.localizedName?.lowercased() == ref } : bundles
  guard !matches.isEmpty else {
    return makeErrorResult(toolName: "set_value", code: "app_not_found", message: "The target app is not running.")
  }
  guard matches.count == 1, let app = matches.first else {
    return backgroundOnlyRefusal("set_value", "The app reference matched \(matches.count) running processes. No value was written.")
  }
  if let refusal = backgroundTargetRefusal(app) { return refusal }
  guard let element = axElementByIndex(for: app, index: elementIndex) else {
    return makeErrorResult(toolName: "set_value", code: "invalid_element", message: "The element is missing or ambiguous. Refresh the app state.")
  }
  var owner: pid_t = 0
  guard AXUIElementGetPid(element, &owner) == .success, owner == app.processIdentifier,
    axBool(element, kAXEnabledAttribute as String) != false, axIsSettable(element, kAXValueAttribute as String) else {
    return backgroundOnlyRefusal("set_value", "The addressed element could not be verified as writable in the target app. No value was written.")
  }
  // AX traversal can take time. Check the process receiving input immediately before the one allowed write.
  if let refusal = backgroundTargetRefusal(app) { return refusal }
  let status = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString)
  if status == .attributeUnsupported || status == .notImplemented || status == .actionUnsupported {
    return backgroundOnlyRefusal("set_value", "The app rejected the direct Accessibility write as unsupported.")
  }
  guard status == .success else {
    return makeErrorResult(toolName: "set_value", code: "accessibility_error",
      message: "The direct Accessibility write returned error \(status.rawValue). Inspect the field before retrying.")
  }
  var result = getAppStateResult(appRef: appRef, resolvedApp: app, resolvedEntry: windowInfo(for: owner), backgroundOnly: true)
  result.toolName = "set_value"
  return result
}

func setValueResult(params: [String: JSONValue], backgroundOnly: Bool = false) -> ResultPayload {
  guard case .string(let appRef)? = params["app"] else {
    return makeErrorResult(toolName: "set_value", code: "internal_error", message: "Missing app parameter")
  }
  guard case .string(let elementIndex)? = params["element_index"] else {
    return makeErrorResult(toolName: "set_value", code: "internal_error", message: "Missing element_index parameter")
  }
  guard case .string(let value)? = params["value"] else {
    return makeErrorResult(toolName: "set_value", code: "internal_error", message: "Missing value parameter")
  }

  if backgroundOnly {
    return setBackgroundValue(appRef: appRef, elementIndex: elementIndex, value: value)
  }

  guard let app = resolveApp(appRef) else {
    return makeErrorResult(toolName: "set_value", code: "app_not_found", message: "appNotFound(\"\(appRef)\")")
  }
  guard let element = axElementByIndex(for: app, index: elementIndex) else {
    return makeErrorResult(toolName: "set_value", code: "invalid_element", message: "\(elementIndex) is an invalid element ID")
  }

  let targetPoint = axBounds(element).map { CGPoint(x: $0.x + ($0.width / 2), y: $0.y + ($0.height / 2)) }

  if let targetPoint {
    revealInteractionPoint(targetPoint)
  }

  var success = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString) == .success
  if !success {
    success = withActivatedApp(appRef: appRef) { _ in
      AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString) == .success
    }
  }

  if !success {
    return makeErrorResult(toolName: "set_value", code: "accessibility_error", message: "Accessibility error: Unable to set element value")
  }

  OverlayCursorController.shared.extendVisibility()
  usleep(actionSettleDelayMicros)
  return getAppStateResult(appRef: appRef)
}

func axActionName(for action: String) -> String {
  switch action.lowercased() {
  case "raise":
    return kAXRaiseAction as String
  case "press":
    return kAXPressAction as String
  case "confirm":
    return kAXConfirmAction as String
  case "cancel":
    return kAXCancelAction as String
  case "showmenu":
    return kAXShowMenuAction as String
  case "pick":
    return kAXPickAction as String
  default:
    if action.hasPrefix("AX") {
      return action
    }
    return action
  }
}

func performSecondaryActionResult(params: [String: JSONValue]) -> ResultPayload {
  guard case .string(let appRef)? = params["app"] else {
    return makeErrorResult(toolName: "perform_secondary_action", code: "internal_error", message: "Missing app parameter")
  }
  guard case .string(let elementIndex)? = params["element_index"] else {
    return makeErrorResult(toolName: "perform_secondary_action", code: "internal_error", message: "Missing element_index parameter")
  }
  guard case .string(let action)? = params["action"] else {
    return makeErrorResult(toolName: "perform_secondary_action", code: "internal_error", message: "Missing action parameter")
  }

  guard let app = resolveApp(appRef) else {
    return makeErrorResult(toolName: "perform_secondary_action", code: "app_not_found", message: "appNotFound(\"\(appRef)\")")
  }
  guard let element = axElementByIndex(for: app, index: elementIndex) else {
    return makeErrorResult(toolName: "perform_secondary_action", code: "invalid_element", message: "\(elementIndex) is an invalid element ID")
  }

  let resolvedAction = axActionName(for: action)
  let success: Bool
  if resolvedAction == kAXRaiseAction as String {
    success = withActivatedApp(appRef: appRef, restorePreviousFocus: false) { _ in
      let status = AXUIElementPerformAction(element, resolvedAction as CFString)
      return status == .success || frontmostPID() == app.processIdentifier
    }
  } else {
    let status = AXUIElementPerformAction(element, resolvedAction as CFString)
    switch status {
    case .success:
      success = true
    case .actionUnsupported, .notImplemented:
      if resolvedAction == kAXPressAction as String,
        axBool(element, kAXEnabledAttribute as String) != false,
        let bounds = axBounds(element), let center = centerPoint(for: bounds),
        let window = windowInfo(for: app.processIdentifier) {
        success = withActivatedApp(appRef: appRef) { targetApp in
          let focusedStatus = AXUIElementPerformAction(element, resolvedAction as CFString)
          if focusedStatus == .success { return true }
          guard focusedStatus == .actionUnsupported || focusedStatus == .notImplemented else { return false }
          OverlayCursorController.shared.animate(to: center)
          let clicked = postClick(at: center, in: targetApp, window: window)
          OverlayCursorController.shared.pulse()
          OverlayCursorController.shared.extendVisibility()
          return clicked
        }
      } else if resolvedAction == kAXShowMenuAction as String {
        success = withActivatedApp(appRef: appRef) { _ in
          AXUIElementPerformAction(element, resolvedAction as CFString) == .success
        }
      } else {
        success = false
      }
    default:
      return makeErrorResult(
        toolName: "perform_secondary_action", code: "accessibility_error",
        message: "Accessibility returned \(status.rawValue) for \(action). Inspect the app before retrying."
      )
    }
  }

  if !success {
    return makeErrorResult(
      toolName: "perform_secondary_action",
      code: "accessibility_error",
      message: "Accessibility error: Unable to perform action \(action)"
    )
  }

  usleep(actionSettleDelayMicros)
  return getAppStateResult(appRef: appRef)
}

enum ScrollDirection: String {
  case up, down, left, right

  var vertical: Bool { self == .up || self == .down }
  var increases: Bool { self == .down || self == .right }
  func extent(_ bounds: BoundsPayload) -> CGFloat { vertical ? bounds.height : bounds.width }
}

func nextScrollValue(current: Double, range: ClosedRange<Double>, viewport: CGFloat, document: CGFloat,
                     direction: ScrollDirection, pages: Int) -> Double? {
  guard viewport.isFinite, document.isFinite, viewport > 0, document > viewport, pages > 0,
    range.lowerBound < range.upperBound, range.contains(current) else { return nil }
  let page = (range.upperBound - range.lowerBound) * viewport / (document - viewport)
  let next = current + (direction.increases ? page : -page) * Double(pages)
  return min(range.upperBound, max(range.lowerBound, next))
}

func axNumber(_ element: AXUIElement, _ attribute: String) -> Double? {
  guard let number = axValue(element, attribute) as? NSNumber, number.doubleValue.isFinite else { return nil }
  return number.doubleValue
}

func scrollBar(for area: AXUIElement, direction: ScrollDirection) -> AXUIElement? {
  let attribute = direction.vertical ? kAXVerticalScrollBarAttribute : kAXHorizontalScrollBarAttribute
  if let bar = axElementValue(area, attribute as String) { return bar }
  let orientation = direction.vertical ? kAXVerticalOrientationValue : kAXHorizontalOrientationValue
  return axChildren(area).first {
    axString($0, kAXRoleAttribute as String) == kAXScrollBarRole as String &&
      axString($0, kAXOrientationAttribute as String) == orientation as String
  }
}

func scrollSnapshot(appRef: String, method: String, movement: String) -> ResultPayload {
  var result = getAppStateResult(appRef: appRef)
  if result.ok {
    result.toolName = "scroll"
    result.data = (result.data ?? [:]).merging(["scrollMethod": .string(method), "scrollMovement": .string(movement)]) { _, new in new }
    if movement == "unverified" {
      result.warnings.append("A scroll event was sent. This control has no readable scroll position; check the returned snapshot for movement.")
    }
  }
  return result
}

func windowScrollEvent(direction: String, pages: Int, viewport: CGFloat, at point: CGPoint, in window: WindowEntry) -> CGEvent? {
  guard pages > 0, viewport.isFinite, viewport > 0 else { return nil }
  let delta = Int32(min(CGFloat(Int32.max), max(1, (viewport * CGFloat(pages)).rounded())))
  let axes: (Int32, Int32)
  switch direction.lowercased() {
  case "up": axes = (delta, 0)
  case "down": axes = (-delta, 0)
  case "left": axes = (0, delta)
  case "right": axes = (0, -delta)
  default: return nil
  }
  // A bare CG scroll event has no AppKit window number. Retain the addressed
  // event's window while copying the pixel/line deltas from a native wheel event.
  guard let event = windowPointerEvent(.mouseMoved, at: point, in: window, number: nextPointerEventNumber(), clicks: 0),
    let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                        wheel1: axes.0, wheel2: axes.1, wheel3: 0) else { return nil }
  event.type = .scrollWheel
  for field: CGEventField in [.scrollWheelEventIsContinuous, .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                              .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
                              .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2] {
    event.setIntegerValueField(field, value: wheel.getIntegerValueField(field))
  }
  return event
}

func scrollResult(params: [String: JSONValue]) -> ResultPayload {
  guard case .string(let appRef)? = params["app"] else {
    return makeErrorResult(toolName: "scroll", code: "internal_error", message: "Missing app parameter")
  }
  guard case .string(let elementIndex)? = params["element_index"] else {
    return makeErrorResult(toolName: "scroll", code: "internal_error", message: "Missing element_index parameter")
  }
  guard case .string(let direction)? = params["direction"] else {
    return makeErrorResult(toolName: "scroll", code: "internal_error", message: "Missing direction parameter")
  }

  guard let axis = ScrollDirection(rawValue: direction.lowercased()) else {
    return makeErrorResult(toolName: "scroll", code: "unsupported_action", message: "Unknown scroll direction: \(direction)")
  }
  var pages = 1
  if case .number(let rawPages)? = params["pages"] {
    guard let count = Int(exactly: rawPages), count > 0 else {
      return makeErrorResult(toolName: "scroll", code: "unsupported_action", message: "pages must be a positive integer.")
    }
    pages = count
  }
  guard let target = resolveElementTarget(appRef: appRef, elementIndex: elementIndex) else {
    return makeErrorResult(toolName: "scroll", code: "invalid_element", message: "\(elementIndex) is an invalid element ID")
  }
  guard let area = scrollArea(for: target.element), let bounds = axBoundsForInteraction(area),
    let point = centerPoint(for: bounds) else {
    return makeErrorResult(toolName: "scroll", code: "unsupported_action", message: "The target has no accessible scroll area.")
  }
  let bar = scrollBar(for: area, direction: axis)
  let before = bar.flatMap { axNumber($0, kAXValueAttribute as String) }
  var method: String?
  if let bar, let before {
    // AppKit NSScroller may omit AXMinValue/AXMaxValue; its value is normalized to 0...1.
    let minimum = axNumber(bar, kAXMinValueAttribute as String) ?? 0
    let maximum = axNumber(bar, kAXMaxValueAttribute as String) ?? 1
    if minimum <= before && before <= maximum,
      before == (axis.increases ? maximum : minimum) {
      return scrollSnapshot(appRef: appRef, method: "accessibility", movement: "at_boundary")
    }
    var status: AXError = .actionUnsupported
    let pageSubrole = axis.increases ? kAXIncrementPageSubrole : kAXDecrementPageSubrole
    if pages == 1, let button = axChildren(bar).first(where: { axString($0, kAXSubroleAttribute as String) == pageSubrole as String }),
      axActions(button).contains(kAXPressAction as String) {
      status = AXUIElementPerformAction(button, kAXPressAction as CFString)
      if status == .success { method = "accessibility_page" }
    }
    if status == .actionUnsupported || status == .notImplemented {
      let content = axElementArray(area, kAXContentsAttribute as String).compactMap(axBounds)
      let document = content.map(axis.extent).max() ?? 0
      if maximum > minimum, axIsSettable(bar, kAXValueAttribute as String),
        let next = nextScrollValue(current: before, range: minimum...maximum, viewport: axis.extent(bounds),
                                   document: document, direction: axis, pages: pages) {
        status = AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: next))
        if status == .success { method = "accessibility_value" }
      }
    }
    if status != .success && status != .actionUnsupported && status != .notImplemented && status != .attributeUnsupported {
      return makeErrorResult(toolName: "scroll", code: "accessibility_error", message: "Scroll delivery is uncertain (AX error \(status.rawValue)); inspect the app before retrying.")
    }
  }
  if method == nil {
    guard let window = windowInfo(for: target.app.processIdentifier),
      let event = windowScrollEvent(direction: direction, pages: pages, viewport: axis.extent(bounds), at: point, in: window) else {
      return makeErrorResult(toolName: "scroll", code: "unsupported_action", message: "The scroll target is outside the selected window.")
    }
    let sent = withActivatedApp(appRef: appRef) { app in
      guard pointerWindowReady(window, in: app) else { return false }
      event.timestamp = DispatchTime.now().uptimeNanoseconds
      event.postToPid(window.pid)
      return true
    }
    guard sent else {
      return makeErrorResult(toolName: "scroll", code: "accessibility_error", message: "Could not deliver the scroll to the focused target window.")
    }
    method = "window_wheel"
  }
  if let before, let bar {
    let moved = waitForAsyncResult(timeout: 0.5, pollInterval: 0.025) {
      guard let after = axNumber(bar, kAXValueAttribute as String) else { return false }
      return axis.increases ? after > before : after < before
    }
    if !moved {
      return makeErrorResult(toolName: "scroll", code: "accessibility_error", message: "Scroll was sent but the scrollbar did not move in the requested direction.")
    }
  }
  OverlayCursorController.shared.configure(for: windowInfo(for: target.app.processIdentifier))
  OverlayCursorController.shared.animate(to: point, duration: 0.14)
  OverlayCursorController.shared.pulse(axis.vertical ? .verticalScroll : .horizontalScroll)
  OverlayCursorController.shared.extendVisibility()
  return scrollSnapshot(appRef: appRef, method: method ?? "window_wheel", movement: before == nil ? "unverified" : "verified")
}

func checkPermissionsResult() -> ResultPayload {
  let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
  let captureHelper = executable.deletingLastPathComponent().appendingPathComponent("WindowCaptureHelper")
  let accessibility = AXIsProcessTrusted()
  // Screen capture runs in its own executable. Ask it under the same parent as a real screenshot.
  guard let status = captureHelperOutput(arguments: ["--check-permission"]),
    status == "granted" || status == "missing" else {
    return makeErrorResult(toolName: "check_permissions", code: "internal_error", message: "Could not check Screen Recording with \(captureHelper.path).")
  }
  let recording = status == "granted"
  var lines = [
    "Accessibility: \(accessibility ? "granted" : "missing") (\(executable.path))",
    "Screen Recording: \(status) (\(captureHelper.path))"
  ]
  if !accessibility || !recording {
    lines.append("Open System Settings > Privacy & Security. Enable the missing permission for the app that launched this server or the helper macOS lists, fully quit and reopen the host, then check again.")
  }
  return ResultPayload(
    ok: true, toolName: "check_permissions", app: nil, snapshot: nil, artifacts: nil,
    data: [
      "accessibility": .bool(accessibility), "screenRecording": .bool(recording),
      "accessibilityHelper": .string(executable.path), "screenCaptureHelper": .string(captureHelper.path)
    ],
    warnings: [], meta: MetaPayload(observedShape: "text", rawText: lines.joined(separator: "\n")), error: nil
  )
}

// AX actions can cause the target to activate even when the helper never calls
// activate(). Include the refreshed snapshot in the scope of this focus check.
func focusBeforeRequest(_ request: Request) -> (previous: NSRunningApplication, target: pid_t)? {
  guard case .string(let ref)? = request.params["app"] else { return nil }
  if request.method == "perform_secondary_action", case .string(let action)? = request.params["action"],
    axActionName(for: action) == kAXRaiseAction as String { return nil }
  guard let pid = frontmostPID(), let previous = NSRunningApplication(processIdentifier: pid),
    let target = resolveApp(ref)?.processIdentifier ?? resolvedWindowInfo(appRef: ref)?.pid,
    pid != target else { return nil }
  return (previous, target)
}

// Route strict requests before focus bookkeeping, which may reactivate the previous app.
func backgroundOnlyResult(_ request: Request, maxElements: Int = 400) -> ResultPayload? {
  guard let flag = request.params["background_only"] else { return nil }
  guard case .bool(let enabled) = flag else {
    return makeErrorResult(toolName: request.method, code: "unsupported_action", message: "background_only must be a Boolean.")
  }
  guard enabled else { return nil }
  switch request.method {
  case "check_permissions": return checkPermissionsResult()
  case "list_apps": return listAppsResult()
  case "get_app_state":
    guard case .string(let ref)? = request.params["app"] else {
      return makeErrorResult(toolName: request.method, code: "internal_error", message: "Missing app parameter")
    }
    return getAppStateResult(appRef: ref, backgroundOnly: true, maxElements: maxElements)
  case "set_value": return setValueResult(params: request.params, backgroundOnly: true)
  default:
    return backgroundOnlyRefusal(request.method, "\(request.method) requires foreground access. No input was sent.")
  }
}

struct WindowTargetError: Error {
  let code: String
  let message: String

  init(_ code: String, _ message: String) { self.code = code; self.message = message }
}

func exactApp(_ ref: String) throws -> NSRunningApplication {
  let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
  let name = ref.lowercased()
  let bundles = apps.filter { $0.bundleIdentifier?.lowercased() == name }
  let matches = bundles.isEmpty ? apps.filter { $0.localizedName?.lowercased() == name } : bundles
  guard !matches.isEmpty else { throw WindowTargetError("app_not_found", "The requested app is not running.") }
  guard matches.count == 1 else { throw WindowTargetError("ambiguous_window", "The app reference matches several running processes.") }
  return matches[0]
}

func exactWindowEntries(for app: NSRunningApplication) -> [WindowEntry] {
  let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  return rows.compactMap { row in
    guard row[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
      row[kCGWindowLayer as String] as? Int == 0, let id = row[kCGWindowNumber as String] as? CGWindowID, id != 0,
      let rect = row[kCGWindowBounds as String] as? [String: Any],
      let bounds = CGRect(dictionaryRepresentation: rect as CFDictionary), !bounds.isEmpty else { return nil }
    return WindowEntry(pid: app.processIdentifier, windowID: id, ownerName: app.localizedName ?? "",
      title: row[kCGWindowName as String] as? String, bounds: bounds)
  }
}

func matchesWindow(_ entry: WindowEntry, bounds: BoundsPayload, title: String?) -> Bool {
  if let cg = entry.title, !cg.isEmpty, let ax = title, !ax.isEmpty, cg != ax { return false }
  return abs(entry.bounds.minX - bounds.x) <= 1 && abs(entry.bounds.minY - bounds.y) <= 1 &&
    abs(entry.bounds.width - bounds.width) <= 1 && abs(entry.bounds.height - bounds.height) <= 1
}

struct AXWindowGeometry {
  let bounds: BoundsPayload
  let title: String?
}

func exactAXWindowIndex(entry: WindowEntry, siblings: [WindowEntry], windows: [AXWindowGeometry]) throws -> Int {
  let candidates = windows.indices.filter { matchesWindow(entry, bounds: windows[$0].bounds, title: windows[$0].title) }
  guard !candidates.isEmpty else {
    let sameBounds = windows.filter { matchesWindow(entry, bounds: $0.bounds, title: nil) }.count
    throw WindowTargetError("ambiguous_window",
      "Window \(entry.windowID) matched 0 of \(windows.count) readable Accessibility windows. \(sameBounds) had matching bounds. Refresh after the window settles.")
  }
  guard candidates.count == 1 else {
    throw WindowTargetError("ambiguous_window", "Window \(entry.windowID) matched \(candidates.count) Accessibility windows.")
  }
  let match = windows[candidates[0]]
  let siblingsMatched = siblings.filter { matchesWindow($0, bounds: match.bounds, title: match.title) }.count
  guard siblingsMatched == 1 else {
    throw WindowTargetError("ambiguous_window", "\(siblingsMatched) Core Graphics windows match the same Accessibility window.")
  }
  return candidates[0]
}

func exactAXWindow(app: NSRunningApplication, entry: WindowEntry, siblings: [WindowEntry]) throws -> AXUIElement {
  let appElement = AXUIElementCreateApplication(app.processIdentifier)
  var candidates: [(element: AXUIElement, geometry: AXWindowGeometry)] = []
  for window in axElementArray(appElement, kAXWindowsAttribute as String) {
    guard axString(window, kAXRoleAttribute as String) == kAXWindowRole as String,
      !candidates.contains(where: { CFEqual($0.element, window) }), let bounds = axBounds(window) else { continue }
    candidates.append((window, AXWindowGeometry(bounds: bounds, title: axString(window, kAXTitleAttribute as String))))
  }
  let index = try exactAXWindowIndex(entry: entry, siblings: siblings, windows: candidates.map(\.geometry))
  return candidates[index].element
}

func attachedSheets(to window: AXUIElement, app: NSRunningApplication) -> [AXUIElement] {
  var sheets: [AXUIElement] = []
  func append(_ sheet: AXUIElement) {
    if !sheets.contains(where: { CFEqual($0, sheet) }) { sheets.append(sheet) }
  }
  // Most AppKit sheets are direct children. Some providers expose an intervening group.
  var pending = [(window, 0)]
  var visited = 0
  while let (parent, depth) = pending.popLast(), visited < 180 {
    for child in axChildPage(parent, limit: min(80, 180 - visited)).elements {
      visited += 1
      let role = axString(child, kAXRoleAttribute as String)
      if role == kAXSheetRole as String { append(child) }
      else if depth < 2 && (role == kAXGroupRole as String || role == "AXUnknown" || role == "AXSplitGroup") {
        pending.append((child, depth + 1))
      }
    }
  }
  if let focused = axFocusedElement(for: app),
    let top = axElementValue(focused, kAXTopLevelUIElementAttribute as String),
    axString(top, kAXRoleAttribute as String) == kAXSheetRole as String,
    let owner = axElementValue(top, kAXWindowAttribute as String) ?? axElementValue(focused, kAXWindowAttribute as String),
    CFEqual(owner, window) { append(top) }
  return sheets
}

final class AttachedSheet {
  let ref = UUID().uuidString
  let windowID: CGWindowID
  let pid: pid_t
  let window: AXUIElement
  let element: AXUIElement
  private var observers: [AXObserver] = []

  init(entry: WindowEntry, window: AXUIElement, element: AXUIElement) {
    self.windowID = entry.windowID
    self.pid = entry.pid
    self.window = window
    self.element = element
    _ = observe(element, notification: kAXUIElementDestroyedNotification as CFString)
    // AppKit can reuse a panel object. A new sheet presentation invalidates
    // an earlier reference even if the accessibility provider reuses the node.
    if !observe(window, notification: kAXSheetCreatedNotification as CFString) {
      _ = observe(AXUIElementCreateApplication(entry.pid), notification: kAXSheetCreatedNotification as CFString)
    }
  }

  private func observe(_ observed: AXUIElement, notification: CFString) -> Bool {
    var owner: pid_t = 0
    guard AXUIElementGetPid(observed, &owner) == .success else { return false }
    var created: AXObserver?
    let status = AXObserverCreate(owner, { observer, _, _, _ in
      sheetPins.removeAll { pin in pin.observers.contains(where: { CFEqual($0, observer) }) }
    }, &created)
    guard status == .success, let created,
      AXObserverAddNotification(created, observed, notification, nil) == .success else { return false }
    observers.append(created)
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
    return true
  }

  deinit {
    for observer in observers {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }
  }

  var payload: SheetPayload {
    SheetPayload(ref: ref, role: kAXSheetRole as String, title: axString(element, kAXTitleAttribute as String))
  }
}

private var sheetPins: [AttachedSheet] = []

func sheetHandles(window: AXUIElement, entry: WindowEntry, app: NSRunningApplication) -> [AttachedSheet] {
  let current = attachedSheets(to: window, app: app)
  sheetPins.removeAll { pin in
    pin.windowID == entry.windowID && (pin.pid != entry.pid || !CFEqual(pin.window, window) ||
      !current.contains(where: { CFEqual($0, pin.element) }))
  }
  return current.map { element in
    if let pin = sheetPins.first(where: { $0.pid == entry.pid && $0.windowID == entry.windowID && CFEqual($0.element, element) }) {
      return pin
    }
    if sheetPins.count >= 128 { sheetPins.removeFirst() }
    let pin = AttachedSheet(entry: entry, window: window, element: element)
    sheetPins.append(pin)
    return pin
  }
}

struct ExactWindowTarget {
  let app: NSRunningApplication
  let entry: WindowEntry
  let window: AXUIElement
  let attachments: [AttachedSheet]
  let sheet: AttachedSheet?
  var root: AXUIElement { sheet?.element ?? window }

  init(app: NSRunningApplication, windowID: CGWindowID, sheetRef: String?) throws {
    self.app = app
    let entries = exactWindowEntries(for: app)
    guard !app.isTerminated, let entry = entries.first(where: { $0.windowID == windowID }) else {
      throw WindowTargetError("window_not_found", "The window ID is unavailable in the requested app.")
    }
    self.entry = entry
    self.window = try exactAXWindow(app: app, entry: entry, siblings: entries)
    self.attachments = sheetHandles(window: window, entry: entry, app: app)
    self.sheet = attachments.first { $0.ref == sheetRef }
    if sheetRef != nil && sheet == nil { throw WindowTargetError("stale_sheet", "The sheet reference is no longer attached to this window.") }
  }

  func refreshed() throws -> ExactWindowTarget {
    let fresh = try ExactWindowTarget(app: app, windowID: entry.windowID, sheetRef: sheet?.ref)
    guard CFEqual(window, fresh.window) else { throw WindowTargetError("window_not_found", "The selected Accessibility window changed.") }
    return fresh
  }

  func snapshot(maxElements: Int = 400) -> ResultPayload {
    getAppStateResult(appRef: app.bundleIdentifier ?? entry.ownerName, resolvedApp: app, resolvedEntry: entry,
      backgroundOnly: true, exactWindow: window, sheet: sheet?.element, sheets: attachments.map(\.payload), maxElements: maxElements)
  }
}

func windowsResult(_ app: NSRunningApplication) -> ResultPayload {
  let entries = exactWindowEntries(for: app)
  let windows: [JSONValue] = entries.map { entry in
    .object(["windowId": .number(Double(entry.windowID)), "title": entry.title.map(JSONValue.string) ?? .null,
      "bounds": .object(["x": .number(entry.bounds.minX), "y": .number(entry.bounds.minY),
        "width": .number(entry.bounds.width), "height": .number(entry.bounds.height)])])
  }
  let lines = entries.map { "\($0.windowID) \($0.title ?? "(untitled)")" }
  return ResultPayload(ok: true, toolName: "list_windows",
    app: AppPayload(name: app.localizedName, bundleId: app.bundleIdentifier, pid: Int(app.processIdentifier)),
    snapshot: nil, artifacts: nil, data: ["windows": .array(windows)], warnings: [],
    meta: MetaPayload(observedShape: "text", rawText: lines.isEmpty ? "No windows found." : lines.joined(separator: "\n")), error: nil)
}

func scopedActionName(_ requested: String, advertised: [String]) -> String? {
  if advertised.contains(requested) { return requested }
  let standard = axActionName(for: requested)
  let matches = Set(advertised.filter {
    $0 == standard || displayActionName($0)?.caseInsensitiveCompare(requested) == .orderedSame
  })
  return matches.count == 1 ? matches.first : nil
}

enum WindowClickAttempt: Equatable {
  case unavailableBeforeDispatch
  case dispatched(AXError)
  case selectionUnconfirmed
}

func selectionOutcome(_ status: AXError, verified: () -> Bool) -> WindowClickAttempt {
  if status == .success && !verified() { return .selectionUnconfirmed }
  return .dispatched(status)
}

func selectSheetItem(_ item: AXUIElement, on owner: AXUIElement, attribute: String) -> WindowClickAttempt? {
  guard axIsSettable(owner, attribute) else { return nil }
  let isFlag = attribute == kAXSelectedAttribute as String
  let value: CFTypeRef = isFlag ? kCFBooleanTrue : [item] as CFArray
  let status = AXUIElementSetAttributeValue(owner, attribute as CFString, value)
  return selectionOutcome(status) {
    waitForAsyncResult(timeout: 0.35) {
      if isFlag { return axBool(owner, attribute) == true }
      return axElementArray(owner, attribute).contains { CFEqual($0, item) }
    }
  }
}

func mayUseSheetPointer(_ attempt: WindowClickAttempt, hasSheet: Bool, backgroundOnly: Bool) -> Bool {
  hasSheet && !backgroundOnly && attempt == .unavailableBeforeDispatch
}

func elementPID(_ element: AXUIElement) -> pid_t? {
  var pid: pid_t = 0
  return AXUIElementGetPid(element, &pid) == .success && pid > 0 ? pid : nil
}

func axWithin(_ element: AXUIElement?, _ ancestor: AXUIElement) -> Bool {
  var current = element
  for _ in 0..<20 {
    guard let node = current else { return false }
    if CFEqual(node, ancestor) { return true }
    current = axParent(node)
  }
  return false
}

func sheetHitAnchor(_ path: [AXUIElement], element: AXUIElement) -> AXUIElement {
  // AppKit can hit-test the file's row or its icon when AX supplied the text
  // field as the filename. Only a passive label may widen to that one item.
  let roles = path.map { axString($0, kAXRoleAttribute as String) }
  guard let role = roles.last, role == kAXTextFieldRole as String || role == kAXStaticTextRole as String ||
    role == kAXImageRole as String else { return element }
  for index in path.indices.reversed() {
    if roles[index] == kAXButtonRole as String || roles[index] == kAXRowRole as String || roles[index] == "AXListItem" ||
      (index > 0 && roles[index] == kAXGroupRole as String && roles[index - 1] == kAXListRole as String) {
      return path[index]
    }
  }
  return element
}

func hitsRequestedSheetItem(_ hit: AXUIElement, path: [AXUIElement], element: AXUIElement, anchor: AXUIElement) -> Bool {
  if CFEqual(hit, element) { return true }
  if !CFEqual(anchor, element) { return axWithin(hit, anchor) }
  let role = axString(element, kAXRoleAttribute as String)
  let itemGroup = role == kAXGroupRole as String && path.dropLast().last.flatMap { axString($0, kAXRoleAttribute as String) } == kAXListRole as String
  guard itemGroup || [kAXButtonRole as String, kAXCellRole as String, kAXRowRole as String, "AXListItem"].contains(role) else { return false }
  return axWithin(hit, element)
}

func sheetPointerSurface(_ rows: [[String: Any]], at point: CGPoint, bounds: BoundsPayload,
                         allowedOwners: Set<pid_t>, parentID: CGWindowID) throws -> WindowEntry {
  guard CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height).contains(point) else {
    throw WindowTargetError("unsupported_action", "The element is outside its sheet’s bounds.")
  }
  var frontID: CGWindowID?
  var candidates: [WindowEntry] = []
  for row in rows {
    guard let rect = row[kCGWindowBounds as String] as? [String: Any],
      let frame = CGRect(dictionaryRepresentation: rect as CFDictionary), frame.contains(point) else { continue }
    if let alpha = row[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue == 0 { continue }
    guard let id = row[kCGWindowNumber as String] as? CGWindowID, id > 0,
      let owner = row[kCGWindowOwnerPID as String] as? pid_t, owner > 0 else {
      throw WindowTargetError("unsupported_action", "A window covering the sheet could not be identified.")
    }
    if frontID == nil { frontID = id }
    let entry = WindowEntry(pid: owner, windowID: id, ownerName: "", title: nil, bounds: frame)
    if id != parentID, allowedOwners.contains(owner), matchesWindow(entry, bounds: bounds, title: nil) {
      candidates.append(entry)
    }
  }
  guard candidates.count == 1, let surface = candidates.first, surface.windowID == frontID else {
    throw WindowTargetError("unsupported_action",
      "Could not verify an unobscured sheet surface at the element (matches=\(candidates.count), frontWindow=\(frontID ?? 0)).")
  }
  return surface
}

func focusedSheet(_ target: ExactWindowTarget, sheet: AXUIElement, allowedOwners: Set<pid_t>) -> Bool {
  guard !target.app.isTerminated,
    NSWorkspace.shared.frontmostApplication?.processIdentifier == target.app.processIdentifier else { return false }
  if let frontAX = frontmostPID(), !allowedOwners.contains(frontAX) { return false }
  let app = AXUIElementCreateApplication(target.app.processIdentifier)
  let focusedWindow = axElementValue(app, kAXFocusedWindowAttribute as String)
  if let focusedWindow, !CFEqual(focusedWindow, target.window) && !CFEqual(focusedWindow, sheet) { return false }
  if focusedWindow != nil && target.attachments.count == 1 { return true }
  if axBool(sheet, kAXFocusedAttribute as String) == true { return true }
  guard let focused = axFocusedElement(for: target.app) else { return false }
  if let top = axElementValue(focused, kAXTopLevelUIElementAttribute as String), CFEqual(top, sheet) { return true }
  return axWithin(focused, sheet)
}

func clickVisibleSheetElement(_ target: ExactWindowTarget, index: String, original: AXUIElement) throws {
  // AppKit foreground observations refresh on the main run loop. Never activate,
  // raise or materialize a surface to make an otherwise unsafe click possible.
  guard initializeQuietAppKit() else { throw WindowTargetError("unsupported_action", "Could not start a nonactivating focus observer.") }
  RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.015))
  let current = try target.refreshed()
  guard let sheet = current.sheet, let path = axPathByIndex(root: sheet.element, index: index),
    let element = path.last, CFEqual(element, original), axBool(element, kAXEnabledAttribute as String) != false,
    let itemBounds = axBounds(element), let point = centerPoint(for: itemBounds), isFinitePoint(point),
    let bounds = axBounds(sheet.element), let sheetOwner = elementPID(sheet.element) else {
    throw WindowTargetError("invalid_element", "The sheet element changed or has no verifiable bounds.")
  }
  let anchor = sheetHitAnchor(path, element: element)
  func checkedSurface() throws -> WindowEntry {
    var hit: AXUIElement?
    let hitStatus = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
    guard hitStatus == .success, let hit, hitsRequestedSheetItem(hit, path: path, element: element, anchor: anchor) else {
      throw WindowTargetError("unsupported_action", "The visible item at the click point could not be verified (AX hit-test \(hitStatus.rawValue)).")
    }
    let owners = Set([sheetOwner, target.app.processIdentifier, elementPID(hit), elementPID(element)].compactMap { $0 })
    guard focusedSheet(current, sheet: sheet.element, allowedOwners: owners) else {
      throw WindowTargetError("unsupported_action", "The original document and its attached sheet are not verifiably frontmost.")
    }
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return try sheetPointerSurface(rows, at: point, bounds: bounds, allowedOwners: owners, parentID: target.entry.windowID)
  }
  let receiver = try checkedSurface()
  let number = nextPointerEventNumber()
  guard CGPreflightPostEventAccess(),
    let down = windowPointerEvent(.leftMouseDown, at: point, in: receiver, number: number, pressure: 1),
    let up = windowPointerEvent(.leftMouseUp, at: point, in: receiver, number: number) else {
    throw WindowTargetError("unsupported_action", "The sheet-addressed click could not be prepared.")
  }
  let finalReceiver = try checkedSurface()
  guard finalReceiver.windowID == receiver.windowID, finalReceiver.pid == receiver.pid, finalReceiver.bounds == receiver.bounds else {
    throw WindowTargetError("stale_sheet", "The sheet surface changed before the click.")
  }
  down.postToPid(receiver.pid)
  up.postToPid(receiver.pid)
}

func clickWindowElement(_ path: [AXUIElement], inSheet: Bool) throws -> WindowClickAttempt {
  guard let element = path.last else { throw WindowTargetError("invalid_element", "The selected element was not found.") }
  if inSheet {
    // A filename is commonly static text inside a cell inside a selectable row.
    // Only consider ancestors traversed from this particular sheet.
    let roles = path.map { axString($0, kAXRoleAttribute as String) }
    if let index = roles.lastIndex(of: kAXButtonRole as String), let action = primaryAXAction(for: path[index]) {
      return .dispatched(AXUIElementPerformAction(path[index], action as CFString))
    }
    // Table cells may also claim to be selectable. Prefer the row that represents the file.
    var isListItem = false
    for role in [kAXRowRole as String, "AXListItem", kAXGroupRole as String, kAXCellRole as String] {
      guard let index = roles.indices.last(where: {
        roles[$0] == role && (role != kAXGroupRole as String || ($0 > 0 && roles[$0 - 1] == kAXListRole as String))
      }) else { continue }
      isListItem = true
      let item = path[index]
      if let attempt = selectSheetItem(item, on: item, attribute: kAXSelectedAttribute as String) { return attempt }
      if role == kAXRowRole as String, let container = roles[..<index].lastIndex(where: { $0 == kAXTableRole as String || $0 == kAXOutlineRole as String }),
        let attempt = selectSheetItem(item, on: path[container], attribute: kAXSelectedRowsAttribute as String) { return attempt }
      if index > 0, let attempt = selectSheetItem(item, on: path[index - 1], attribute: kAXSelectedChildrenAttribute as String) { return attempt }
    }
    if isListItem {
      return .unavailableBeforeDispatch
    }
  }
  guard let action = primaryAXAction(for: element) else {
    return .unavailableBeforeDispatch
  }
  return .dispatched(AXUIElementPerformAction(element, action as CFString))
}

func windowActionFailure(_ status: AXError) -> WindowTargetError? {
  if status == .success { return nil }
  // An AppKit Open panel can deliver the selected file to its document even
  // when its advertised AXOpen returns attributeUnsupported.
  return WindowTargetError("accessibility_error",
    "The app did not acknowledge the dispatched operation (Accessibility error \(status.rawValue)). It may already have taken effect. Inspect the original document using get_app_state with its window_id and check any application receipt before acting again.")
}

struct SheetScrollPlan {
  let area: AXUIElement
  let bar: AXUIElement
  let before: Double
  let next: Double
}

// In an AppKit column browser each column can be narrower than the viewport.
// Together their frames describe the horizontal extent of the scroll document.
func sheetScrollPosition(area: BoundsPayload, sheet: BoundsPayload, contents: [BoundsPayload],
                         before: Double, range: ClosedRange<Double>, axis: ScrollDirection, pages: Int) -> Double? {
  func span(_ bounds: BoundsPayload) -> ClosedRange<Double>? {
    let origin = axis.vertical ? bounds.y : bounds.x
    let extent = axis.extent(bounds)
    guard origin.isFinite, extent > 0, (origin + extent).isFinite else { return nil }
    return origin...(origin + extent)
  }
  guard let frame = span(area), let clip = span(sheet) else { return nil }
  let viewport = min(frame.upperBound, clip.upperBound) - max(frame.lowerBound, clip.lowerBound)
  let spans = contents.compactMap(span)
  guard let start = spans.map(\.lowerBound).min(), let end = spans.map(\.upperBound).max() else { return nil }
  return nextScrollValue(current: before, range: range, viewport: viewport, document: end - start, direction: axis, pages: pages)
}

func sheetScrollPlan(path: [AXUIElement], sheet: AXUIElement, axis: ScrollDirection, pages: Int) throws -> SheetScrollPlan {
  guard let sheetBounds = axBounds(sheet) else { throw WindowTargetError("unsupported_action", "The sheet has no readable bounds.") }
  var boundary: SheetScrollPlan?
  for area in path.reversed() where isScrollableRole(axString(area, kAXRoleAttribute as String)) {
    guard let bar = scrollBar(for: area, direction: axis), axString(bar, kAXRoleAttribute as String) == kAXScrollBarRole as String,
      axIsSettable(bar, kAXValueAttribute as String), axBool(bar, kAXEnabledAttribute as String) != false,
      let before = axNumber(bar, kAXValueAttribute as String), let frame = axBounds(area) else { continue }
    let orientation = axis.vertical ? kAXVerticalOrientationValue as String : kAXHorizontalOrientationValue as String
    if let actual = axString(bar, kAXOrientationAttribute as String), actual != orientation { continue }
    let minimum = axNumber(bar, kAXMinValueAttribute as String) ?? 0
    let maximum = axNumber(bar, kAXMaxValueAttribute as String) ?? 1
    guard maximum > minimum, (minimum...maximum).contains(before) else { continue }
    if before == (axis.increases ? maximum : minimum) {
      if boundary == nil { boundary = SheetScrollPlan(area: area, bar: bar, before: before, next: before) }
      continue
    }
    let declared = axElementArray(area, kAXContentsAttribute as String)
    let children = axChildren(area)
    // Bound geometry reads for providers that put every file directly under the scroll area.
    var measured = Set<AXUIElement>()
    var contents: [BoundsPayload] = []
    for nodes in [declared, children] {
      for node in nodes.prefix(32) + nodes.suffix(32) where measured.insert(node).inserted && !CFEqual(node, bar) {
        if let bounds = axBounds(node) { contents.append(bounds) }
      }
    }
    if let next = sheetScrollPosition(area: frame, sheet: sheetBounds, contents: contents,
      before: before, range: minimum...maximum, axis: axis, pages: pages), next != before {
      return SheetScrollPlan(area: area, bar: bar, before: before, next: next)
    }
  }
  if let boundary { return boundary }
  throw WindowTargetError("unsupported_action", "No ancestor in this sheet exposes a writable scrollbar and measurable content in the requested direction.")
}

func checkedSheetScrollPlan(_ target: ExactWindowTarget, path: [AXUIElement], params: [String: JSONValue]) throws -> SheetScrollPlan {
  guard let sheet = target.sheet else { throw WindowTargetError("unsupported_action", "Window-scoped scrolling requires an attached sheet_ref.") }
  guard case .string(let direction)? = params["direction"], let axis = ScrollDirection(rawValue: direction.lowercased()) else {
    throw WindowTargetError("unsupported_action", "Provide a scroll direction of up, down, left, or right.")
  }
  var pages = 1
  if let input = params["pages"] {
    guard case .number(let number) = input, let count = Int(exactly: number), count > 0 else {
      throw WindowTargetError("unsupported_action", "pages must be a positive integer.")
    }
    pages = count
  }
  let plan = try sheetScrollPlan(path: path, sheet: sheet.element, axis: axis, pages: pages)
  let fresh = try target.refreshed()
  guard let liveSheet = fresh.sheet, let root = path.first, CFEqual(liveSheet.element, root),
    zip(path, path.dropFirst()).allSatisfy({ parent, child in
      axParent(child).map { CFEqual($0, parent) } == true || axChildren(parent).contains { CFEqual($0, child) }
    }), let liveBar = scrollBar(for: plan.area, direction: axis), CFEqual(liveBar, plan.bar),
    axWithin(liveBar, plan.area) || axChildren(plan.area).contains(where: { CFEqual($0, liveBar) }),
    axIsSettable(liveBar, kAXValueAttribute as String), axNumber(liveBar, kAXValueAttribute as String) == plan.before else {
    throw WindowTargetError("invalid_element", "The sheet’s item, scrollbar, or scroll position changed before scrolling.")
  }
  return plan
}

func applyWindowAction(_ request: Request, target: ExactWindowTarget, backgroundOnly: Bool) throws -> ResultPayload {
  let tool = request.method
  guard target.sheet != nil || target.attachments.isEmpty else {
    throw WindowTargetError("modal_blocked", "An attached sheet is open. Inspect its sheet_ref before acting.")
  }
  guard case .string(let index)? = request.params["element_index"] else {
    throw WindowTargetError("unsupported_action", "This window-scoped operation requires an Accessibility element index or ID.")
  }
  guard let originalPath = axPathByIndex(root: target.root, index: index), let original = originalPath.last else {
    throw WindowTargetError("invalid_element", "The element is missing, ambiguous, or disabled in the selected window or sheet.")
  }
  // Resolve from one root, then verify its identity and modal state again before any input.
  let fresh = try target.refreshed()
  guard fresh.sheet != nil || fresh.attachments.isEmpty else {
    throw WindowTargetError("modal_blocked", "A sheet opened while resolving the selected element. Refresh the window state.")
  }

  // The scroll planner revalidates every edge from the live sheet to this
  // exact item, plus its scrollbar identity and value, immediately before use.
  let resolvedPath = tool == "scroll" && fresh.sheet != nil ? originalPath : axPathByIndex(root: fresh.root, index: index)
  guard let path = resolvedPath, let root = path.first, CFEqual(root, fresh.root), let element = path.last,
    CFEqual(original, element), axBool(element, kAXEnabledAttribute as String) != false else {
    throw WindowTargetError("invalid_element", "The selected element changed, moved, or was disabled. Refresh the selected window.")
  }

  let previous = backgroundOnly ? nil : frontmostPID().flatMap(NSRunningApplication.init(processIdentifier:))
  var restore = true
  var attempted = false
  var usedSheetPointer = false
  var scrollPlan: SheetScrollPlan?
  defer {
    if attempted, restore, let previous, previous.processIdentifier != target.app.processIdentifier,
      frontmostPID() == target.app.processIdentifier { _ = activateForInput(previous) }
  }
  let status: AXError
  switch tool {
  case "scroll":
    let plan = try checkedSheetScrollPlan(fresh, path: path, params: request.params)
    scrollPlan = plan
    status = plan.before == plan.next ? .success : AXUIElementSetAttributeValue(plan.bar, kAXValueAttribute as CFString, NSNumber(value: plan.next))
  case "click":
    if case .number(let count)? = request.params["click_count"], count != 1 { throw WindowTargetError("unsupported_action", "Window-scoped clicks support a single left click.") }
    if case .string(let button)? = request.params["mouse_button"], button != "left" { throw WindowTargetError("unsupported_action", "Window-scoped clicks support a single left click.") }
    let direct = try clickWindowElement(path, inSheet: target.sheet != nil)
    switch direct {
    case .dispatched(let result):
      status = result
    case .selectionUnconfirmed:
      attempted = true
      throw WindowTargetError("accessibility_error", "The app accepted the selection but did not confirm the item as selected. Inspect the original sheet and document before acting again.")
    case .unavailableBeforeDispatch:
      guard mayUseSheetPointer(direct, hasSheet: target.sheet != nil, backgroundOnly: backgroundOnly) else {
        throw WindowTargetError("unsupported_action", "The element has no available window-scoped Accessibility click.")
      }
      try clickVisibleSheetElement(fresh, index: index, original: element)
      usedSheetPointer = true
      status = .success
    }
  case "set_value":
    guard case .string(let value)? = request.params["value"], axIsSettable(element, kAXValueAttribute as String) else {
      throw WindowTargetError(backgroundOnly ? "requires_foreground" : "unsupported_action", "A writable Accessibility value is required.")
    }
    if backgroundOnly {
      var owner: pid_t = 0
      guard AXUIElementGetPid(element, &owner) == .success, owner == target.app.processIdentifier else {
        throw WindowTargetError("requires_foreground", "A background write requires an element owned by the selected app.")
      }
      if let refusal = backgroundTargetRefusal(target.app) { return refusal }
    }
    status = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString)
  case "perform_secondary_action":
    guard case .string(let name)? = request.params["action"], let action = scopedActionName(name, advertised: axActions(element)) else {
      throw WindowTargetError("unsupported_action", "The element does not uniquely advertise the requested Accessibility action.")
    }
    restore = action != kAXRaiseAction as String
    status = AXUIElementPerformAction(element, action as CFString)
  default: throw WindowTargetError("unsupported_action", "This operation cannot verify a window-specific recipient.")
  }
  attempted = scrollPlan.map { $0.before != $0.next } ?? true
  if let failure = windowActionFailure(status) { throw failure }
  var scrollData: [String: JSONValue] = [:]
  if let plan = scrollPlan {
    if plan.next != plan.before && !waitForAsyncResult(timeout: 0.5, pollInterval: 0.025, isFinished: {
      guard let after = axNumber(plan.bar, kAXValueAttribute as String) else { return false }
      return plan.next > plan.before ? after > plan.before : after < plan.before
    }) {
      throw WindowTargetError("accessibility_error", "The sheet’s scrollbar accepted the write but did not confirm movement. Inspect the same sheet before acting again.")
    }
    scrollData = ["scrollMethod": .string("accessibility_value"), "scrollMovement": .string(plan.before == plan.next ? "at_boundary" : "verified")]
  }
  RunLoop.current.run(until: Date(timeIntervalSinceNow: Double(actionSettleDelayMicros) / 1_000_000))
  do {
    var result = try target.refreshed().snapshot()
    if !scrollData.isEmpty { result.data = scrollData }
    if usedSheetPointer { result.data = ["clickDelivery": .string("sheet_window_pointer")] }
    result.toolName = tool
    return result
  } catch let error as WindowTargetError {
    // Closing a panel/window can be the requested effect. Never retry an applied action.
    return ResultPayload(ok: true, toolName: tool, app: AppPayload(name: target.app.localizedName, bundleId: target.app.bundleIdentifier,
      pid: Int(target.app.processIdentifier)), snapshot: nil, artifacts: nil,
      data: scrollData.merging(["windowId": .number(Double(target.entry.windowID)), "sheetClosed": .bool(error.code == "stale_sheet"),
        "windowUnavailable": .bool(error.code == "window_not_found")]) { _, value in value }, warnings: [error.message],
      meta: MetaPayload(observedShape: "text", rawText: "The Accessibility action was applied. Refresh the selected window."), error: nil)
  }
}

func windowRequestResult(_ request: Request, maxElements: Int = 400) -> ResultPayload? {
  let p = request.params
  guard request.method == "list_windows" || p["window_id"] != nil || p["sheet_ref"] != nil else { return nil }
  do {
    var backgroundOnly = false
    if let input = p["background_only"] {
      guard case .bool(let flag) = input else { throw WindowTargetError("unsupported_action", "background_only must be a Boolean.") }
      backgroundOnly = flag
    }
    if backgroundOnly && !["list_windows", "get_app_state", "set_value"].contains(request.method) {
      return backgroundOnlyRefusal(request.method, "\(request.method) requires foreground access. No input was sent.")
    }
    guard case .string(let ref)? = p["app"] else { throw WindowTargetError("app_not_found", "The app reference is required.") }
    if request.method == "list_windows" { return windowsResult(try exactApp(ref)) }
    guard case .number(let raw)? = p["window_id"], let id = CGWindowID(exactly: raw), id != 0 else {
      throw WindowTargetError("window_not_found", "Supply a positive 32-bit window_id from list_windows.")
    }
    var sheetRef: String?
    if let input = p["sheet_ref"] {
      guard case .string(let string) = input, !string.isEmpty else { throw WindowTargetError("stale_sheet", "A nonempty sheet reference is required.") }
      sheetRef = string
    }
    if request.method == "scroll" && sheetRef == nil {
      throw WindowTargetError("unsupported_action", "Window-scoped scrolling requires an attached sheet_ref.")
    }
    let target = try ExactWindowTarget(app: exactApp(ref), windowID: id, sheetRef: sheetRef)
    switch request.method {
    case "get_app_state": return target.snapshot(maxElements: maxElements)
    case "click", "perform_secondary_action", "set_value", "scroll": return try applyWindowAction(request, target: target, backgroundOnly: backgroundOnly)
    default: throw WindowTargetError("unsupported_action", "This operation cannot verify a window-specific recipient.")
    }
  } catch let error as WindowTargetError {
    return makeErrorResult(toolName: request.method, code: error.code, message: error.message)
  } catch {
    return makeErrorResult(toolName: request.method, code: "internal_error", message: "Could not resolve the window target.")
  }
}

func handleRequestLine(_ line: String) {
  if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }

  do {
    let request = try decoder.decode(Request.self, from: Data(line.utf8))
    if request.params["app"] != nil && request.method != "list_windows" {
      OverlayCursorController.observationAnimation.cancel()
    }
    var maxElements = 400
    if let limit = request.params["max_elements"] {
      guard request.method == "get_app_state", case .number(let raw) = limit,
        let count = Int(exactly: raw), (1...400).contains(count) else {
        let result = makeErrorResult(toolName: request.method, code: "unsupported_action",
          message: "max_elements is an integer from 1 through 400 on get_app_state.")
        writeResponse(Response(id: request.id, ok: true, result: result, error: nil))
        return
      }
      maxElements = count
    }
    if let result = windowRequestResult(request, maxElements: maxElements) ?? backgroundOnlyResult(request, maxElements: maxElements) {
      writeResponse(Response(id: request.id, ok: true, result: result, error: nil))
      return
    }
    let focus = focusBeforeRequest(request)
    let result: ResultPayload

    switch request.method {
    case "check_permissions":
      result = checkPermissionsResult()
    case "list_apps":
      result = listAppsResult()
    case "get_app_state":
      guard case .string(let appRef)? = request.params["app"] else {
        result = makeErrorResult(toolName: "get_app_state", code: "internal_error", message: "Missing app parameter")
        writeResponse(Response(id: request.id, ok: result.ok, result: result, error: nil))
        return
      }
      result = getAppStateResult(appRef: appRef, maxElements: maxElements)
    case "click":
      result = clickResult(params: request.params)
    case "drag":
      result = dragResult(params: request.params)
    case "type_text":
      result = typeTextResult(params: request.params)
    case "press_key":
      result = pressKeyResult(params: request.params)
    case "perform_secondary_action":
      result = performSecondaryActionResult(params: request.params)
    case "set_value":
      result = setValueResult(params: request.params)
    case "scroll":
      result = scrollResult(params: request.params)
    default:
      result = makeErrorResult(toolName: request.method, code: "unsupported_action", message: "Unsupported helper method: \(request.method)")
    }

    if let focus, frontmostPID() == focus.target {
      _ = activateForInput(focus.previous)
    }
    writeResponse(Response(id: request.id, ok: true, result: result, error: nil))
  } catch {
    writeResponse(Response(id: "unknown", ok: false, result: nil, error: String(describing: error)))
  }
}

// Keep AppKit's run loop alive between requests so the overlay can fade while stdin is idle.
// Waiting for each handler also prevents two requests from nesting during an animation.
DispatchQueue.global(qos: .userInitiated).async {
  while let line = readLine() {
    DispatchQueue.main.sync { handleRequestLine(line) }
  }
  DispatchQueue.main.async { CFRunLoopStop(CFRunLoopGetMain()) }
}
RunLoop.main.add(Port(), forMode: .default)
CFRunLoopRun()
