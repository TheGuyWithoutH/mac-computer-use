import Foundation
import ScreenCaptureKit
import AppKit
import VideoToolbox

if Array(CommandLine.arguments.dropFirst()) == ["--check-permission"] {
  print(CGPreflightScreenCaptureAccess() ? "granted" : "missing")
  exit(0)
}

struct CaptureRequest {
  let pid: pid_t
  let windowID: CGWindowID?
  let title: String?
  let verifiedSize: CGSize?
  let backgroundOnly: Bool
}

func parseArguments() -> CaptureRequest? {
  var pid: pid_t?
  var windowID: CGWindowID?
  var title: String?
  var verifiedSize: CGSize?
  var backgroundOnly = false

  var index = 1
  while index < CommandLine.arguments.count {
    let argument = CommandLine.arguments[index]
    switch argument {
    case "--pid":
      index += 1
      guard index < CommandLine.arguments.count, let value = Int32(CommandLine.arguments[index]) else {
        return nil
      }
      pid = value
    case "--window-id":
      index += 1
      guard index < CommandLine.arguments.count, let value = UInt32(CommandLine.arguments[index]) else {
        return nil
      }
      windowID = value
    case "--title":
      index += 1
      guard index < CommandLine.arguments.count else {
        return nil
      }
      title = CommandLine.arguments[index]
    case "--background-only":
      backgroundOnly = true
    case "--verify-size":
      guard index + 2 < CommandLine.arguments.count,
        let width = Double(CommandLine.arguments[index + 1]), let height = Double(CommandLine.arguments[index + 2]),
        width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
      verifiedSize = CGSize(width: width, height: height)
      index += 2
    default:
      return nil
    }
    index += 1
  }

  guard let pid else {
    return nil
  }

  return CaptureRequest(pid: pid, windowID: windowID, title: title, verifiedSize: verifiedSize, backgroundOnly: backgroundOnly)
}

func pngData(from image: CGImage) -> Data? {
  let bitmapRep = NSBitmapImageRep(cgImage: image)
  return bitmapRep.representation(using: .png, properties: [:])
}

func chooseWindow(in content: SCShareableContent, request: CaptureRequest) -> SCWindow? {
  if let windowID = request.windowID {
    return content.windows.first { $0.windowID == windowID && $0.owningApplication?.processID == request.pid }
  }

  let candidates = content.windows.filter { window in
    guard window.owningApplication?.processID == request.pid else {
      return false
    }
    if let title = request.title, let windowTitle = window.title {
      return windowTitle == title
    }
    return true
  }

  return candidates.max {
    let leftArea = $0.frame.width * $0.frame.height
    let rightArea = $1.frame.width * $1.frame.height
    if leftArea == rightArea {
      return $0.windowID < $1.windowID
    }
    return leftArea < rightArea
  }
}

func matchesSize(_ size: CGSize, _ expected: CGSize) -> Bool {
  abs(size.width - expected.width) <= 1 && abs(size.height - expected.height) <= 1
}

func frameMatchesFullWindow(_ metadata: [SCStreamFrameInfo: Any], bufferSize: CGSize, expected: CGSize) -> Bool {
  // A buffer with the requested dimensions can still contain a padded thumbnail.
  guard let status = metadata[.status] as? Int, status == SCFrameStatus.complete.rawValue,
    let scale = metadata[.contentScale] as? Double, scale > 0, scale <= 1.001,
    let rectInfo = metadata[.contentRect] as? [String: Any],
    let rect = CGRect(dictionaryRepresentation: rectInfo as CFDictionary) else { return false }
  return abs(rect.minX) <= 1 && abs(rect.minY) <= 1 &&
    matchesSize(rect.size, expected) && matchesSize(bufferSize, expected)
}

func fullSizeImage(_ sample: CMSampleBuffer, expected: CGSize) -> CGImage? {
  guard let metadata = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
    as? [[SCStreamFrameInfo: Any]])?.first, let buffer = sample.imageBuffer,
    frameMatchesFullWindow(metadata,
      bufferSize: CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)), expected: expected)
  else { return nil }
  var image: CGImage?
  guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr else { return nil }
  return image
}

func sensibleSize(_ size: CGSize) -> Bool {
  size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0 &&
    size.width <= 32768 && size.height <= 32768 && size.width * size.height <= 64 * 1024 * 1024
}

func captureWindow(_ window: SCWindow, verifying expectedSize: CGSize?, timeoutSeconds: TimeInterval = 2) throws -> CGImage {
  let semaphore = DispatchSemaphore(value: 0)
  let filter = SCContentFilter(desktopIndependentWindow: window)
  let config = SCStreamConfiguration()
  // Tool coordinates are measured on this PNG. Emit one pixel per window point,
  // even on Retina, so the window origin is the only offset needed for events.
  config.ignoreShadowsSingleWindow = true
  config.ignoreGlobalClipSingleWindow = true
  if let expectedSize, !matchesSize(filter.contentRect.size, expectedSize) { throw CaptureFailure.image }
  let size = expectedSize ?? window.frame.size
  guard sensibleSize(size) else { throw CaptureFailure.image }
  config.scalesToFit = expectedSize == nil
  config.width = max(Int(size.width.rounded(.up)), 1)
  config.height = max(Int(size.height.rounded(.up)), 1)
  config.showsCursor = false

  var image: CGImage?
  if let expectedSize {
    config.captureResolution = .nominal
    SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: config) { sample, _ in
      image = sample.flatMap { fullSizeImage($0, expected: expectedSize) }
      semaphore.signal()
    }
  } else {
    SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { capturedImage, _ in
      image = capturedImage
      semaphore.signal()
    }
  }

  guard semaphore.wait(timeout: .now() + timeoutSeconds) == .success else { throw CaptureFailure.imageTimeout }
  guard let image else { throw CaptureFailure.image }
  return image
}

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}

struct CaptureTicket: Decodable {
  let id: UUID
  let pid: Int32
  let windowID: UInt32
  let bounds: [Double]
  let verifiedSize: [Double]?
  let backgroundOnly: Bool

  func matchesCurrentWindow() -> Bool {
    guard pid > 0, windowID > 0, bounds.count == 4, bounds.allSatisfy(\.isFinite),
      let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]],
      let row = rows.first, row[kCGWindowOwnerPID as String] as? Int32 == pid,
      row[kCGWindowNumber as String] as? UInt32 == windowID,
      let info = row[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: info),
      sensibleSize(rect.size) else { return false }
    return zip(bounds, [rect.origin.x, rect.origin.y, rect.width, rect.height]).allSatisfy { abs($0 - $1) <= 1 }
  }

  func capture() -> Data? {
    guard !backgroundOnly || CGPreflightScreenCaptureAccess(), matchesCurrentWindow() else { return nil }
    var fullSize: CGSize?
    if let verifiedSize {
      guard verifiedSize.count == 2 else { return nil }
      fullSize = CGSize(width: verifiedSize[0], height: verifiedSize[1])
    }
    let request = CaptureRequest(pid: pid, windowID: windowID, title: nil, verifiedSize: fullSize, backgroundOnly: backgroundOnly)
    let expected = fullSize ?? CGSize(width: bounds[2], height: bounds[3])
    guard sensibleSize(expected), let data = try? capturePNG(request, expectedOutput: expected),
      matchesCurrentWindow(), data.count <= 128 * 1024 * 1024 else { return nil }
    return data
  }
}

enum CaptureFailure: String, Error {
  case window = "screen capture window lookup failed"
  case image = "screen capture image capture failed"
  case listTimeout = "screen capture window lookup failed (ScreenCaptureKit timed out listing windows)"
  case imageTimeout = "screen capture image capture failed (ScreenCaptureKit timed out capturing the window)"
  case listUnavailable = "screen capture window lookup failed (ScreenCaptureKit returned no window list)"
}

func capturePNG(_ request: CaptureRequest, expectedOutput: CGSize? = nil) throws -> Data {
  // Each request obtains a new window list, content filter, raster, and PNG.
  let ready = DispatchSemaphore(value: 0)
  var list: SCShareableContent?
  SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { fresh, _ in
    list = fresh
    ready.signal()
  }
  guard ready.wait(timeout: .now() + 2) == .success else { throw CaptureFailure.listTimeout }
  guard let list else { throw CaptureFailure.listUnavailable }
  guard let window = chooseWindow(in: list, request: request) else { throw CaptureFailure.window }
  let image = try captureWindow(window, verifying: request.verifiedSize)
  guard expectedOutput.map({ matchesSize(CGSize(width: image.width, height: image.height), $0) }) ?? true,
    let data = pngData(from: image) else { throw CaptureFailure.image }
  return data
}

func initializeCaptureApp(prohibitActivation: Bool) {
  let app = NSApplication.shared
  if prohibitActivation && app.activationPolicy() != .prohibited && !app.setActivationPolicy(.prohibited) {
    fail("Unable to prohibit capture helper activation")
  }
}

func serveCaptureSession() -> Never {
  var line = [CChar](repeating: 0, count: 1024)
  while fgets(&line, Int32(line.count), stdin) != nil {
    let length = strlen(line)
    guard length > 0, line[length - 1] == 10,
      let ticket = try? JSONDecoder().decode(CaptureTicket.self, from: Data(bytes: line, count: length)) else { exit(1) }
    let ok = autoreleasepool { () -> Bool in
      guard let png = ticket.capture() else { return false }
      let header = ticket.id.uuidString + String(format: " %010u %010u %010u\n", UInt32(ticket.pid), ticket.windowID, UInt32(png.count))
      do {
        try FileHandle.standardOutput.write(contentsOf: Data(header.utf8))
        try FileHandle.standardOutput.write(contentsOf: png)
        return true
      } catch { return false }
    }
    if !ok { exit(1) }
  }
  exit(0)
}

if Array(CommandLine.arguments.dropFirst()) == ["--session"] {
  initializeCaptureApp(prohibitActivation: true)
  // Waiting on stdin or a ScreenCaptureKit completion must not block this AppKit process's main run loop.
  DispatchQueue.global(qos: .userInitiated).async { serveCaptureSession() }
  let keepAlive = Port()
  RunLoop.main.add(keepAlive, forMode: .default)
  RunLoop.main.run()
  exit(1)
}

guard let request = parseArguments() else {
  fail("usage: WindowCaptureHelper --pid <pid> [--window-id <id>] [--title <title>] [--verify-size <width> <height>] [--background-only]")
}
if request.backgroundOnly {
  guard CGPreflightScreenCaptureAccess() else { fail("Screen Recording permission is missing") }
}
initializeCaptureApp(prohibitActivation: request.backgroundOnly)
do {
  let data = try capturePNG(request)
  FileHandle.standardOutput.write(Data(data.base64EncodedString().utf8))
} catch let failure as CaptureFailure { fail(failure.rawValue) }
