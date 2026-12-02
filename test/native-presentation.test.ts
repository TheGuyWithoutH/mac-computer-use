import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("native snapshots keep raw AX metadata while rendering localized labels and feedback", {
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
