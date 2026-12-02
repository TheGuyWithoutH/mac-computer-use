import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("native snapshots preserve AX metadata and the cursor stays anchored across rotations", {
  skip: process.platform !== "darwin",
}, async () => {
  const helper = await readFile(new URL("../helper/ComputerUseNativeHelper.swift", import.meta.url), "utf8");
  // The single-file helper exits its input loop at EOF. Run the fixture in the
  // same Swift program so no Accessibility grants or open windows are required.
  const fixture = String.raw`
let button = ElementPayload(index: "6", id: "Delete", role: "AXButton", title: nil,
  description: "Supprimer", value: nil, help: "Effacer\nle chiffre",
  enabled: true, focused: nil, settable: false, actions: ["AXPress", "AXShowMenu"], bounds: nil)
let label = ElementPayload(index: "7", id: "Total", role: "AXStaticText", title: "42",
  description: "42", value: .string("42"), help: nil, enabled: true,
  focused: nil, settable: false, actions: nil, bounds: nil)
print(axElementSummary(button, roleLabel: "bouton", value: nil))
print(axElementSummary(button, roleLabel: "button", value: nil))
print(axElementSummary(label, roleLabel: "text", value: "42"))
print(String(decoding: try JSONEncoder().encode(button), as: UTF8.self))
for kind in [CursorPulse.click, .drag, .verticalScroll, .horizontalScroll] {
  let start = kind.size(at: 0)
  let end = kind.size(at: 1)
  print("\(end.width > start.width) \(end.width == end.height) \(end.width > end.height)")
}

func checkCursorPixels(density: Int, step: Int) {
  let view = OverlayCursorView(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
  view.cursorAngle = CGFloat(step) * .pi / 4
  let scale = CGFloat(density)
  let side = Int(view.bounds.width) * density
  let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
  context.scaleBy(x: scale, y: scale)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  view.draw(view.bounds)
  NSGraphicsContext.restoreGraphicsState()
  context.flush()

  // The bitmap starts at the upper left, while the view's hotspot is in AppKit points.
  let tip = OverlayCursorView.hotspot
  let tipY = view.bounds.height - tip.y
  let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
  let scenario = "\(density)x, \(step * 45) degrees"
  var distanceToInk = CGFloat.infinity
  var leadingEdge = CGFloat.infinity
  let inwardAngle = CGFloat.pi / 4 - view.cursorAngle
  for y in 0..<side {
    for x in 0..<side where pixels[y * context.bytesPerRow + x * 4 + 3] > 128 {
      precondition(x > 1 && y > 1 && x < side - 2 && y < side - 2, "Cursor clipped at \(scenario)")
      let dx = (CGFloat(x) + 0.5) / scale - tip.x
      let dy = (CGFloat(y) + 0.5) / scale - tipY
      distanceToInk = min(distanceToInk, hypot(dx, dy))
      leadingEdge = min(leadingEdge, dx * cos(inwardAngle) + dy * sin(inwardAngle))
    }
  }
  precondition(distanceToInk <= 1.5 && abs(leadingEdge) <= 1.5, "Cursor tip missed the hotspot at \(scenario)")
}
for density in [1, 2] {
  for step in 0..<8 { checkCursorPixels(density: density, step: step) }
}
`;
  const result = spawnSync("xcrun", ["swift", "-"], {
    input: helper + "\n" + fixture,
    encoding: "utf8",
    timeout: 180_000,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  const [french, english, staticText, encoded, ...pulses] = result.stdout.trim().split("\n");
  const details = " Description: Supprimer, Help: Effacer le chiffre, ID: Delete, Secondary Actions: ShowMenu";
  assert.equal(french, "bouton" + details);
  assert.equal(english, "button" + details);
  assert.equal(staticText, "text 42, ID: Total");
  assert.deepEqual(JSON.parse(encoded!), {
    index: "6", id: "Delete", role: "AXButton", description: "Supprimer", help: "Effacer\nle chiffre",
    enabled: true, settable: false, actions: ["AXPress", "AXShowMenu"],
  });
  assert.deepEqual(pulses, ["true true false", "false true false", "true false false", "true false true"]);
});
