import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("native pointer input addresses one application without posting to system event taps", async () => {
  const helper = await readFile(new URL("../helper/ComputerUseNativeHelper.swift", import.meta.url), "utf8");
  assert.doesNotMatch(helper, /\.post\(tap:|CGEventPost\(|CGWarpMouseCursorPosition|CGDisplayMoveCursorToPoint/);
});

test("AppKit can decode addressed click, drag and scroll events without dispatch", {
  skip: process.platform !== "darwin",
}, async () => {
  const helper = await readFile(new URL("../helper/ComputerUseNativeHelper.swift", import.meta.url), "utf8");
  // The fixture constructs and decodes events without posting them to any process.
  const fixture = String.raw`
let window = WindowEntry(pid: 1234, windowID: 5678, ownerName: "Fixture", title: "Fixture",
  bounds: CGRect(x: 1450, y: -150, width: 420, height: 260))
let point = CGPoint(x: 1500, y: -100)
for (button, types) in [(CGMouseButton.left, [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp]),
                       (.right, [.rightMouseDown, .rightMouseUp]), (.center, [.otherMouseDown, .otherMouseUp])] {
  for type in types {
    let event = windowPointerEvent(type, at: point, in: window, button: button, number: 77, clicks: 2)!
    let decoded = NSEvent(cgEvent: event)!
    precondition(decoded.windowNumber == Int(window.windowID), "AppKit window number")
    precondition(decoded.type == type && decoded.clickCount == 2 && decoded.eventNumber == 77)
    precondition(event.location == point && event.getIntegerValueField(.mouseEventButtonNumber) == Int64(button.rawValue))
    precondition(event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) == Int64(window.windowID))
  }
}
for (direction, x, y) in [("down", 0, -480), ("up", 0, 480), ("right", -480, 0), ("left", 480, 0)] {
  let event = windowScrollEvent(direction: direction, pages: 1, viewport: 480, at: point, in: window)!
  let decoded = NSEvent(cgEvent: event)!
  precondition(decoded.type == .scrollWheel && decoded.hasPreciseScrollingDeltas && decoded.windowNumber == Int(window.windowID))
  precondition(event.location == point && decoded.scrollingDeltaX == CGFloat(x) && decoded.scrollingDeltaY == CGFloat(y))
}
precondition(windowPointerEvent(.leftMouseDown, at: .zero, in: window, button: .left, number: 1) == nil)
precondition(windowScrollEvent(direction: "unknown", pages: 1, viewport: 480, at: point, in: window) == nil)
precondition(nextScrollValue(current: 0, range: 0...1, viewport: 150, document: 900, direction: .down, pages: 1) == 0.2)
precondition(nextScrollValue(current: 100, range: 10...110, viewport: 200, document: 600, direction: .right, pages: 2) == 110)
precondition(nextScrollValue(current: 20, range: 10...110, viewport: 200, document: 600, direction: .left, pages: 3) == 10)
precondition(nextScrollValue(current: 0, range: 0...1, viewport: 150, document: 150, direction: .up, pages: 1) == nil)
print("addressed pointer events passed")
`;
  const result = spawnSync("xcrun", ["swift", "-"], { input: helper + "\n" + fixture, encoding: "utf8", timeout: 180_000 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), "addressed pointer events passed");
});
