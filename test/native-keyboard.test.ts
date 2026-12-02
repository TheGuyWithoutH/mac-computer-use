import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("printable shortcuts resolve against the macOS keyboard layout and Command table", {
  skip: process.platform !== "darwin",
}, async () => {
  const helper = await readFile(new URL("../helper/ComputerUseNativeHelper.swift", import.meta.url), "utf8");
  // Read shipped macOS layouts directly. No input source is selected and no keys are posted.
  const fixture = String.raw`
let query = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary
let sources = TISCreateInputSourceList(query, true).takeRetainedValue() as! [TISInputSource]
func resolveFixture(_ id: String, key: String, flags: CGEventFlags) -> (CGKeyCode, CGEventFlags)? {
  for source in sources {
    guard let rawID = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { continue }
    if Unmanaged<CFString>.fromOpaque(rawID).takeUnretainedValue() as String == id {
      return printableKey(for: key, flags: flags, source: source)
    }
  }
  return nil
}
let us = "com.apple.keylayout.US", fr = "com.apple.keylayout.French"
let dvorak = "com.apple.keylayout.DVORAK-QWERTYCMD"
let cmd = CGEventFlags.maskCommand, shift = CGEventFlags.maskShift
let usA = resolveFixture(us, key: "a", flags: cmd)
let frA = resolveFixture(fr, key: "a", flags: cmd)
let frShiftA = resolveFixture(fr, key: "a", flags: [cmd, shift])
let usAt = resolveFixture(us, key: "@", flags: [])
print(usA?.0 == UInt16(kVK_ANSI_A) && usA?.1 == cmd)
print(frA?.0 == UInt16(kVK_ANSI_Q) && frA?.1 == cmd)
print(frShiftA?.0 == UInt16(kVK_ANSI_Q) && frShiftA?.1 == [cmd, shift])
print(resolveFixture(dvorak, key: "v", flags: [])?.0 != UInt16(kVK_ANSI_V))
print(resolveFixture(dvorak, key: "v", flags: cmd)?.0 == UInt16(kVK_ANSI_V))
print(usAt?.0 == UInt16(kVK_ANSI_2) && usAt?.1 == shift)
print(modifierFlags(from: ["CMD", "shift"][...]) == [cmd, shift])
print(modifierFlags(from: ["unknown"][...]) == nil)
`;
  const result = spawnSync("xcrun", ["swift", "-"], { input: helper + "\n" + fixture, encoding: "utf8", timeout: 180_000 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(result.stdout.trim().split("\n"), Array(8).fill("true"));
});
