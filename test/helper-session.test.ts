import assert from "node:assert/strict";
import { once } from "node:events";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";

import { NativeHelperBackend } from "../src/native-helper-backend.js";

test("a late exit or pipe failure rejects only requests served by that helper", { timeout: 10_000 }, async (t) => {
  const dir = await mkdtemp(path.join(os.tmpdir(), "mac-use-session-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const binary = path.join(dir, "fixture.mjs");
  await writeFile(binary, `#!/usr/bin/env node
import { createInterface } from "node:readline";
let held;
function reply({ id, method }) {
  console.log(JSON.stringify({ id, ok: true, result: { ok: true, toolName: method, warnings: [],
    data: { pid: process.pid }, meta: { observedShape: "text" } } }));
}
process.on("SIGTERM", () => { if (!held) process.exit(0); });
for await (const line of createInterface({ input: process.stdin })) {
  const request = JSON.parse(line);
  if (request.params.app === "hold") { held = request; continue; }
  if (request.params.app === "malformed") { console.log("null"); continue; }
  if (request.params.app === "release" && held) { reply(held); held = undefined; }
  reply(request);
}
`, { mode: 0o700 });

  const backend = new NativeHelperBackend();
  backend["ensureHelperBinary"] = async () => binary;
  t.after(() => backend.close());

  const first = await backend.listApps({});
  assert.ok(first.ok);
  const old = backend["session"]!.process;
  t.after(() => { if (old.exitCode === null && old.signalCode === null) old.kill("SIGKILL"); });
  const closed = once(old, "close");
  const pendingOld = assert.rejects(backend.getAppState({ app: "hold" }), /closed/);
  await backend.listApps({}); // FIFO acknowledgement that the fixture is holding the request.
  backend.close();
  await pendingOld;

  const pendingNew = backend.getAppState({ app: "hold" });
  const replacement = await backend.listApps({});
  assert.ok(replacement.ok);
  const current = backend["session"]!.process;
  t.after(() => { if (current.exitCode === null && current.signalCode === null) current.kill("SIGKILL"); });
  assert.notEqual(replacement.data?.pid, first.data?.pid);
  old.kill("SIGKILL");
  await closed;
  const release = await backend.getAppState({ app: "release" });
  const completed = await pendingNew;
  assert.ok(release.ok && completed.ok);
  assert.equal(release.data?.pid, replacement.data?.pid);
  assert.equal(completed.data?.pid, replacement.data?.pid);

  const failed = assert.rejects(backend.getAppState({ app: "hold" }), /fixture pipe failure/);
  await backend.listApps({});
  current.stdin.destroy(new Error("fixture pipe failure"));
  await failed;
  const restarted = await backend.listApps({});
  assert.ok(restarted.ok);
  assert.notEqual(restarted.data?.pid, replacement.data?.pid);
  await assert.rejects(backend.getAppState({ app: "malformed" }), /parse native helper response/);
  assert.ok((await backend.listApps({})).ok);
});

test("close cancels requests still waiting for the native build", async () => {
  const backend = new NativeHelperBackend();
  let finish!: (path: string) => void;
  backend["ensureHelperBinary"] = () => new Promise(resolve => { finish = resolve; });
  const pending = assert.rejects(backend.listApps({}), /closed/);
  backend.close();
  finish("/unused");
  await pending;
  assert.equal(backend["session"], null);
});
