import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("native pointer and overlay share window coordinates across display layouts", {
  skip: process.platform !== "darwin",
}, async () => {
  const helper = await readFile(new URL("../helper/ComputerUseNativeHelper.swift", import.meta.url), "utf8");
  const fixture = String.raw`
let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
let from = CGPoint(x: 10, y: 30), destination = CGPoint(x: 210, y: 130)
let motion = ObservationCursorMotion(from: from, to: destination)
precondition(motion.frame(at: 0).point == from)
precondition(motion.frame(at: motion.travelDuration / 2).point == CGPoint(x: 110, y: 80))
let wiggle = motion.frame(at: motion.travelDuration + ObservationCursorMotion.wiggleDuration / 8)
precondition(wiggle.point == destination && abs(wiggle.rotation - 0.14) < 0.0001)
let lastFrame = motion.frame(at: 10)
precondition(lastFrame.finished && lastFrame.point == destination && lastFrame.rotation == 0)
let animator = ObservationCursorAnimator()
var supersededFrames = 0, currentFrames = 0
animator.start(motion) { _, _ in supersededFrames += 1 }
let replacement = ObservationCursorMotion(from: destination, to: destination)
animator.start(replacement) { point, _ in
  precondition(point == destination)
  currentFrames += 1
}
precondition(currentFrames == 0 && supersededFrames == 0)
precondition(waitForAsyncResult(timeout: 2) { currentFrames > 0 })
animator.cancel()
let countWhenCancelled = currentFrames
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
precondition(supersededFrames == 0 && currentFrames == countWhenCancelled)
// Each row contains the secondary display's Quartz bounds, a target point in
// Quartz, and its independently expected AppKit position. Units are points.
let layouts: [(String, CGRect, CGPoint, CGPoint)] = [
  ("primary", primary, CGPoint(x: 300, y: 200), CGPoint(x: 300, y: 700)),
  ("right", CGRect(x: 1440, y: 0, width: 1280, height: 1024), CGPoint(x: 2010, y: 1000), CGPoint(x: 2010, y: -100)),
  ("left", CGRect(x: -1680, y: -250, width: 1680, height: 1050), CGPoint(x: -100, y: -200), CGPoint(x: -100, y: 1100)),
  ("above", CGRect(x: 180, y: -1080, width: 1920, height: 1080), CGPoint(x: 250, y: -1000), CGPoint(x: 250, y: 1900)),
  ("below", CGRect(x: -300, y: 900, width: 1600, height: 900), CGPoint(x: -100, y: 1050), CGPoint(x: -100, y: -150)),
  // A 3024 x 1964 Retina display configured to 1512 x 982 logical points.
  ("retina", CGRect(x: 1440, y: -52, width: 1512, height: 982), CGPoint(x: 1600, y: 70), CGPoint(x: 1600, y: 830))
]
for (label, screen, quartz, appKit) in layouts {
  precondition(flippedScreenPoint(quartz, primaryHeight: primary.height) == appKit, label)
  precondition(flippedScreenPoint(appKit, primaryHeight: primary.height) == quartz, label)
  let window = CGRect(x: quartz.x - 25, y: quartz.y - 60, width: 400, height: 300)
  precondition(screenPoint(forScreenshotPoint: CGPoint(x: 25, y: 60), windowBounds: window) == quartz, label)
  let previous = CGPoint(x: quartz.x + 5, y: quartz.y + 5)
  precondition(overlayAnimationStart(from: previous, to: quartz, on: screen) == previous, label)
  for target in [quartz, CGPoint(x: screen.minX + 1, y: screen.maxY - 0.5)] {
    let offscreen = CGPoint(x: screen.maxX + 1000, y: screen.minY)
    precondition(screen.contains(overlayAnimationStart(from: offscreen, to: target, on: screen)), label)
  }
}
let big = WindowEntry(pid: 1, windowID: 2, ownerName: "App", title: "Background", bounds: primary)
func sample(_ x: Double, _ focused: Bool, editable: Bool = false) -> ElementPayload {
  ElementPayload(index: "0", id: nil, role: editable ? "AXTextField" : "AXButton", title: nil, description: nil, value: nil, help: nil,
    enabled: true, focused: focused, settable: editable, actions: nil, bounds: BoundsPayload(x: x, y: 80, width: 40, height: 20))
}
precondition(observationPoint(in: big, elements: []) == windowCenter(big))
precondition(observationPoint(in: big, elements: [sample(50, false, editable: true), sample(110, true)]) == CGPoint(x: 130, y: 90))
precondition(observationPoint(in: big, elements: [sample(-200, true), sample(50, false, editable: true)]) == CGPoint(x: 70, y: 90))
let smallBounds = BoundsPayload(x: 1600, y: -45, width: 400, height: 300)
let small = WindowEntry(pid: 1, windowID: 1, ownerName: "App", title: "Focused",
  bounds: CGRect(x: smallBounds.x, y: smallBounds.y, width: smallBounds.width, height: smallBounds.height))
precondition(selectWindow([big, small], focusedBounds: smallBounds, focusedTitle: nil)?.windowID == small.windowID)
precondition(selectWindow([big, small], focusedBounds: nil, focusedTitle: "Focused")?.windowID == small.windowID)
precondition(selectWindow([big, small], focusedBounds: nil, focusedTitle: nil)?.windowID == big.windowID)
let left = CGRect(x: -1680, y: -250, width: 1680, height: 1050)
let displays = [primary, left]
let interior = CGRect(x: -900, y: 300, width: 90, height: 100)
precondition(stageManagerDisplay(for: interior, displays: displays) == nil)
let thumbnail = CGRect(x: -1660, y: 250, width: 96, height: 90)
precondition(stageManagerDisplay(for: thumbnail, displays: displays) == left)
let nearby = thumbnail.insetBy(dx: -5, dy: -8)
precondition(stageButtonDistance(thumbnail: thumbnail, button: nearby, display: left, displays: displays) != nil)
for other in [nearby.offsetBy(dx: 1680, dy: 0), nearby.offsetBy(dx: 0, dy: 88), nearby.offsetBy(dx: 110, dy: 0), .zero] {
  precondition(stageButtonDistance(thumbnail: thumbnail, button: other, display: left, displays: displays) == nil)
}
// The hidden-strip position recorded for Calculator on a single display.
let hidden = CGRect(x: -305, y: 433, width: 33, height: 62)
let visibleButton = CGRect(x: 12, y: 424, width: 90, height: 75)
precondition(stageManagerDisplay(for: hidden, displays: [primary]) == primary)
precondition(stageButtonDistance(thumbnail: hidden, button: visibleButton, display: primary, displays: [primary]) != nil)
precondition(stageManagerDisplay(for: hidden, displays: displays) == nil)
print("six display layouts passed")
`;
  const result = spawnSync("xcrun", ["swift", "-"], { input: helper + "\n" + fixture, encoding: "utf8", timeout: 180_000 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), "six display layouts passed");
});
