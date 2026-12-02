import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { chmod, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import { setTimeout as delay } from "node:timers/promises";

test("capture worker reuses one child, rejects mismatched replies, and discards timed out sessions", {
  skip: process.platform !== "darwin",
}, async () => {
  const dir = await mkdtemp(path.join(tmpdir(), "mac-use-worker-"));
  try {
    const worker = path.join(dir, "WindowCaptureHelper");
    await writeFile(worker, "#!" + process.execPath + "\n" + String.raw`
const fs = require("fs");
const log = __filename + ".log";
const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a10kAAAAASUVORK5CYII=", "base64");
if (process.argv[2] !== "--session") {
  fs.appendFileSync(__filename + ".oneshot", JSON.stringify(process.argv.slice(2)) + "\n");
  if (process.argv.includes("35")) {
    fs.writeSync(2, "unrelated library output\nscreen capture window lookup failed (ScreenCaptureKit timed out listing windows)\n");
    process.exit(17);
  }
  fs.writeSync(1, png.toString("base64"));
  process.exit(0);
}
const rl = require("readline").createInterface({input: process.stdin});
rl.on("close", () => fs.appendFileSync(__filename + ".closed", process.pid + "\n"));
rl.on("line", line => {
  const q = JSON.parse(line);
  fs.appendFileSync(log, JSON.stringify({child:process.pid, ...q}) + "\n");
  const n = q.windowID;
  const decimal = v => String(v).padStart(10, "0");
  const id = n === 2 ? "00000000-0000-0000-0000-000000000000" : q.id;
  const w = n === 3 ? n + 1 : n;
  const send = () => {
    process.stdout.write(id + " " + decimal(n === 6 ? q.pid + 1 : q.pid) + " " + decimal(w) + " " + decimal(n === 7 ? 150000000 : png.length) + "\n");
    process.stdout.write(png);
  };
  if (n === 4) setTimeout(send, 5000);
  else if (n === 5) process.exit(1);
  else send();
});

`);
    await chmod(worker, 0o755);
    const source = await readFile(new URL("../helper/ComputerUseNativeHelper.swift", import.meta.url), "utf8");
    const fixture = `
let probe = CaptureWorker(executable: URL(fileURLWithPath: CommandLine.arguments[1]), timeout: 0.8)
func capture(_ id: UInt32, _ geometry: CGFloat = 1) -> Data? {
  probe.capture(WindowEntry(pid: 120, windowID: id, ownerName: "fixture", title: nil,
    bounds: CGRect(x: 2, y: 3, width: geometry, height: geometry)), verifying: nil, backgroundOnly: true)
}
precondition(capture(1) != nil && capture(1) != nil)
for id: UInt32 in [2, 3, 4, 5, 6, 7] {
  let start = ProcessInfo.processInfo.systemUptime
  precondition(capture(id) == nil && ProcessInfo.processInfo.systemUptime - start < 3)
  precondition(capture(1) != nil)
}
precondition(capture(1, 4) == nil && capture(1) != nil)
let strictEntry = WindowEntry(pid: 120, windowID: 34, ownerName: "fixture", title: nil,
  bounds: CGRect(x: 2, y: 3, width: 1, height: 1))
precondition(captureWindowScreenshot(strictEntry, backgroundOnly: true) != nil)
var failure = ""
precondition(captureWindowScreenshot(strictEntry, verifying: CGSize(width: 4, height: 4), backgroundOnly: true) { failure = $0 } == nil)
precondition(failure.contains("window 34") && failure.contains("1.0×1.0") && failure.contains("4.0"))
let missing = WindowEntry(pid: 120, windowID: 35, ownerName: "fixture", title: nil, bounds: strictEntry.bounds)
precondition(captureWindowScreenshot(missing, backgroundOnly: true) { failure = $0 } == nil)
precondition(failure.contains("window 35") && failure.contains("exit 17") && failure.contains("timed out listing windows") && !failure.contains("unrelated"))
Darwin._exit(0)
`;
    // Exit before the real helper initializes AppKit or opens a WindowServer connection.
    const driverPath = path.join(dir, "Driver.swift");
    await writeFile(driverPath, fixture + source);
    const driver = spawnSync("xcrun", ["swift", driverPath, worker], { encoding: "utf8", timeout: 180_000 });
    assert.ifError(driver.error);
    assert.equal(driver.status, 0, driver.stderr);
    const oneShot = (await readFile(worker + ".oneshot", "utf8")).trim().split("\n").map(line => JSON.parse(line));
    const strictArgs = ["--pid", "120", "--window-id", "34", "--background-only"];
    assert.deepEqual(oneShot, [strictArgs, [...strictArgs, "--verify-size", "4.0", "4.0"],
      ["--pid", "120", "--window-id", "35", "--background-only"]]);
    const seen = (await readFile(worker + ".log", "utf8")).trim().split("\n").map(line => JSON.parse(line));
    assert.equal(seen.length, 16);
    assert.equal(seen[0].child, seen[1].child);
    assert.equal(new Set(seen.map(q => q.id)).size, seen.length);
    for (const i of [2, 4, 6, 8, 10, 12, 14]) assert.notEqual(seen[i].child, seen[i + 1].child);
    assert.ok(seen.every(q => q.pid === 120 && q.backgroundOnly === true));
    const finalChild = String(seen.at(-1).child);
    let closed = "";
    for (let i = 0; i < 60; i++) {
      closed = await readFile(worker + ".closed", "utf8").catch(() => "");
      if (closed.trim().split("\n").includes(finalChild)) break;
      await delay(50);
    }
    assert.ok(closed.trim().split("\n").includes(finalChild), "idle worker did not receive EOF on abrupt parent exit");
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test("WindowCaptureHelper keeps its one-shot permission and base64 CLI", { skip: process.platform !== "darwin" }, async () => {
  const dir = await mkdtemp(path.join(tmpdir(), "mac-use-one-shot-"));
  try {
    const source = await readFile(new URL("../helper/WindowCaptureHelper.swift", import.meta.url), "utf8");
    // Replace the three framework boundaries. Exercise the actual argument parser, command dispatch,
    // return bytes and failure diagnostics, without initializing AppKit, enumerating windows or capturing.
    const fixture = source.replace("func capturePNG(", "func realCapturePNG(")
      .replace("func matchesCurrentWindow()", "func realMatchesCurrentWindow()")
      .replace("func initializeCaptureApp(", "func realInitializeCaptureApp(") + `
func CGPreflightScreenCaptureAccess() -> Bool { true }
extension CaptureTicket { func matchesCurrentWindow() -> Bool { true } }
func initializeCaptureApp(prohibitActivation: Bool) {
  if let path = ProcessInfo.processInfo.environment["CAPTURE_TEST_MAIN_READY"] {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { FileManager.default.createFile(atPath: path, contents: nil) }
  }
}
func capturePNG(_ request: CaptureRequest, expectedOutput: CGSize? = nil) throws -> Data {
  if request.pid == 42 {
    let ready = DispatchSemaphore(value: 0)
    DispatchQueue.main.async { ready.signal() }
    guard ready.wait(timeout: .now() + 1) == .success else { throw CaptureFailure.imageTimeout }
    return Data([7, 8])
  }
  guard request.pid != 1 else { throw CaptureFailure.window }
  guard request.pid != 2 else { throw CaptureFailure.image }
  precondition(request.pid == 120 && request.windowID == 34 && request.title == "window title")
  precondition(request.verifiedSize == CGSize(width: 480, height: 328))
  return Data([0, 127, 255, request.backgroundOnly ? 1 : 0])
}`;
    const executable = path.join(dir, "WindowCaptureHelper");
    const file = path.join(dir, "WindowCaptureHelper.swift");
    await writeFile(file, fixture);
    const build = spawnSync("xcrun", ["swiftc", file, "-o", executable], { encoding: "utf8", timeout: 90_000 });
    assert.ifError(build.error);
    assert.equal(build.status, 0, build.stderr);
    const invoke = (args: string[]) => spawnSync(executable, args, { encoding: "utf8", timeout: 5_000 });
    assert.equal(invoke(["--check-permission"]).stdout.trim(), "granted");
    const args = ["--pid", "120", "--window-id", "34", "--title", "window title", "--verify-size", "480", "328"];
    for (const strict of [false, true]) {
      const result = invoke(strict ? [...args, "--background-only"] : args);
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout, Buffer.from([0, 127, 255, Number(strict)]).toString("base64"));
    }
    assert.match(invoke(["--pid", "1"]).stderr, /screen capture window lookup failed/);
    assert.match(invoke(["--pid", "2"]).stderr, /screen capture image capture failed/);

    // Keep a real session idle on a pipe, then make its fake capture depend on a main-queue callback.
    const ready = path.join(dir, "main-ready");
    const session = spawn(executable, ["--session"], { env: { ...process.env, CAPTURE_TEST_MAIN_READY: ready } });
    let response = Buffer.alloc(0);
    session.stdout.on("data", data => { response = Buffer.concat([response, data]); });
    const done = new Promise<number | null>((resolve, reject) => { session.once("error", reject); session.once("exit", resolve); });
    try {
      let idle = false;
      for (let i = 0; i < 60 && !idle; i++) {
        await delay(50);
        idle = await readFile(ready).then(() => true, () => false);
      }
      assert.ok(idle, "idle capture session blocked AppKit's main queue");
      session.stdin.end(JSON.stringify({ id: "00000000-0000-0000-0000-000000000001", pid: 42, windowID: 34,
        bounds: [0, 0, 1, 1], backgroundOnly: false }) + "\n");
      assert.equal(await done, 0);
      assert.deepEqual(response.subarray(-2), Buffer.from([7, 8]));
    } finally { session.kill(); }
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
