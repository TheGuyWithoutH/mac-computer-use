import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import test from "node:test";

async function checkSwift(helper: string, fixture: string) {
  const source = await readFile(new URL(`../helper/${helper}.swift`, import.meta.url), "utf8");
  // Exit after the fixture, before the helper can start its CLI or contact WindowServer.
  const result = spawnSync("xcrun", ["swift", "-"], {
    input: fixture + "\nprint(\"passed\")\nexit(0)\n" + source, encoding: "utf8", timeout: 180_000,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), "passed");
}

test("Stage Manager reads the background window first and checks the result of revealing it", {
  skip: process.platform !== "darwin",
}, async () => {
  await checkSwift("ComputerUseNativeHelper", String.raw`
let testDisplay = CGRect(x: 0, y: 0, width: 1440, height: 900)
func fixtureWindow(_ bounds: CGRect) -> WindowEntry {
  WindowEntry(pid: 12, windowID: 27, ownerName: "Fixture", title: "Example", bounds: bounds)
}
let tile = fixtureWindow(CGRect(x: 12, y: 230, width: 100, height: 80))
let full = fixtureWindow(CGRect(x: 300, y: 200, width: 800, height: 640))
let fixtureImage = ArtifactsPayload(screenshotMimeType: "image/png", screenshotBase64: "fixture")
let direct = captureStageThumbnail(tile, displays: [testDisplay], readFullSize: { fixtureImage },
  materialize: { fatalError("A full-size background read must leave the current stage alone") },
  capture: { _ in fatalError("Unexpected second capture") })
precondition(direct.image != nil && direct.warning == nil)

// Background-only callers may read a verified full-size frame but must never reveal the stage.
for image in [fixtureImage, nil] {
  let quiet = captureStageThumbnail(tile, displays: [testDisplay], backgroundOnly: true, readFullSize: { image },
    materialize: { fatalError("Background-only mode must leave the current stage alone") },
    capture: { _ in fatalError("Background-only mode must not capture a materialized window") })
  precondition(quiet.entry.windowID == tile.windowID && (quiet.image == nil) == (image == nil))
  precondition((quiet.warning != nil) == (image == nil))
}

var steps: [String] = []
let revealed = captureStageThumbnail(tile, displays: [testDisplay], readFullSize: {
  steps.append("read"); return nil
}, materialize: {
  steps.append("reveal"); return full
}, capture: { current in
  precondition(current.bounds == full.bounds)
  steps.append("capture"); return fixtureImage
})
precondition(steps == ["read", "reveal", "capture"] && revealed.image != nil && revealed.warning == nil)
let staleImage = captureStageThumbnail(tile, displays: [testDisplay], readFullSize: { nil },
  materialize: { full }, capture: { _ in nil })
precondition(staleImage.image == nil && staleImage.warning?.contains("could not be verified") == true)

let movedTile = fixtureWindow(tile.bounds.offsetBy(dx: 450, dy: 10))
for unchanged in [tile, movedTile, nil] {
  let stillSmall = captureStageThumbnail(tile, displays: [testDisplay], readFullSize: { nil },
    materialize: { unchanged }, capture: { _ in fatalError("Thumbnail must not become a screenshot") })
  precondition(stillSmall.image == nil && stillSmall.warning?.contains("thumbnail-sized") == true)
}
`);
});

test("native background-only requests refuse input before target lookup and validation", {
  skip: process.platform !== "darwin",
}, async () => {
  await checkSwift("ComputerUseNativeHelper", String.raw`
for method in ["click", "drag", "type_text", "press_key", "perform_secondary_action", "scroll", "future_action"] {
  let request = Request(id: "1", method: method, params: ["background_only": .bool(true)])
  guard let result = backgroundOnlyResult(request) else { fatalError("Allowed a foreground path for \(method)") }
  precondition(!result.ok && result.toolName == method && result.error?.code == "requires_foreground")
  precondition(result.error?.retryable == false)
}
for legacy in [[:], ["background_only": JSONValue.bool(false)]] {
  precondition(backgroundOnlyResult(Request(id: "1", method: "click", params: legacy)) == nil)
}
for malformed in [JSONValue.string("true"), .number(1), .null] {
  let request = Request(id: "1", method: "click", params: ["background_only": malformed])
  precondition(backgroundOnlyResult(request)?.error?.code == "unsupported_action")
}
`);
});

test("strict background writes require corroborated, nonconflicting foreground evidence", {
  skip: process.platform !== "darwin",
}, async () => {
  await checkSwift("ComputerUseNativeHelper", String.raw`
let target: pid_t = 10, witness: pid_t = 20, other: pid_t = 30
func observed(_ workspace: pid_t?, _ app: pid_t?, _ element: pid_t?, _ window: pid_t?, active: Bool = false) -> Bool {
  ForegroundObservation(workspace: workspace, focusedApp: app, focusedElement: element, windowOwner: window)
    .verifiesBackground(target: target, targetActive: active)
}
precondition(observed(witness, witness, witness, witness))
precondition(observed(witness, nil, nil, witness))   // AX system-wide focus unavailable on a hosted desktop
precondition(observed(witness, nil, witness, nil))   // No visible normal-level window
precondition(observed(witness, witness, nil, nil))
precondition(!observed(witness, nil, nil, nil))
precondition(!observed(nil, witness, witness, witness))
precondition(!observed(witness, witness, witness, witness, active: true))
precondition(!observed(target, target, target, target))
precondition(!observed(witness, target, nil, witness))
precondition(!observed(witness, nil, target, witness))
precondition(!observed(witness, witness, nil, target))
precondition(!observed(witness, nil, other, witness))
let normal = Int(CGWindowLevelForKey(.normalWindow))
func row(_ pid: pid_t, _ layer: Int, _ alpha: Double) -> [String: Any] {
  [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha]
}
precondition(visibleFrontWindowOwner([row(other, normal + 3, 1), row(target, normal, 0),
  row(witness, normal, 1), row(target, normal, 1)]) == witness)
// Never borrow the owner of a window behind a front normal window with an unknown owner.
precondition(visibleFrontWindowOwner([[kCGWindowLayer as String: normal, kCGWindowAlpha as String: 1],
  row(witness, normal, 1)]) == nil)
`);
});

test("Stage Manager rejects enlarged, padded, cropped, and incomplete ScreenCaptureKit frames", {
  skip: process.platform !== "darwin",
}, async () => {
  await checkSwift("WindowCaptureHelper", String.raw`
let full = CGRect(x: 0, y: 0, width: 800, height: 640)
let tile = CGRect(x: 0, y: 0, width: 100, height: 80)
func matches(_ content: CGRect, _ bufferSize: CGSize, scale: Double = 1,
             status: SCFrameStatus = .complete) -> Bool {
  frameMatchesFullWindow([.status: status.rawValue, .contentScale: scale,
    .contentRect: content.dictionaryRepresentation], bufferSize: bufferSize, expected: full.size)
}
precondition(matches(full, full.size))
precondition(matches(full, full.size, scale: 0.5)) // Retina to one pixel per window point.
precondition(!matches(full, full.size, scale: 8))
precondition(!matches(tile, full.size))
precondition(!matches(full.offsetBy(dx: 6, dy: 0), full.size))
precondition(!matches(full, tile.size))
precondition(!matches(full, full.size, status: .idle))
precondition(!frameMatchesFullWindow([:], bufferSize: full.size, expected: full.size))
`);
});
