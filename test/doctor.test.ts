import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { copyFile, mkdtemp, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";

const launcher = fileURLToPath(new URL("../bin/mac-use.js", import.meta.url));
const alias = fileURLToPath(new URL("../bin/mac-computer-use.js", import.meta.url));

test("both source launchers work from outside the checkout", () => {
  for (const command of [launcher, alias]) {
    const result = spawnSync(process.execPath, [command, "--help"], { cwd: os.tmpdir(), encoding: "utf8" });
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /mac-use doctor/);
  }
});

test("doctor checks the two real helpers without requesting permissions", { skip: process.platform !== "darwin" }, async () => {
  const cache = await mkdtemp(path.join(os.tmpdir(), "mac-use-doctor-"));
  try {
    const result = spawnSync(process.execPath, [launcher, "doctor"], {
      cwd: os.tmpdir(),
      env: { ...process.env, MAC_USE_CACHE_DIR: cache },
      encoding: "utf8",
      timeout: 180_000,
    });
    assert.ifError(result.error);
    assert.match(result.stdout, /^Accessibility: (granted|missing) \(.*\/ComputerUseNativeHelper\)$/m, result.stderr);
    assert.match(result.stdout, /^Screen Recording: (granted|missing) \(.*\/WindowCaptureHelper\)$/m, result.stderr);
    const missing = result.stdout.includes(": missing (");
    assert.equal(result.status, missing ? 1 : 0);
    if (missing) assert.match(result.stdout, /System Settings/);

    // Exercise the same subprocess reader that carries screenshots, without capturing a desktop.
    const helperPath = result.stdout.match(/^Accessibility: \w+ \((.+)\)$/m)?.[1];
    assert.ok(helperPath);
    const testHelper = path.join(cache, "ComputerUseNativeHelper");
    await copyFile(helperPath, testHelper);
    await writeFile(path.join(cache, "WindowCaptureHelper"), [
      "#!/bin/sh",
      "dd if=/dev/zero bs=65536 count=16 2>/dev/null | tr '\\000' ' '",
      "echo granted",
    ].join("\n"), { mode: 0o700 });
    const probe = spawnSync(testHelper, {
      input: JSON.stringify({ id: "test", method: "check_permissions", params: {} }) + "\n",
      encoding: "utf8",
      timeout: 15_000,
    });
    assert.ifError(probe.error);
    assert.equal(probe.status, 0, probe.stderr);
    assert.equal(JSON.parse(probe.stdout).result.data.screenRecording, true);
  } finally {
    await rm(cache, { recursive: true, force: true });
  }
});
