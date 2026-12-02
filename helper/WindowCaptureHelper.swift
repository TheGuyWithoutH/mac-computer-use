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

func captureWindow(_ window: SCWindow, verifying expectedSize: CGSize?, timeoutSeconds: TimeInterval = 2) -> CGImage? {
  let semaphore = DispatchSemaphore(value: 0)
  let filter = SCContentFilter(desktopIndependentWindow: window)
  let config = SCStreamConfiguration()
  // Tool coordinates are measured on this PNG. Emit one pixel per window point,
  // even on Retina, so the window origin is the only offset needed for events.
  config.ignoreShadowsSingleWindow = true
  config.ignoreGlobalClipSingleWindow = true
  if let expectedSize, !matchesSize(filter.contentRect.size, expectedSize) { return nil }
  let size = expectedSize ?? window.frame.size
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

  guard semaphore.wait(timeout: .now() + timeoutSeconds) == .success else {
    return nil
  }
  return image
}

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}

guard let request = parseArguments() else {
  fail("usage: WindowCaptureHelper --pid <pid> [--window-id <id>] [--title <title>] [--verify-size <width> <height>] [--background-only]")
}

if request.backgroundOnly {
  // Capture must not open a Screen Recording permission prompt or activate the capture process.
  guard CGPreflightScreenCaptureAccess() else { fail("Screen Recording permission is missing") }
  let app = NSApplication.shared
  guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else {
    fail("Unable to prohibit capture helper activation")
  }
} else {
  _ = NSApplication.shared
}

let contentSemaphore = DispatchSemaphore(value: 0)
var shareableContent: SCShareableContent?
SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { content, _ in
  shareableContent = content
  contentSemaphore.signal()
}

guard contentSemaphore.wait(timeout: .now() + 2) == .success,
  let shareableContent,
  let window = chooseWindow(in: shareableContent, request: request)
else {
  fail("screen capture window lookup failed")
}

guard let capturedImage = captureWindow(window, verifying: request.verifiedSize),
  let data = pngData(from: capturedImage)
else {
  fail("screen capture image capture failed")
}

FileHandle.standardOutput.write(Data(data.base64EncodedString().utf8))
