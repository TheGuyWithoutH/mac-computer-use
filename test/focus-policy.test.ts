import assert from "node:assert/strict";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test, { type TestContext } from "node:test";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";

import type { ComputerUseBackend } from "../src/backend.js";
import { CliComputerUseBackend } from "../src/cli-backend.js";
import type { ComputerUseToolName, ComputerUseToolResult } from "../src/contract.js";
import { NativeHelperBackend } from "../src/native-helper-backend.js";
import { createServer } from "../src/server.js";

const tools: Record<ComputerUseToolName, Record<string, unknown>> = {
  check_permissions: {},
  list_apps: {},
  list_windows: { app: "fixture" },
  get_app_state: { app: "fixture" },
  click: { app: "fixture", x: 1, y: 2 },
  drag: { app: "fixture", from_x: 1, from_y: 2, to_x: 3, to_y: 4 },
  press_key: { app: "fixture", key: "a" },
  type_text: { app: "fixture", text: "test" },
  scroll: { app: "fixture", element_index: "1", direction: "down" },
  set_value: { app: "fixture", element_index: "1", value: "test" },
  perform_secondary_action: { app: "fixture", element_index: "1", action: "AXPress" },
};

async function connect(t: TestContext, backend: ComputerUseBackend) {
  const client = new Client({ name: "fixture", version: "1" });
  const server = createServer(backend);
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
  t.after(async () => { await client.close(); await server.close(); });
  return client;
}

function setEnv(t: TestContext, key: string, value?: string) {
  const previous = process.env[key];
  if (value === undefined) delete process.env[key];
  else process.env[key] = value;
  t.after(() => {
    if (previous === undefined) delete process.env[key];
    else process.env[key] = previous;
  });
}

for (const forced of [false, true]) {
  const mode = forced ? "with the server policy" : "with the request policy";

  test("MCP forwards every native request " + mode, async (t) => {
    setEnv(t, "MAC_USE_FOCUS_POLICY", forced ? "background-only" : undefined);
    const dir = await mkdtemp(path.join(os.tmpdir(), "mac-use-focus-policy-"));
    t.after(() => rm(dir, { recursive: true, force: true }));
    const helper = path.join(dir, "echo.mjs");
    await writeFile(helper, `#!${process.execPath}
import { createInterface } from "node:readline";
for await (const line of createInterface({ input: process.stdin })) {
  const { id, method, params } = JSON.parse(line);
  console.log(JSON.stringify({ id, ok: true, result: { ok: true, toolName: method,
    data: params, warnings: [], meta: { observedShape: "text" } } }));
}
`, { mode: 0o700 });
    const backend = new NativeHelperBackend();
    backend["ensureHelperBinary"] = async () => helper;
    t.after(() => backend.close());
    const client = await connect(t, backend);
    const inventory = await client.listTools();
    assert.deepEqual(inventory.tools.map(tool => tool.name).sort(), Object.keys(tools).sort());
    for (const tool of inventory.tools) {
      const schema = tool.inputSchema.properties?.background_only as { type?: string; description?: string } | undefined;
      assert.equal(schema?.type, "boolean", tool.name);
      assert.match(schema?.description ?? "", /requires_foreground/, tool.name);
      assert.ok(!tool.inputSchema.required?.includes("background_only"), tool.name);
      for (const requestFlag of [undefined, true, false]) {
        const params = { ...tools[tool.name as ComputerUseToolName] };
        if (Object.hasOwn(params, "app") && tool.name !== "list_windows") {
          Object.assign(params, { window_id: 41, sheet_ref: "fixture-sheet" });
        }
        if (tool.name === "get_app_state") Object.assign(params, { max_elements: 12 });
        if (requestFlag !== undefined) params.background_only = requestFlag;
        const response = await client.callTool({ name: tool.name, arguments: params });
        assert.ok(!response.isError, tool.name);
        const result = response.structuredContent as unknown as ComputerUseToolResult;
        assert.ok(result.ok);
        assert.deepEqual(result.data, forced ? { ...params, background_only: true } : params, tool.name);
      }
    }
  });

  test("CLI refuses all tools before executing macOS commands " + mode, async (t) => {
    setEnv(t, "MAC_USE_FOCUS_POLICY", forced ? "background-only" : undefined);
    setEnv(t, "PATH", ""); // A regression cannot look up osascript or screencapture.
    const client = await connect(t, new CliComputerUseBackend());
    for (const [name, args] of Object.entries(tools)) {
      if (name === "check_permissions" || name === "list_windows") continue; // Native-only tools.
      const response = await client.callTool({ name, arguments: { ...args, background_only: !forced } });
      const result = response.structuredContent as unknown as ComputerUseToolResult;
      assert.equal(response.isError, true, name);
      assert.equal(result.toolName, name);
      assert.ok(!result.ok);
      assert.equal(result.error.code, "requires_foreground", name);
      assert.equal(result.error.retryable, false, name);
    }
  });
}

test("explicit window and sheet requests never reach legacy CLI operations", async (t) => {
  setEnv(t, "MAC_USE_FOCUS_POLICY");
  setEnv(t, "PATH", "");
  const client = await connect(t, new CliComputerUseBackend());
  for (const [name, args] of Object.entries(tools)) {
    if (!Object.hasOwn(args, "app") || name === "list_windows") continue;
    for (const target of [{ window_id: 42 }, { sheet_ref: "old-ref" }]) {
      const response = await client.callTool({ name, arguments: { ...args, ...target } });
      const result = response.structuredContent as unknown as ComputerUseToolResult;
      assert.equal(response.isError, true, name);
      assert.ok(!result.ok);
      assert.equal(result.error.code, "unsupported_action", name);
    }
  }
});

test("an unknown focus policy fails during backend startup", (t) => {
  setEnv(t, "MAC_USE_FOCUS_POLICY", "backgroud-only");
  assert.throws(() => new NativeHelperBackend(), /MAC_USE_FOCUS_POLICY/);
  assert.throws(() => new CliComputerUseBackend(), /MAC_USE_FOCUS_POLICY/);
});

test("get_app_state bounds the optional native element limit", async (t) => {
  setEnv(t, "MAC_USE_FOCUS_POLICY");
  setEnv(t, "PATH", "");
  const client = await connect(t, new CliComputerUseBackend());
  const tool = (await client.listTools()).tools.find(tool => tool.name === "get_app_state")!;
  const limit = tool.inputSchema.properties!.max_elements as { type: string; minimum: number; maximum: number };
  assert.equal(limit.type, "integer");
  assert.equal(limit.minimum, 1);
  assert.equal(limit.maximum, 400);
  assert.ok(!tool.inputSchema.required?.includes("max_elements"));
  const response = await client.callTool({ name: "get_app_state", arguments: { app: "fixture", max_elements: 1 } });
  const result = response.structuredContent as unknown as ComputerUseToolResult;
  assert.ok(!result.ok);
  assert.equal(result.error.code, "unsupported_action");
});
