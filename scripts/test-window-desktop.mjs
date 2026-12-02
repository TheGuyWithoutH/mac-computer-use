import assert from "node:assert/strict";
import { realpath, writeFile } from "node:fs/promises";
import path from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";

function fileControl(elements, name = "beta") {
  const matches = new RegExp("\\b" + name + "(?:\\.txt)?\\b", "i");
  const candidates = elements.filter(e => [e.title, e.description, e.value].some(v =>
    typeof v === "string" && matches.test(v)));
  const opener = candidates.find(e => e.actions?.includes("AXOpen"));
  if (opener) return opener;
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
  // Only use for actions whose exact effect the fixture independently verifies. Never replay a timed-out action.
  function receiptStatus(response, action) {
    const result = response.structuredContent;
    if (result?.ok && !response.isError) return "acknowledged";
    const error = result?.error;
    if (response.isError && result?.ok === false && error?.code === "accessibility_error" &&
        error.retryable === false && /Accessibility error -25204\b/.test(error.message)) return "unacknowledged (AX -25204)";
    assert.fail(action + " " + JSON.stringify(error ?? response.content[0]?.text));
  }
  function checkedSnapshot(result, args) {
    assert.equal(result.snapshot?.windowId, args.window_id, "Snapshot identified a different document");
    lastSnapshot = result.snapshot;
    lastWarnings = result.warnings;
    return result;
  }
  async function observe(args) {
    return checkedSnapshot(await ok("get_app_state", args), args);
  }
  async function observeUntil(args, predicate, reason, { presentingSheet = false } = {}) {
    const deadline = Date.now() + 12_000;
    let lastError;
    do {
      const response = await call("get_app_state", args);
      const result = response.structuredContent;
      lastError = result?.error;
      if (result?.ok && !response.isError) {
        if (predicate(checkedSnapshot(result, args).snapshot)) return result.snapshot;
      } else {
        // While a sheet animates, Quartz and AX may report different parent bounds.
        // Poll only the read and require the same window ID once both agree.
        assert.ok(presentingSheet && lastError?.code === "ambiguous_window",
          reason + ": " + JSON.stringify(lastError ?? response.content));
      }
      await wait(150);
    } while (Date.now() < deadline);
    throw new Error(reason + (lastError ? " (" + lastError.message + ")" : ""));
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
  async function clickFile(sheet, file, name) {
    assert.ok(file.bounds?.width > 0 && file.bounds?.height > 0, "Filename has no bounds");
    const { x, y, width, height } = file.bounds;
    const point = [x + width / 2, y + height / 2];
    const { stdout } = await run(probe, ["--point", String(child.pid), ...point.map(String)], { timeout: 15000 });
    const geometry = JSON.parse(stdout);
    const before = await setup("begin pointer witness");
    try {
      const witness = before.pointerWitness;
      assert.equal(witness.missing, 0);
      assert.equal(witness.samples, 1);
      assert.ok(Math.hypot(point[0] - witness.origin[0], point[1] - witness.origin[1]) > 1,
        "System pointer was already at the filename");
      console.log(name + " hit test:", JSON.stringify({ ...geometry, attachedSheetID: before.documents.B.attachedSheetID }));
      return await call("click", { ...sheet, element_index: file.index });
    } finally {
      const after = (await setup("finish pointer witness")).pointerWitness;
      console.log(name + " physical pointer:", JSON.stringify(after));
      assert.equal(after.missing, 0, "Unable to sample the system pointer during file selection");
      assert.ok(after.samples >= 3, "No intermediate system pointer sample");
      assert.ok(after.maxTravel <= 1, "System pointer moved during the scoped file click");
    }
  }
  async function assertOpened(name, count) {
    const state = await until(oracle, s => s.documents.B.completions === count && !s.documents.B.panelRequested,
      "Real NSOpenPanel completion never fired");
    const result = state.documents.B.result;
    assert.equal(result.response, "ok");
    assert.equal(result.document, "B");
    // Foundation can preserve /var while Node's realpath expands it to /private/var.
    assert.equal(await realpath(fileURLToPath(result.url)), await realpath(path.join(inputs, name + ".txt")));
    assert.deepEqual(Buffer.from(result.contentsBase64, "base64"), Buffer.from("Mac Use acceptance: " + name + "\n"));
    assert.equal(state.documents.A.openRequests, 0);
    assert.equal(state.documents.B.presses, 1, "Modal-blocked click reached the document");
  }
  async function presentPicker(window, count) {
    const response = await call("click", { ...window, element_index: "sharedOpenFile" });
    const receipt = receiptStatus(response, "Open-file button");
    const state = await until(oracle, s => s.documents.B.openRequests === count && s.documents.B.sheetCount === 1,
      "B did not attach its requested NSOpenPanel, button " + receipt);
    assert.equal(state.documents.A.openRequests, 0);
    assert.equal(state.documents.B.completions, count - 1);
    const modal = await observeUntil(window, s => s.sheets?.length === 1, "Could not discover B's attached picker",
      { presentingSheet: true });
    console.log("Open-file press " + receipt + ". The fixture and MCP both observed B's attached sheet " + count + ".");
    return { ...window, sheet_ref: modal.sheets[0].ref };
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

    const sheet = await presentPicker(b, 1);
    assert.ok(typeof sheet.sheet_ref === "string" && sheet.sheet_ref.length > 0);
    const a = { window_id: A.windowID };
    assert.equal((await observe(a)).snapshot.sheets?.length ?? 0, 0, "B's sheet was attributed to A");
    await refused("get_app_state", { ...a, sheet_ref: sheet.sheet_ref }, "stale_sheet");
    await refused("click", { ...b, element_index: "sharedButton" }, "modal_blocked");
    const picker = await observeUntil(sheet, s => Boolean(fileControl(s.elements)) && Boolean(openButton(s.elements)),
      "Picker did not expose beta.txt and its actual confirmation button through MCP");
    assert.ok(!picker.elements.some(e => e.id === "sharedButton" || e.id === "sharedText"), "Sheet tree exposed underlying document controls");
    const beta = fileControl(picker.elements);
    let opened;
    if (beta.actions?.includes("AXOpen")) {
      const response = await call("perform_secondary_action", { ...sheet, element_index: beta.index, action: "AXOpen" });
      if (response.structuredContent?.error?.code !== "unsupported_action") opened = "AXOpen " + receiptStatus(response, "beta AXOpen");
    }
    // Some AppKit versions advertise AXOpen but explicitly reject it. A normal
    // client can re-read the same sheet and select the file, then press Open.
    if (!opened) {
      const current = (await observe(sheet)).snapshot;
      const file = fileControl(current.elements);
      assert.ok(file, "The file disappeared before selection");
      const response = await clickFile(sheet, file, "beta");
      opened = "file selection " + receiptStatus(response, "Select beta");
    }
    let confirmation;
    const deadline = Date.now() + 8000;
    while (Date.now() < deadline && (await oracle()).documents.B.completions === 0) {
      const response = await call("get_app_state", sheet);
      if (response.structuredContent?.error?.code === "stale_sheet") break;
      assert.ok(response.structuredContent?.ok, JSON.stringify(response.structuredContent?.error));
      const button = openButton(response.structuredContent.snapshot.elements);
      if (button?.enabled === true) {
        confirmation = receiptStatus(await call("click", { ...sheet, element_index: button.index }), "Confirm beta");
        break;
      }
      await wait(150);
    }
    await assertOpened("beta", 1);
    console.log("B's real NSOpenPanel delivered beta.txt and its exact bytes via " + opened +
      (confirmation ? ", followed by confirmation " + confirmation + "." : ", and the panel completed directly."));
    await refused("get_app_state", sheet, "stale_sheet");
    const nextSheet = await presentPicker(b, 2);
    assert.notEqual(nextSheet.sheet_ref, sheet.sheet_ref);
    await refused("click", { ...sheet, element_index: openButton(picker.elements).index }, "stale_sheet");
    const cancel = s => s.elements.find(e => e.role === "AXButton" && [e.title, e.description].includes("Cancel"));
    const secondPicker = await observeUntil(nextSheet, s => Boolean(fileControl(s.elements, "alpha")) && Boolean(cancel(s)),
      "Reopened picker did not expose alpha.txt and Cancel");
    const alpha = fileControl(secondPicker.elements, "alpha");
    const single = await clickFile(nextSheet, alpha, "alpha");
    if (single.structuredContent?.ok && !single.isError) {
      const selected = await observeUntil(nextSheet, s => openButton(s.elements)?.enabled === true, "Single click did not enable Open");
      assert.equal((await oracle()).documents.B.completions, 1, "Single click opened the file before confirmation");
      await ok("click", { ...nextSheet, element_index: openButton(selected.elements).index });
      await assertOpened("alpha", 2);
      console.log("Single click selected alpha.txt and confirmation returned its exact URL and bytes.");
    } else {
      assert.equal(single.structuredContent?.error?.code, "unsupported_action", JSON.stringify(single.structuredContent?.error));
      const unchanged = (await oracle()).documents.B;
      assert.equal(unchanged.completions, 1, "Unsupported selection completed the panel");
      assert.equal(unchanged.panelRequested, true);
      const current = await observe(nextSheet);
      await ok("click", { ...nextSheet, element_index: cancel(current.snapshot).index });
      await until(oracle, s => s.documents.B.completions === 2 && s.documents.B.result.response === "cancel", "Second picker did not cancel");
      console.log("Single-click selection returned unsupported_action. The panel remained open and delivered Cancel.");
    }
    console.log("B's old sheet reference was refused after dismissal and during a fresh presentation.");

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
