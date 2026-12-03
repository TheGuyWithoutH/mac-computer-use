import AppKit

let stripeBits = 24
let windowWidth = 480
let documentHeight = 300

func abortBench(_ error: String) -> Never {
  FileHandle.standardError.write(Data((error + "\n").utf8))
  exit(1)
}

func pixelKind(_ color: NSColor?) -> Character {
  guard let c = color?.usingColorSpace(.sRGB), c.alphaComponent > 0.8 else { return "-" }
  let (r,g,b) = (c.redComponent, c.greenComponent, c.blueComponent)
  if r > 0.65 && g > 0.65 && b < 0.35 { return "Y" }
  if r - g > 0.35 && r - b > 0.35 { return "1" }
  if g - r > 0.35 && b - r > 0.35 && abs(b - g) < 0.30 { return "0" }
  return "-"
}

// This mode only reads the supplied bytes. It never creates an application or window.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--verify-png" {
  let raw = FileHandle.standardInput.readDataToEndOfFile()
  guard raw.starts(with: [137,80,78,71,13,10,26,10]), let rep = NSBitmapImageRep(data: raw),
        let expected = UInt32(CommandLine.arguments[2], radix: 16) else { abortBench("Invalid input PNG or token") }
  let w = rep.pixelsWide, h = rep.pixelsHigh
  guard w >= 260 && h >= 180 && w <= 4096 && h <= 4096,
        (1.25...1.70).contains(Double(w) / Double(h)) else {
    abortBench("Unexpected window image dimensions \(w)x\(h)")
  }
  // Yellow sentinels delimit the stripe independently of Retina scale and window shadows.
  for percent in stride(from: 35, through: 65, by: 5) {
    let y = h * percent / 100
    let row = (0..<w).map { pixelKind(rep.colorAt(x: $0, y: y)) }
    guard let left = row.firstIndex(of: "Y"), let right = row.lastIndex(of: "Y"),
          (0.70...0.91).contains(Double(right - left + 1) / Double(w)) else { continue }
    let cell = Double(right - left + 1) / Double(stripeBits + 2)
    var actual: UInt32 = 0
    var valid = true
    for i in 0..<stripeBits {
      let bit = row[left + Int((Double(i) + 1.5) * cell)]
      if bit != "1" && bit != "0" { valid = false; break }
      actual = (actual << 1) | (bit == "1" ? 1 : 0)
    }
    if valid && actual == expected {
      print("{\"width\":\(w),\"height\":\(h)}")
      exit(0)
    }
  }
  abortBench("Image lacks the current fixture barcode")
}

final class StripeView: NSView {
  var token: UInt32 = 0
  override func draw(_ dirtyRect: NSRect) {
    NSColor(srgbRed: 0.23, green: 0.24, blue: 0.26, alpha: 1).setFill()
    bounds.fill()
    let cell: CGFloat = 15
    let left = (bounds.width - CGFloat(stripeBits + 2) * cell) / 2
    for i in 0..<(stripeBits + 2) {
      let color: NSColor
      if i == 0 || i == stripeBits + 1 {
        color = NSColor(srgbRed: 1, green: 0.90, blue: 0, alpha: 1)
      } else if (token >> (stripeBits - i)) & 1 == 1 {
        color = NSColor(srgbRed: 0.93, green: 0.12, blue: 0.10, alpha: 1)
      } else {
        color = NSColor(srgbRed: 0.08, green: 0.80, blue: 0.79, alpha: 1)
      }
      color.setFill()
      NSRect(x: left + CGFloat(i) * cell, y: bounds.midY - 52, width: cell, height: 104).fill()
    }
  }
}

func monotonicNS() -> UInt64 {
  var clock = timespec()
  clock_gettime(CLOCK_MONOTONIC, &clock)
  return UInt64(clock.tv_sec) * 1_000_000_000 + UInt64(clock.tv_nsec)
}

let tickPeriodNS: UInt64 = 10_000_000

struct SampleCommand: Decodable {
  let token: String
  let workload: String
  let rows: Int
}

struct HeartbeatQuery: Decodable {
  let id: String
  let token: String
  let start: UInt64
  let end: UInt64
}

// Covers the complete tool interval, including gaps straddling either edge.
func heartbeat(_ ticks: [UInt64], start: UInt64, end: UInt64) -> [String: Any]? {
  guard end > start, let first = ticks.first, first <= start,
        let last = ticks.last, last >= end else { return nil }
  var count = 0
  var longestGap: UInt64 = 0
  var longestStall: UInt64 = 0
  for (previous, next) in zip(ticks, ticks.dropFirst()) {
    guard previous < end && next > start else { continue }
    if next <= end { count += 1 }
    longestGap = max(longestGap, next - previous)
    let lateStart = max(start, previous + tickPeriodNS)
    let lateEnd = min(next, end)
    if lateEnd > lateStart { longestStall = max(longestStall, lateEnd - lateStart) }
  }
  return ["tickCount": count, "timerPeriodMs": Double(tickPeriodNS) / 1e6,
          "longestGapMs": Double(longestGap) / 1e6, "longestStallMs": Double(longestStall) / 1e6,
          "intervalMs": Double(end - start) / 1e6]
}

if CommandLine.arguments == [CommandLine.arguments[0], "--heartbeat-self-test"] {
  let ms: UInt64 = 1_000_000
  let ticks = [0, 10, 20, 120, 130].map { UInt64($0) * ms }
  guard let partial = heartbeat(ticks, start: 15 * ms, end: 80 * ms),
        partial["longestStallMs"] as? Double == 50, partial["longestGapMs"] as? Double == 100,
        partial["tickCount"] as? Int == 1,
        heartbeat(ticks, start: ms, end: 150 * ms) == nil else { abortBench("Heartbeat interval check failed") }
  print("Heartbeat intervals passed")
  exit(0)
}

final class FixtureDelegate: NSObject, NSApplicationDelegate, NSTableViewDataSource {
  let dir: URL
  var window: NSWindow!
  var ticker: Timer?
  var pulse: Timer?
  var current = ""
  var modelRows = 0
  var ticks: [UInt64] = []
  var answered = ""
  let button = NSButton(title: "Benchmark control", target: nil, action: nil)
  let stripe = StripeView(frame: CGRect(x: 0, y: 0, width: windowWidth, height: documentHeight))
  let table = NSTableView()
  let scroll = NSScrollView(frame: NSRect(x: 15, y: 5, width: 450, height: 90))
  init(_ dir: URL) { self.dir = dir }

  func applicationDidFinishLaunching(_ notification: Notification) {
    window = NSWindow(contentRect: stripe.bounds, styleMask: [.titled, .closable],
                      backing: .buffered, defer: false)
    window.title = "Mac Use benchmark"
    window.contentView = stripe
    button.frame = CGRect(x: 20, y: 240, width: 220, height: 32)
    stripe.addSubview(button)
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
    column.width = 420
    column.title = "Benchmark row"
    table.frame = scroll.bounds
    table.addTableColumn(column)
    table.dataSource = self
    table.headerView = nil
    table.rowHeight = 18
    scroll.hasVerticalScroller = true
    scroll.documentView = table
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    pulse = Timer(timeInterval: Double(tickPeriodNS) / 1e9, repeats: true) { [self] _ in
      // Stop collecting if the driver vanishes. A missing bracket invalidates the sample.
      if ticks.count < 65_536 { ticks.append(monotonicNS()) }
    }
    RunLoop.main.add(pulse!, forMode: .common)
    ticker = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [self] _ in refresh() }
    try! Data("ready".utf8).write(to: dir.appendingPathComponent("ready"), options: .atomic)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { modelRows }

  func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
    return String(format: "BenchRow-%@-%05d", current, row)
  }

  func read<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
    guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  func report(_ name: String, _ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object)
    try! data.write(to: dir.appendingPathComponent(name), options: .atomic)
  }

  func refresh() {
    if FileManager.default.fileExists(atPath: dir.appendingPathComponent("stop").path) {
      NSApp.terminate(nil)
      return
    }
    if let query = read("heartbeat-request", HeartbeatQuery.self), query.token == current,
       query.id != answered, let stats = heartbeat(ticks, start: query.start, end: query.end) {
      answered = query.id
      report("heartbeat", ["id": query.id, "stats": stats])
    }
    guard let cmd = read("request", SampleCommand.self), cmd.token != current, cmd.token.count == 6,
          let nonce = UInt32(cmd.token, radix: 16), ["ordinary", "large-table"].contains(cmd.workload),
          (0...50_000).contains(cmd.rows) else { return }
    current = cmd.token
    ticks = [monotonicNS()]
    button.setAccessibilityLabel("BenchAX-" + cmd.token)
    button.setAccessibilityTitle("BenchAX-" + cmd.token)
    stripe.token = nonce
    stripe.needsDisplay = true
    modelRows = cmd.workload == "large-table" ? cmd.rows : 0
    if modelRows > 0 {
      if scroll.superview == nil { stripe.addSubview(scroll) }
      table.setAccessibilityLabel("BenchTable-" + cmd.token)
      table.setAccessibilityIdentifier("BenchTable-" + cmd.token)
      table.reloadData()
      table.scrollRowToVisible(0)
    } else {
      scroll.removeFromSuperview()
    }
    window.displayIfNeeded()
    CATransaction.flush()
    // Fixture updates, table layout and presentation stabilize outside the timer.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [self] in
      guard current == cmd.token else { return }
      let frame = table.visibleRect
      let range = modelRows > 0 ? table.rows(in: frame) : NSRange(location: 0, length: 0)
      let visible = (range.location..<(range.location + range.length)).filter {
        let rect = table.rect(ofRow: $0)
        return rect.minY >= frame.minY && rect.maxY <= frame.maxY
      }
      report("ack", ["token": cmd.token, "workload": cmd.workload, "rows": modelRows > 0 ? table.numberOfRows : 0,
                     "visible": visible])
    }
  }
}
guard CommandLine.arguments.count == 3, let ownerPID = Int32(CommandLine.arguments[2]), ownerPID > 1 else {
  abortBench("Expected a disposable fixture state directory and driver PID")
}
// Desktop monitoring can block the main run loop. This fixture can still exit
// when its owning benchmark process disappears or requests teardown.
let stopPath = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("stop").path
let guardQueue = DispatchQueue(label: "benchmark.fixture.teardown")
let watchdog = DispatchSource.makeTimerSource(queue: guardQueue)
var stopSeen = false
watchdog.schedule(deadline: .now() + 2, repeating: 2)
watchdog.setEventHandler {
  if kill(ownerPID, 0) != 0 && errno == ESRCH { _exit(0) }
  let stopping = FileManager.default.fileExists(atPath: stopPath)
  if stopping && stopSeen { _exit(0) }
  stopSeen = stopping
}
watchdog.resume()
let delegate = FixtureDelegate(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
let app = NSApplication.shared
app.delegate = delegate
_ = app.setActivationPolicy(.regular)
app.run()
