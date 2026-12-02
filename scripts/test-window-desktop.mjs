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

function elementRef(elements, element) {
  return element.id && !/^\d+$/.test(element.id) && elements.filter(e => e.id === element.id).length === 1
    ? element.id : element.index;
}

function filePosition(snapshot, name) {
  const file = fileControl(snapshot.elements, name);
  const frame = snapshot.elements.find(e => e.role === "AXSheet")?.bounds;
  if (!file || !frame) return;
  const bounds = file.bounds;
  assert.ok(bounds?.width > 0 && bounds?.height > 0 && frame.width > 0 && frame.height > 0, "Invalid file or sheet bounds");
  const point = [bounds.x + bounds.width / 2, bounds.y + bounds.height / 2];
  // Use the same midpoint as the window-targeted click. Keep it one point inside the frame.
  const gaps = { right: point[0] - (frame.x + frame.width - 1), left: frame.x + 1 - point[0],
    down: point[1] - (frame.y + frame.height - 1), up: frame.y + 1 - point[1] };
  const direction = Object.keys(gaps).find(axis => gaps[axis] > 0);
  return { file, frame, point, gaps, direction };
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
  // Only use for actions whose exact effect the fixture independently verifies.
  function receiptStatus(response, action, unacknowledged = [-25204]) {
    const result = response.structuredContent;
    if (result?.ok && !response.isError) return "acknowledged";
    const error = result?.error;
    const status = Number(/Accessibility error (-\d+)\b/i.exec(error?.message)?.[1]);
    if (response.isError && result?.ok === false && error?.code === "accessibility_error" &&
        error.retryable === false && unacknowledged.includes(status)) return "unacknowledged (AX " + status + ")";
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
  async function logScrollState(window, phase) {
    try {
      const { stdout } = await run(probe, ["--scroll-info", String(child.pid), String(window)], { timeout: 15000 });
      console.log("Native picker scrollbars " + phase + ":", JSON.stringify(JSON.parse(stdout)));
    } catch (error) {
      console.log("Native picker scrollbar inspection " + phase + ":", error.message);
    }
  }
  async function revealFile(sheet, snapshot, name) {
    let pos = filePosition(snapshot, name);
    assert.ok(pos, "Cannot locate " + name + " and its AXSheet frame");
    for (let page = 1; pos.direction; page++) {
      assert.ok(page <= 10, "File remained outside its sheet after ten single-page scrolls");
      const direction = pos.direction;
      const index = elementRef(snapshot.elements, pos.file);
      await logScrollState(sheet.window_id, "before dispatch");
      const started = Date.now();
      const target = { name, page, direction, element: index, point: pos.point, fileBounds: pos.file.bounds,
        sheetBounds: pos.frame, ...sheet, attachedSheetID: (await oracle()).documents.B.attachedSheetID };
      console.log("Sending picker scroll:", JSON.stringify({ ...target, at: new Date(started).toISOString() }));
      try {
        const receipt = await call("scroll", { ...sheet, element_index: index, direction, pages: 1 });
        const result = receipt.structuredContent;
        const evidence = { ...target, elapsedMs: Date.now() - started, movement: result?.data?.scrollMovement, error: result?.error };
        console.log("Picker scroll receipt:", JSON.stringify(evidence));
        assert.ok(result?.ok && !receipt.isError, "Scoped file scroll failed: " + JSON.stringify(evidence));
        const before = pos.gaps[direction];
        snapshot = await observeUntil(sheet, s => {
          const next = filePosition(s, name);
          if (!next || (next.gaps[direction] > 0 && next.gaps[direction] >= before - 0.5)) return false;
          pos = next;
          return true;
        }, "File did not move toward the sheet after scoped scroll: " + JSON.stringify(evidence));
      } catch (error) {
        console.error("Picker scroll failed:", JSON.stringify({ ...target, elapsedMs: Date.now() - started, error: error.message }));
        await logScrollState(sheet.window_id, "after failure");
        throw error;
      }
      console.log("Picker after scroll:", JSON.stringify({ name, page, point: pos.point, frame: pos.frame }));
    }
    return { snapshot, file: pos.file, ref: elementRef(snapshot.elements, pos.file) };
  }
  async function clickFile(sheet, file, ref, name) {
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
      return await call("click", { ...sheet, element_index: ref });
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
    const beta = await revealFile(sheet, picker, "beta");
    const attachedID = (await oracle()).documents.B.attachedSheetID;
    assert.ok(attachedID > 0);
    assert.equal(openButton(beta.snapshot.elements).enabled, false, "Picker already allowed confirmation before choosing a file");
    let opened;
    if (beta.file.actions?.includes("AXOpen")) {
      const response = await call("perform_secondary_action", { ...sheet, element_index: beta.ref, action: "AXOpen" });
      // AppKit can dismiss an NSOpenPanel and deliver its URL despite returning -25205 from AXOpen.
      opened = "AXOpen " + receiptStatus(response, "beta AXOpen", [-25204, -25205]);
    } else {
      const response = await clickFile(sheet, beta.file, beta.ref, "beta");
      opened = "file selection " + receiptStatus(response, "Select beta");
    }
    let confirmation;
    const deadline = Date.now() + 8000;
    while (Date.now() < deadline) {
      const doc = (await oracle()).documents.B;
      if (doc.completions || !doc.panelRequested || !doc.sheetCount) break;
      assert.equal(doc.attachedSheetID, attachedID, "B's picker changed while checking the file action");
      const response = await call("get_app_state", sheet);
      if (response.structuredContent?.error?.code === "stale_sheet") break;
      if (response.structuredContent?.error?.code === "ambiguous_window") { await wait(150); continue; }
      assert.ok(response.structuredContent?.ok && !response.isError, JSON.stringify(response.structuredContent?.error));
      const elements = checkedSnapshot(response.structuredContent, sheet).snapshot.elements;
      const button = openButton(elements);
      if (button?.enabled === true) {
        const live = (await oracle()).documents.B;
        if (live.completions || !live.panelRequested || live.attachedSheetID !== attachedID) break;
        confirmation = receiptStatus(await call("click", { ...sheet, element_index: elementRef(elements, button) }), "Confirm beta");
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
    const pickerControls = s => Boolean(openButton(s.elements)) && Boolean(cancel(s));
    const secondPicker = await observeUntil(nextSheet, s => Boolean(fileControl(s.elements, "alpha")) && pickerControls(s),
      "Reopened picker did not expose alpha.txt, Open and Cancel");
    const alpha = await revealFile(nextSheet, secondPicker, "alpha");
    assert.equal(openButton(alpha.snapshot.elements).enabled, false, "Second picker already had a selection");
    const alphaSheetID = (await oracle()).documents.B.attachedSheetID;
    assert.ok(alphaSheetID > 0);
    const single = await clickFile(nextSheet, alpha.file, alpha.ref, "alpha");
    const error = single.structuredContent?.error;
    const refusedBeforeDispatch = single.isError && single.structuredContent?.ok === false &&
      error?.code === "unsupported_action" && error.retryable === false;
    let receipt;
    if (refusedBeforeDispatch) {
      receipt = "refused before dispatch";
    } else if (single.isError && single.structuredContent?.ok === false && error?.code === "accessibility_error" &&
        error.retryable === false && error.message.startsWith("The app accepted the selection but did not confirm the item as selected.")) {
      receipt = "accepted with unconfirmed selection";
    } else {
      receipt = receiptStatus(single, "Select alpha", [-25204, -25205, -25206, -25208]);
    }
    let current = await observeUntil(nextSheet, pickerControls, "Alpha click dismissed or replaced the original sheet");
    if (receipt === "acknowledged") {
      current = await observeUntil(nextSheet, s => openButton(s.elements)?.enabled === true, "Acknowledged click did not enable Open");
    } else if (!refusedBeforeDispatch && openButton(current.elements).enabled === false) {
      // Give an unacknowledged AppKit setter another turn, then inspect the original sheet again without replaying it.
      await wait(300);
      current = await observeUntil(nextSheet, pickerControls, "Could not verify the original sheet after uncertain selection");
    }
    const live = (await oracle()).documents.B;
    assert.equal(live.completions, 1, "Single click completed alpha's picker before confirmation");
    assert.equal(live.panelRequested, true);
    assert.equal(live.attachedSheetID, alphaSheetID, "B's original alpha picker was replaced");
    const confirmAlpha = openButton(current.elements);
    if (confirmAlpha.enabled === true) {
      assert.equal(refusedBeforeDispatch, false, "Open became enabled following a pre-dispatch refusal");
      const confirm = receiptStatus(await call("click", { ...nextSheet, element_index: elementRef(current.elements, confirmAlpha) }), "Confirm alpha");
      await assertOpened("alpha", 2);
      console.log("Alpha single click " + receipt + ". Confirmation " + confirm + " returned alpha.txt's exact URL and bytes.");
    } else {
      assert.equal(confirmAlpha.enabled, false, "Open has unknown availability after the alpha click");
      assert.notEqual(receipt, "acknowledged", "Acknowledged click left Open disabled");
      const cancelAlpha = cancel(current);
      assert.equal(cancelAlpha.enabled, true, "Cancel is unavailable on the verified original sheet");
      const cancelled = receiptStatus(await call("click", { ...nextSheet, element_index: elementRef(current.elements, cancelAlpha) }), "Cancel alpha");
      const state = await until(oracle, s => s.documents.B.completions === 2 && !s.documents.B.panelRequested, "Second picker remained open");
      assert.equal(state.documents.B.result.document, "B");
      assert.equal(state.documents.B.result.response, "cancel");
      assert.equal(state.documents.B.result.url, undefined);
      assert.equal(state.documents.B.result.contentsBase64, undefined);
      assert.equal(state.documents.A.openRequests, 0);
      console.log("Alpha single click " + receipt + ". Open remained disabled. Cancel " + cancelled + " returned without a file.");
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
