// Builds a disposable app and a second foreground window. Run only in a local
// macOS desktop session with both grants, or on a dedicated GUI test runner.
import assert from "node:assert/strict";
import { spawn, execFile } from "node:child_process";
import { chmod, copyFile, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { NativeHelperBackend } from "../dist/native-helper-backend.js";
import { testBackgroundDesktop } from "./test-background-desktop.mjs";
import { testWindowDesktop } from "./test-window-desktop.mjs";

const run = promisify(execFile);
const hosted = process.env.GITHUB_ACTIONS === "true" && process.env.RUNNER_ENVIRONMENT === "github-hosted";
if (!hosted && process.env.MAC_USE_DISPOSABLE_DESKTOP !== "1") {
  throw new Error("Desktop acceptance types into the active app. Use the hosted macOS runner or set MAC_USE_DISPOSABLE_DESKTOP=1 in a disposable desktop session.");
}
const root = fileURLToPath(new URL("../", import.meta.url));
const tmp = await mkdtemp(path.join(os.tmpdir(), "mac-use-desktop-"));
const backend = new NativeHelperBackend();
const processes = [];
const baseId = "org.example.mac-use-acceptance-" + process.pid;

async function until(read, predicate, message) {
  let last;
  for (let i = 0; i < 80; i++) {
    last = await read();
    if (predicate(last)) return last;
    await wait(100);
  }
  throw new Error(message + " (last state: " + JSON.stringify(last) + ")");
}

async function status(id) {
  try { return JSON.parse(await readFile(path.join(tmp, id + ".json"), "utf8")); }
  catch (error) { if (error.code === "ENOENT") return {}; throw error; }
}

async function launch(id, extra, binary = "fixture") {
  const contents = path.join(tmp, id + ".app", "Contents");
  const dir = path.join(contents, "MacOS");
  await mkdir(dir, { recursive: true });
  await copyFile(path.join(tmp, binary), path.join(dir, "fixture"));
  await chmod(path.join(dir, "fixture"), 0o755);
  await writeFile(path.join(contents, "Info.plist"), `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>fixture</string>
<key>CFBundleIdentifier</key><string>${id}</string><key>CFBundleName</key><string>${id}</string>
<key>CFBundlePackageType</key><string>APPL</string></dict></plist>`);
  await run("codesign", ["--force", "--sign", "-", path.dirname(contents)]);
  const child = spawn(path.join(dir, "fixture"), [path.join(tmp, id + ".json"), ...extra], { stdio: ["pipe", "ignore", "inherit"] });
  processes.push(child);
  await until(() => status(id), data => data.front === id, "Fixture did not become frontmost");
  return child;
}

async function action(method, params) {
  const result = await backend[method](params);
  assert.equal(result.ok, true, method + " failed: " + JSON.stringify(result.error));
  assert.ok(result.artifacts?.screenshotBase64, method + " returned no screenshot");
  return result;
}

async function testDisplay(screen, helperPID) {
  const app = baseId + "-" + screen;
  const witness = app + "-witness";
  const act = (method, params) => action(method, { app, ...params });
  await launch(app, [String(screen), helperPID]);
  await launch(witness, ["0", helperPID, "--foreground-witness"]);
  const target = () => status(app);
  await until(target, s => s.front === witness, "Foreground witness failed to become active");
  const inventory = await backend.listApps({});
  assert.ok(inventory.ok && inventory.data.apps.some(item => item.bundleId === app));
  if (screen === 0) {
    // No target-specific request has run in this helper yet. Ask WindowServer
    // directly so a fixture status sample from before listApps cannot pass.
    const { stdout } = await run(path.join(tmp, "fixture"), ["--visible-windows", helperPID]);
    assert.equal(stdout.trim(), "0", "list_apps displayed a helper window before any app was targeted");
  }
  assert.equal((await target()).front, witness, "list_apps changed focus");
  const result = await act("getAppState", {});
  assert.equal(Buffer.from(result.artifacts.screenshotBase64, "base64").subarray(1, 4).toString(), "PNG");
  const png = Buffer.from(result.artifacts.screenshotBase64, "base64");
  const observed = await until(() => status(app), s => {
    const b = s.overlay;
    if (!b || !b.Width) return false;
    const centerX = b.X + b.Width / 2, centerY = b.Y + b.Height / 2;
    return centerX >= s.windowX && centerX <= s.windowX + s.width &&
      centerY >= s.windowY && centerY <= s.windowY + s.height;
  }, "Visible helper overlay is on the wrong window/display");
  assert.equal(png.readUInt32BE(16), observed.width);
  assert.equal(png.readUInt32BE(20), observed.height);
  assert.equal((await target()).front, witness, "get_app_state changed focus");
  const picture = path.join(tmp, "target.png");
  await writeFile(picture, png);
  await run(path.join(tmp, "fixture"), ["--pixel", picture, String(observed.probeX), String(observed.probeY), "teal"]);
  await run(path.join(tmp, "fixture"), ["--pixel", picture, String(observed.probeX + 40), String(observed.probeY), "red"]);
  const tip = { x: observed.overlay.X + observed.overlay.Width / 2, y: observed.overlay.Y + observed.overlay.Height / 2 };
  const expectedTips = [
    [observed.windowX + observed.fieldX, observed.windowY + observed.fieldY],
    [observed.windowX + observed.width / 2, observed.windowY + observed.height / 2],
  ];
  assert.ok(expectedTips.some(([x, y]) => Math.hypot(tip.x - x, tip.y - y) <= 2),
    "Cursor tip missed the observed field/window center: " + JSON.stringify({tip, expectedTips}));
  const elements = result.snapshot.elements;
  const button = elements.find(el => el.id === "countButton") ?? elements.find(el => el.role === "AXButton" && (el.title === "Count press" || el.description === "Count press"));
  const field = elements.find(el => el.role === "AXTextField");
  const scrollElement = elements.find(el => el.role === "AXScrollArea");
  assert.ok(button && field && scrollElement, "Fixture accessibility controls missing: " + JSON.stringify(elements.map(({id, role}) => [id, role])));
  assert.equal((await target()).front, witness, "Pixel inspection changed focus");
  await act("click", { element_index: button.id ?? button.index });
  await until(target, s => s.presses === 1 && s.front === witness, "Background button press or focus check failed");
  await act("performSecondaryAction", { action: "Press", element_index: button.index });
  await until(target, s => s.presses === 2 && s.front === witness, "Secondary action or focus check failed");
  await act("setValue", { element_index: field.index, value: "alpha" });
  await until(target, s => s.text === "alpha" && s.front === witness, "Background field assignment failed");
  const pos = await target();
  const clickAt = { x: pos.probeX, y: pos.probeY };
  await act("click", { ...clickAt, click_count: 2 });
  const clicked = await until(target, s => s.leftClicks === 2 && s.lastClickCount === 2 && s.front === witness, "Double click missed the target");
  assert.ok(Math.abs(clicked.receivedClickX - pos.probeX) <= 1 &&
    Math.abs(clicked.receivedClickY - (pos.height - pos.probeY)) <= 1, "Window-local click position differs from the target: " + JSON.stringify(clicked));
  await act("click", { ...clickAt, mouse_button: "right" });
  await until(target, s => s.rightClicks === 1 && s.front === witness, "Right click missed the target");
  await act("click", { x: pos.fieldX, y: pos.fieldY });
  await act("pressKey", { key: "cmd+a" });
  await act("typeText", { text: "Mac-Üse" });
  await until(target, s => s.text === "Mac-Üse" && s.front === witness, "Typing, key or focus restore failed");
  assert.equal((await status(witness)).text, "", "Keyboard input reached the foreground witness");
  const pointerFailures = [];
  for (const verify of [
    async function drag() {
      await act("drag", { from_x: pos.probeX, from_y: pos.probeY, to_x: pos.probeX + 28, to_y: pos.probeY + 10 });
      await until(target, s => s.drags > 0 && s.front === witness, "Drag or focus restore failed");
    },
    async function scroll() {
      const before = await target();
      const down = await act("scroll", { direction: "down", element_index: scrollElement.index, pages: 1 });
      const after = await until(target, s => s.scroll > before.scroll && s.front === witness, "Scroll down or focus restore failed");
      assert.equal(down.data?.scrollMovement, "verified", "Native scroll area did not expose verified movement");
      await act("scroll", { direction: "up", element_index: scrollElement.index, pages: 1 });
      await until(target, s => s.scroll < after.scroll && s.front === witness, "Scroll up or focus restore failed");
    },
  ]) {
    try { await verify(); }
    catch (error) { pointerFailures.push(String(error)); }
  }
  const travel = (await target()).pointerTravel;
  assert.ok(travel <= 1, "System pointer moved " + travel + " points during desktop actions");
  console.log("Maximum sampled system pointer travel: " + travel + " points.");
  assert.deepEqual(pointerFailures, []);
  console.log("Passed all ten native tools on display " + (screen + 1) + ", including overlay placement, screenshot dimensions and target pixel, background presses, typing, scrolling, dragging and restored focus.");
  for (const child of processes.splice(0)) child.kill();
}

try {
  const permissions = await backend.checkPermissions();
  assert.ok(permissions.ok && permissions.data.accessibility && permissions.data.screenRecording,
    "Desktop acceptance needs Accessibility and Screen Recording in this launch context. Run mac-use doctor.");
  await run("swiftc", [path.join(root, "test/fixtures/AcceptanceWindow.swift"), "-o", path.join(tmp, "fixture")]);
  const { stdout: pid } = await run("pgrep", ["-P", String(process.pid), "-f", "ComputerUseNativeHelper"]);
  const { stdout: count } = await run(path.join(tmp, "fixture"), ["--screens"]);
  assert.ok(Number(count) > 0, "No physical desktop session");
  for (let screen = 0; screen < Number(count); screen++) {
    await testDisplay(screen, pid.trim());
  }
  await testBackgroundDesktop({ root, tmp, baseId, launch, until, status, run });
  await testWindowDesktop({ root, tmp, baseId, launch, until, status, run });
} finally {
  backend.close();
  for (const child of processes) child.kill();
  await rm(tmp, { recursive: true, force: true });
}
