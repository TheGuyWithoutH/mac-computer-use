import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { promisify } from "node:util";

import { prepareHelpers } from "../src/helper-cache.js";

const run = promisify(execFile);

test("equal npm mtimes and concurrent builds keep each native helper with its matching capture binary", async (t) => {
  const temp = await fs.mkdtemp(path.join(os.tmpdir(), "mac-use-cache-test-"));
  t.after(() => fs.rm(temp, { recursive: true, force: true }));
  const cache = path.join(temp, "cache");
  const capture = path.join(temp, "WindowCaptureHelper.swift");
  const oldDate = new Date("1985-10-26T08:15:00Z");
  await fs.writeFile(path.join(temp, "ComputerUseNativeHelper.swift"), 'print("main")');
  await fs.writeFile(capture, 'print("capture 1")');
  await fs.utimes(capture, oldDate, oldDate);
  const [first, same] = await Promise.all([prepareHelpers(temp, cache), prepareHelpers(temp, cache)]);
  assert.equal(same, first);
  await fs.writeFile(capture, 'print("capture 2")');
  await fs.utimes(capture, oldDate, oldDate);
  const second = await prepareHelpers(temp, cache);
  assert.notEqual(first, second);
  assert.equal((await run(path.join(path.dirname(first), "WindowCaptureHelper"))).stdout.trim(), "capture 1");
  assert.equal((await run(path.join(path.dirname(second), "WindowCaptureHelper"))).stdout.trim(), "capture 2");
  assert.equal(await prepareHelpers(temp, cache), second);
});
