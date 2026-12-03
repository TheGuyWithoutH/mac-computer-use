import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("AX traversal bounds provider reads and preserves actionable references", {
  skip: process.platform !== "darwin",
}, async () => {
  const [helper, fixture] = await Promise.all([
    readFile(new URL("../helper/ComputerUseNativeHelper.swift", import.meta.url), "utf8"),
    readFile(new URL("./fixtures/AXTraversalFixture.swift", import.meta.url), "utf8"),
  ]);
  // Stop before app startup. All provider reads go to the synthetic fixture.
  const main = helper.indexOf("// Keep AppKit's run loop alive");
  assert.ok(main >= 0);
  let source = helper.slice(0, main);
  for (const functionName of ["CopyAttributeValue", "CopyMultipleAttributeValues", "CopyAttributeValues",
    "GetAttributeValueCount", "CopyActionNames", "IsAttributeSettable"]) {
    source = source.replaceAll("AXUIElement" + functionName + "(", "fake" + functionName + "(");
  }
  const result = spawnSync("xcrun", ["swift", "-"], { input: source + "\n" + fixture, encoding: "utf8", timeout: 120_000 });
  assert.equal(result.status, 0, result.error?.message ?? result.stderr);
  const [elements, tree, warnings, paths, counts] = result.stdout.trimEnd().split("\n").map(line => JSON.parse(line));
  assert.deepEqual(elements.map((e: { id: string }) => e.id),
    ["main", "Toolbar", "OK", "Résumé", "ScrollArea", "Amount", "X", "X2", "X2"]);
  assert.match(tree, /2 button Valider, Help: Une aide, ID: OK, Secondary Actions: ShowMenu/);
  assert.deepEqual(elements[2].bounds, { height: 13, width: 43, x: 12, y: 10 });
  assert.deepEqual(warnings, []);
  assert.deepEqual(paths.OK, paths["2"]);
  assert.deepEqual(paths.X2, []);
  assert.equal(counts.snapshot.batch, 11);
  assert.equal(counts.snapshot.fullArrays, undefined);
});
