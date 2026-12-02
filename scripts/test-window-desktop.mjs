import assert from "node:assert/strict";
import { realpath, writeFile } from "node:fs/promises";
import path from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { pathToFileURL } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";

function fileControl(elements) {
  const candidates = elements.filter(e => [e.title, e.description, e.value].some(v =>
    typeof v === "string" && /\bbeta(?:\.txt)?\b/i.test(v)));
  // Prefer the actual file row or cell when both it and a label name the file.
  const roles = ["AXRow", "AXCell", "AXListItem", "AXStaticText", "AXTextField", "AXImage"];
  return roles.flatMap(role => candidates.filter(e => e.role === role))[0] ?? candidates[0];
}

function openButton(elements) {
  return elements.find(e => e.role === "AXButton" && [e.title, e.description, e.value].some(v =>
    typeof v === "string" && /^(Open fixture file|Open)$/i.test(v.trim())));
}

export async function testWindowDesktop({ root, tmp, baseId, launch, until, status, run }) {
  const app = baseId + "-windows", binary = "window-panel", probe = path.join(tmp, binary);
  const inputs = path.join(tmp, "picker-inputs");
  await run("swiftc", [path.join(root, "test/fixtures/WindowPanelFixture.swift"), "-o", probe]);
  const child = await launch(app, [inputs], binary);
  const oracle = () => status(app);
  const initial = await until(oracle, s => s.documents?.A.isKey && s.documents.B.windowID > 0, "Duplicate-title documents did not open");
  const { A, B } = initial.documents;
  assert.equal(A.title, B.title);
  assert.notDeepEqual(A.frame, B.frame);
  const client = new Client({ name: "hosted-window-acceptance", version: "1" });
  const transport = new StdioClientTransport({ command: process.execPath, args: [path.join(root, "dist/cli.js"), "server"],
    env: { ...process.env, COMPUTER_USE_BACKEND: "native" }, stderr: "inherit" });
  let lastSnapshot, lastWarnings;
  const call = async (name, args) => client.callTool({ name, arguments: { app, ...args } });
  async function ok(name, args) {
    const response = await call(name, args);
    const result = response.structuredContent;
    assert.ok(result?.ok && !response.isError, name + " " + JSON.stringify(result?.error ?? response.content[0]?.text));
    return result;
  }
  async function refused(name, args, code) {
    const response = await call(name, args);
    assert.equal(response.isError, true, name + " did not refuse " + code);
    assert.equal(response.structuredContent?.error?.code, code, JSON.stringify(response.structuredContent?.error));
  }
  async function observe(args) {
    const result = await ok("get_app_state", args);
    assert.equal(result.snapshot?.windowId, args.window_id, "Snapshot identified a different document");
    lastSnapshot = result.snapshot;
    lastWarnings = result.warnings;
    return result;
  }
  async function observeUntil(args, predicate, reason) {
    const deadline = Date.now() + 12_000;
    do {
      const result = await observe(args);
      if (predicate(result.snapshot)) return result.snapshot;
      await wait(150);
    } while (Date.now() < deadline);
    throw new Error(reason);
  }
  async function assertDocument(doc, marker) {
    const result = await observe({ window_id: doc.windowID });
    const elements = result.snapshot.elements;
    assert.equal(result.snapshot.windowTitle, doc.title);
    assert.ok(elements.some(e => e.id === "marker" + marker), "Missing AX document marker " + marker);
    assert.ok(!elements.some(e => e.id === "marker" + (marker === "A" ? "B" : "A")), "AX mixed two documents");
    assert.ok(elements.some(e => e.id === "sharedText" && e.value === doc.text));
    assert.equal(result.artifacts?.screenshotMimeType, "image/png");
    const png = Buffer.from(result.artifacts.screenshotBase64, "base64");
    assert.equal(png.subarray(1, 4).toString(), "PNG");
    assert.deepEqual([png.readUInt32BE(16), png.readUInt32BE(20)], doc.frame.slice(2));
    const picture = path.join(tmp, "exact-" + marker + ".png");
    await writeFile(picture, png);
    await run(probe, ["--pixel", picture, ...doc.markerPoint.map(n => String(Math.round(n))), marker]);
  }
  async function setup(command) {
    const prev = (await oracle()).commands;
    child.stdin.write(command + "\n");
    return until(oracle, s => s.commands === prev + 1, command + " was not acknowledged");
  }
  let connected = false;
  try {
    await client.connect(transport);
    connected = true;
    const inventory = await ok("list_windows", {});
    for (const doc of [A, B]) {
      const row = inventory.data.windows.find(w => w.windowId === doc.windowID);
      assert.equal(row?.title, doc.title);
      assert.deepEqual([row.bounds.x, row.bounds.y, row.bounds.width, row.bounds.height], doc.frame);
    }
    await assertDocument(A, "A");
    await assertDocument(B, "B");
    const b = { window_id: B.windowID };
    await ok("set_value", { ...b, element_index: "sharedText", value: "Only B changed" });
    await ok("click", { ...b, element_index: "sharedButton" });
    const edited = await until(oracle, s => s.documents.B.text === "Only B changed" && s.documents.B.presses === 1,
      "Scoped controls did not mutate B");
    assert.equal(edited.documents.A.text, A.text);
    assert.equal(edited.documents.A.presses, 0);
    await assertDocument(edited.documents.B, "B");
    console.log("Same-title windows returned distinct AX and PNG markers; only B received the write and button press.");

    await ok("click", { ...b, element_index: "sharedOpenFile" });
    await until(oracle, s => s.documents.B.panelRequested && s.documents.B.openRequests === 1,
      "B did not request its actual NSOpenPanel");
    const modal = await observeUntil(b, s => s.sheets?.length === 1, "Could not discover B's attached picker");
    const sheet = { ...b, sheet_ref: modal.sheets[0].ref };
    assert.ok(typeof sheet.sheet_ref === "string" && sheet.sheet_ref.length > 0);
    const a = { window_id: A.windowID };
    assert.equal((await observe(a)).snapshot.sheets?.length ?? 0, 0, "B's sheet was attributed to A");
    await refused("get_app_state", { ...a, sheet_ref: sheet.sheet_ref }, "stale_sheet");
    await refused("click", { ...b, element_index: "sharedButton" }, "modal_blocked");
    const picker = await observeUntil(sheet, s => Boolean(fileControl(s.elements)) && Boolean(openButton(s.elements)),
      "Picker did not expose beta.txt and its actual confirmation button through MCP");
    assert.ok(!picker.elements.some(e => e.id === "sharedButton" || e.id === "sharedText"), "Sheet tree exposed underlying document controls");
    await ok("click", { ...sheet, element_index: fileControl(picker.elements).index });
    const selected = await observeUntil(sheet, s => { const button = openButton(s.elements); return button && button.enabled !== false; },
      "The picker did not enable Open after selecting beta.txt");
    await ok("click", { ...sheet, element_index: openButton(selected.elements).index });
    const completed = await until(oracle, s => s.documents.B.completions === 1 && !s.documents.B.panelRequested,
      "Real NSOpenPanel completion never fired");
    assert.equal(completed.documents.B.result.response, "ok");
    assert.equal(completed.documents.B.result.document, "B");
    assert.equal(completed.documents.B.result.url, pathToFileURL(await realpath(path.join(inputs, "beta.txt"))).href);
    assert.deepEqual(Buffer.from(completed.documents.B.result.contentsBase64, "base64"), Buffer.from("Mac Use acceptance: beta\n"));
    assert.equal(completed.documents.A.openRequests, 0);
    assert.equal(completed.documents.B.presses, 1, "Modal-blocked click reached the document");
    await refused("get_app_state", sheet, "stale_sheet");
    await ok("click", { ...b, element_index: "sharedOpenFile" });
    const reopened = await observeUntil(b, s => s.sheets?.length === 1, "B's second picker did not appear");
    const nextSheet = { ...b, sheet_ref: reopened.sheets[0].ref };
    assert.notEqual(nextSheet.sheet_ref, sheet.sheet_ref);
    await refused("click", { ...sheet, element_index: openButton(selected.elements).index }, "stale_sheet");
    const cancel = s => s.elements.find(e => e.role === "AXButton" && [e.title, e.description].includes("Cancel"));
    const secondPicker = await observeUntil(nextSheet, s => Boolean(cancel(s)), "Reopened picker had no Cancel button");
    await ok("click", { ...nextSheet, element_index: cancel(secondPicker).index });
    await until(oracle, s => s.documents.B.completions === 2 && s.documents.B.result.response === "cancel", "Second picker remained open");
    console.log("B's real NSOpenPanel delivered beta.txt with the expected bytes. Its old reference was refused after dismissal and reopening.");

    await setup("close B");
    await refused("get_app_state", b, "window_not_found");
    const replacement = (await setup("reopen B")).documents.B;
    assert.notEqual(replacement.windowID, B.windowID);
    await refused("set_value", { ...b, element_index: "sharedText", value: "stale" }, "window_not_found");
    await assertDocument(replacement, "B");
    const finalState = await oracle();
    assert.equal(finalState.documents.A.text, A.text);
    assert.equal(finalState.documents.B.text, "initial-B");
    console.log("Closing and reopening B invalidated its original window ID without changing either document.");
  } catch (error) {
    const controls = lastSnapshot?.elements?.map(({ index, role, title, description, value, enabled }) =>
      [index, role, title, description, value, enabled]);
    console.error("Window and panel fixture state:", JSON.stringify(await oracle()));
    if (lastSnapshot) {
      const elements = lastSnapshot.elements;
      console.error("Picker lookup:", JSON.stringify({ totalElements: elements.length, warnings: lastWarnings,
        beta: fileControl(elements) ?? null, confirm: openButton(elements) ?? null,
        namedFileControls: elements.filter(e => [e.title, e.description, e.value].some(v => typeof v === "string" && /^(alpha|beta)(\.txt)?$/i.test(v))) }));
    }
    console.error("Last MCP controls:", JSON.stringify(controls)?.slice(0, 10000));
    try {
      const { stdout } = await run(probe, ["--ax", String(child.pid)], { maxBuffer: 4 * 1024 * 1024 });
      const dump = JSON.parse(stdout);
      for (const window of dump.windows) {
        const dialogs = window.rows.filter(node => node.role === "AXSheet" || /Dialog/.test(node.subrole ?? ""));
        console.error("AX sheet ancestry:", JSON.stringify(dialogs));
        const rows = window.rows.map(({ pid, role, subrole, title, description, id, parentIndex }) =>
          [pid, role, subrole, title, description, id, parentIndex]);
        console.error("Observed AX window:", JSON.stringify({ root: window.rows[0], truncated: window.truncated, rows }).slice(0, 14000));
      }
    } catch (diagnostic) { console.error("Independent AX diagnostic:", diagnostic.message); }
    throw error;
  } finally {
    try {
      if (connected) await client.close();
    } finally {
      if (child.exitCode === null && child.signalCode === null) {
        const exited = new Promise(resolve => child.once("exit", resolve));
        const timeout = setTimeout(() => child.kill(), 2000);
        child.stdin.end();
        try { await exited; } finally { clearTimeout(timeout); }
      }
    }
  }
}
