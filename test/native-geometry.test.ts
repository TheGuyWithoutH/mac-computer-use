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
print("six display layouts passed")
`;
  const result = spawnSync("xcrun", ["swift", "-"], { input: helper + "\n" + fixture, encoding: "utf8", timeout: 180_000 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), "six display layouts passed");
});
