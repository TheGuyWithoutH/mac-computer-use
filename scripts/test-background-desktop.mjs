import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";
import path from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";

export async function testBackgroundDesktop({ root, tmp, baseId, launch, until, status, run, closeOtherBackend }) {
  const binary = "background-desktop";
  const probe = path.join(tmp, binary);
  await run("swiftc", [path.join(root, "test/fixtures/BackgroundDesktop.swift"), "-o", probe]);
  const transport = new StdioClientTransport({ command: process.execPath, args: [path.join(root, "dist/cli.js"), "server"],
    env: { ...process.env, COMPUTER_USE_BACKEND: "native" }, stderr: "inherit" });
  const client = new Client({ name: "hosted-background-acceptance", version: "1" });
  const targetID = baseId + "-background", witnessID = baseId + "-typing";
  const target = () => status(targetID), witness = () => status(witnessID);
  async function call(name, args = {}) {
    const response = await client.callTool({ name, arguments: { background_only: true, ...args } });
    assert.ok(response.structuredContent, name + " missing a structured outcome");
    return response;
  }
  async function snapshot(name, args) {
    const response = await call(name, args);
    assert.ok(!response.isError && response.structuredContent.ok, name + ": " + JSON.stringify(response.structuredContent.error));
    const hasPNG = result => result.content.some(item => item.type === "image" && item.mimeType === "image/png" &&
      Buffer.from(item.data, "base64").subarray(1, 4).toString() === "PNG");
    if (!hasPNG(response)) {
      const evidence = result => ({
        windowId: result.structuredContent.snapshot?.windowId ?? null,
        warnings: result.structuredContent.warnings, error: result.structuredContent.error, png: hasPNG(result),
      });
      const original = evidence(response);
      // A fresh read distinguishes a transient capture failure without repeating a write.
      const readAgain = async () => evidence(await call("get_app_state", { app: args.app }));
      const nextRead = name === "set_value" ? await readAgain() : undefined;
      let afterOtherBackendClosed;
      if (nextRead && !nextRead.png) {
        closeOtherBackend();
        afterOtherBackendClosed = await readAgain();
      }
      assert.fail(name + " missing window PNG: " + JSON.stringify({ original, nextRead, afterOtherBackendClosed }));
    }
    return response.structuredContent.snapshot;
  }
  async function refused(name, args) {
    const response = await call(name, args);
    assert.equal(response.isError, true, name + " should refuse before dispatch");
    assert.equal(response.structuredContent.error?.code, "requires_foreground", name);
  }
  async function command(child, read, name) {
    const previous = (await read()).commands;
    child.stdin.write(name + "\n");
    return until(read, s => s.commands > previous, "Fixture did not finish " + name);
  }
  await client.connect(transport);
  try {
    const check = (await call("check_permissions")).structuredContent;
    assert.ok(check.ok && check.data.accessibility && check.data.screenRecording, "MCP helper lacks desktop test grants");
    const { stdout } = await run("pgrep", ["-P", String(transport.pid), "-f", "ComputerUseNativeHelper"]);
    const helperPID = stdout.trim();
    assert.match(helperPID, /^\d+$/);
    const targetApp = await launch(targetID, [helperPID], binary);
    await refused("set_value", { app: targetID, element_index: "primaryField", value: "bad" });
    assert.equal((await target()).primaryText, "original");
    const witnessApp = await launch(witnessID, [helperPID, "--foreground-witness"], binary);
    await until(target, s => !s.active && s.front === witnessID, "Target stayed frontmost");
    await until(witness, s => s.active && s.selectionStart === 1 && s.selectionLength === 0, "Witness editor not ready");

    let typingTrial = 0;
    async function whileTyping(label, work) {
      const before = await witness();
      const stop = path.join(tmp, "stop-typing-" + (++typingTrial));
      // Observe a rejection immediately; preserve the diagnostic until the keyboard probe is joined.
      const keyboard = run(probe, ["--keyboard", String(targetApp.pid), String(witnessApp.pid), stop])
        .then(result => ({ sent: result.stdout.trim(), evidence: result.stderr.trim() }), error => ({ error }));
      try {
        await until(witness, s => s.primaryText.length >= before.primaryText.length + 2, "Witness did not receive the first typing sentinels");
        await work();
      } finally {
        await writeFile(stop, "stop");
        const output = await keyboard;
        if (output.error) throw new Error(label + ": " + output.error.message, { cause: output.error });
        console.log(label + ": keyboard posted " + output.sent.length + " test keys. " + output.evidence);
      }
      return (await keyboard).sent;
    }

    async function moveAndRestore(title, key) {
      const originalFrame = (await target())[key];
      const [x, y, width, height] = originalFrame;
      const move = (a, b) => run(probe, ["--move", String(targetApp.pid), title, String(a), String(b)]);
      let movedFrame, restoredFrame;
      try {
        await move(x + 32, y + 24);
        const moved = await until(target, s => s[key][0] === x + 32 && s[key][1] === y + 24,
          "AppKit missed the cross-process AX move of " + title);
        movedFrame = moved[key];
        assert.deepEqual(movedFrame, [x + 32, y + 24, width, height]);
      } finally {
        await move(x, y);
        const restored = await until(target, s => JSON.stringify(s[key]) === JSON.stringify(originalFrame),
          "AppKit readback differs from the original frame of " + title);
        restoredFrame = restored[key];
      }
      return { originalFrame, movedFrame, restoredFrame };
    }

    // Exercise three independent capabilities. A policy refusal must not hide
    // whether the runner can deliver real keys or move the two fixture windows.
    const calibrations = [
      ["OS-routed keyboard", async () => {
        const sent = await whileTyping("Keyboard calibration", async () => {});
        await until(witness, s => s.primaryText === "A" + sent + "|Z" && s.selectionStart === sent.length + 1 &&
          s.selectionLength === 0, "Keyboard calibration lost input or moved the insertion point");
      }],
      ["Cross-process AX window movement", () => moveAndRestore("Original document", "primaryFrame")],
      ["Native background set_value", async () => {
        await snapshot("set_value", { app: targetID, element_index: "primaryField", value: "write preflight" });
        await until(target, s => s.primaryText === "write preflight" && s.front === witnessID, "Native background write preflight failed");
        await snapshot("set_value", { app: targetID, element_index: "primaryField", value: "original" });
        await until(target, s => s.primaryText === "original" && s.front === witnessID, "Native background write restore failed");
      }],
    ];
    const failures = [];
    for (const [label, calibrate] of calibrations) {
      try {
        const evidence = await calibrate();
        console.log(label + " calibration passed." + (evidence ? " " + JSON.stringify(evidence) : ""));
      } catch (error) {
        console.error(label + " calibration failed: " + error.message);
        failures.push(error);
      }
    }
    if (failures.length) throw new AggregateError(failures, "Disposable desktop calibration failed");

    const initialTarget = await target(), initialWitness = await witness();
    const strictText = "background AX write";
    const sent = await whileTyping("Strict MCP", async () => {
      const inventory = (await call("list_apps")).structuredContent;
      assert.ok(inventory.ok && inventory.data.apps.some(item => item.bundleId === targetID));
      const observed = await snapshot("get_app_state", { app: targetID });
      const textField = observed.elements.find(element => element.id === "primaryField");
      assert.ok(textField && textField.value === "original", "Strict observation returned the wrong editor");
      const written = await snapshot("set_value", { app: targetID, element_index: textField.id, value: strictText });
      assert.equal(written.elements.find(e => e.id === textField.id)?.value, strictText);
      const refreshed = await snapshot("get_app_state", { app: targetID });
      assert.equal(refreshed.elements.find(e => e.id === textField.id)?.value, strictText);
      await until(target, s => s.primaryText === strictText, "Fixture did not observe the strict AX write");
      for (const [name, args] of [
        ["click", { x: 45, y: 60 }], ["click", { element_index: textField.id }],
        ["drag", { from_x: 40, from_y: 40, to_x: 70, to_y: 40 }],
        ["press_key", { key: "cmd+a" }], ["type_text", { text: "bad" }],
        ["scroll", { element_index: textField.id, direction: "down", pages: 1 }],
        ["perform_secondary_action", { element_index: textField.id, action: "Raise" }],
      ]) await refused(name, { app: targetID, ...args });
    });
    const insertion = initialWitness.selectionStart;
    const expectedText = initialWitness.primaryText.slice(0, insertion) + sent + initialWitness.primaryText.slice(insertion);
    const edited = await until(witness, s => s.primaryText === expectedText, "Foreground typing was lost, duplicated or redirected");
    const strictTarget = await target();
    assert.equal(edited.selectionStart, insertion + sent.length);
    assert.equal(edited.selectionLength, 0);
    assert.equal(strictTarget.activations, initialTarget.activations, "Background target briefly activated");
    assert.equal(edited.deactivations, initialWitness.deactivations, "Foreground witness lost focus");
    assert.equal(strictTarget.front, witnessID);
    assert.equal(strictTarget.primaryText, strictText);
    assert.equal(strictTarget.overlaySamples, 0, "Strict operations presented a cursor overlay");
    assert.ok(strictTarget.pointerTravel <= 1 && edited.pointerTravel <= 1, "System pointer moved during strict operations");
    console.log(`Strict MCP read, AX write, refresh and refusals preserved all ${sent.length} foreground keystrokes, the caret and app focus.`);

    // The product selects an app rather than a specific document. Measure what a second
    // same-login window buys without assuming the back window becomes the AX target.
    let activeTitle, writeOutcome, originalFrame, movedFrame, restoredFrame;
    const quietBefore = await witness();
    const quietKeys = await whileTyping("Second document behind", async () => {
      const created = await command(targetApp, target, "create-behind");
      assert.equal(created.secondaryFrame.length, 4);
      const state = await snapshot("get_app_state", { app: targetID });
      activeTitle = state.windowTitle;
      const set = (await call("set_value", { app: targetID, element_index: "secondaryField", value: "agent work" })).structuredContent;
      writeOutcome = set.ok ? "updated" : set.error.code;
      if (set.ok) await until(target, s => s.secondaryText === "agent work", "Second-document write reported success without effect");
      ({ originalFrame, movedFrame, restoredFrame } = await moveAndRestore("Agent document", "secondaryFrame"));
    });
    const afterQuiet = await witness(), targetAfterQuiet = await target();
    assert.deepEqual(targetAfterQuiet.primaryFrame, strictTarget.primaryFrame, "Original document moved");
    assert.equal(targetAfterQuiet.primaryText, strictText, "Original document was edited by the secondary-field request");
    const quietExpected = quietBefore.primaryText.slice(0, quietBefore.selectionStart) + quietKeys + quietBefore.primaryText.slice(quietBefore.selectionStart);
    const quietResult = { windowSelectedByMCP: activeTitle, secondFieldWrite: writeOutcome,
      foregroundLostFocus: afterQuiet.deactivations !== quietBefore.deactivations,
      targetActivated: targetAfterQuiet.activations !== strictTarget.activations,
      allKeysStayedInWitness: afterQuiet.primaryText === quietExpected,
      originalFrame, movedFrame, restoredFrame };
    console.log("Second document created behind the original: " + JSON.stringify(quietResult));

    // A normal foreground document is a negative control for the isolation claim:
    // the same independent keyboard source must demonstrably reach the other editor.
    await command(witnessApp, witness, "front-primary");
    await until(witness, s => s.active && s.selectionStart >= 0, "Witness did not resume editing");
    const beforeFront = await witness(), secondText = (await target()).secondaryText;
    await whileTyping("Second document in front", async () => {
      await command(targetApp, target, "front-secondary");
      await until(target, s => s.active && s.keyWindow === "Agent document" && s.secondaryText !== secondText,
        "Negative control failed to observe typing redirected into the second document");
    });
    assert.ok((await witness()).deactivations > beforeFront.deactivations, "Activation observer missed the negative control");
    await command(witnessApp, witness, "front-primary");
    await until(witness, s => s.front === witnessID && s.active, "Could not restore foreground app");
    assert.deepEqual((await target()).secondaryFrame, originalFrame);
    console.log("Bringing the second document forward redirected typing; restoring the witness returned focus. Both original window frames match.");
  } finally {
    await client.close();
  }
}
