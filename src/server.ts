import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { createRequire } from "node:module";

import { CliComputerUseBackend } from "./cli-backend.js";
import { NativeHelperBackend } from "./native-helper-backend.js";
import type {
  ClickParams,
  ComputerUseBackend,
  DragParams,
  PerformSecondaryActionParams,
  PressKeyParams,
  ScrollParams,
  SetValueParams,
  TypeTextParams,
} from "./backend.js";
import type { ComputerUseToolResult } from "./contract.js";

function asContent(result: ComputerUseToolResult) {
  const content: Array<{ type: "text"; text: string } | { type: "image"; data: string; mimeType: string }> = [
    { type: "text", text: renderResultText(result) },
  ];

  if (result.ok && result.artifacts?.screenshotBase64 && result.artifacts.screenshotMimeType) {
    content.push({
      type: "image",
      data: result.artifacts.screenshotBase64,
      mimeType: result.artifacts.screenshotMimeType,
    });
  }

  return content;
}

function asStructuredContent(result: ComputerUseToolResult): Record<string, unknown> {
  return result as unknown as Record<string, unknown>;
}

function renderResultText(result: ComputerUseToolResult): string {
  if (!result.ok) {
    return result.error.message;
  }

  if (typeof result.meta.rawText === "string" && result.meta.rawText.length > 0) {
    return result.meta.rawText;
  }

  if (result.toolName === "list_apps") {
    const apps = Array.isArray(result.data?.apps) ? result.data.apps : [];
    return apps.length > 0 ? JSON.stringify(apps, null, 2) : "No apps found.";
  }

  if (result.toolName === "list_windows") {
    const windows = result.data?.windows;
    return Array.isArray(windows) && windows.length ? JSON.stringify(windows, null, 2) : "No windows found.";
  }

  return `${result.toolName} completed.`;
}

const focusPolicy = {
  background_only: z.boolean().optional().describe(
    "Require background-only execution. An action that needs foreground access returns requires_foreground. " +
    "The server can enforce this setting for all requests.",
  ),
};

const appTarget = {
  app: z.string(),
  window_id: z.number().int().min(1).max(0xffffffff).optional().describe("Exact windowId from list_windows."),
  sheet_ref: z.string().min(1).optional().describe("Attached sheet ref from this window's snapshot. Requires window_id."),
  ...focusPolicy,
};

function registerTools(server: McpServer, backend: ComputerUseBackend): void {
  if (backend instanceof NativeHelperBackend) {
    server.tool(
      "list_windows",
      "List windows of a running app and their IDs without activating them.",
      { app: z.string(), ...focusPolicy },
      { readOnlyHint: true, openWorldHint: false },
      async (params) => toolResponse(await backend.listWindows(params)),
    );
    server.tool(
      "check_permissions",
      "Check Accessibility and Screen Recording for the native helpers without prompting or capturing the screen.",
      focusPolicy,
      { readOnlyHint: true, openWorldHint: false },
      async (params) => toolResponse(await backend.checkPermissions(params)),
    );
  }

  server.tool(
    "list_apps",
    "List apps on this computer.",
    focusPolicy,
    async (params) => toolResponse(await backend.listApps(params)),
  );

  server.tool(
    "get_app_state",
    "Get the current app state and accessibility tree.",
    {
      ...appTarget,
      max_elements: z.number().int().min(1).max(400).optional()
        .describe("Maximum number of Accessibility elements to present. Defaults to 400."),
    },
    async (params) => toolResponse(await backend.getAppState(params)),
  );

  server.tool(
    "click",
    "Click an element by id or coordinates.",
    {
      ...appTarget,
      click_count: z.number().int().min(1).optional(),
      element_index: z.string().optional(),
      mouse_button: z.enum(["left", "right", "middle"]).optional(),
      x: z.number().optional(),
      y: z.number().optional(),
    },
    async (params: ClickParams) => toolResponse(await backend.click(params)),
  );

  server.tool(
    "drag",
    "Drag from one coordinate to another.",
    {
      ...appTarget,
      from_x: z.number(),
      from_y: z.number(),
      to_x: z.number(),
      to_y: z.number(),
    },
    async (params: DragParams) => toolResponse(await backend.drag(params)),
  );

  server.tool(
    "type_text",
    "Type literal text into an app.",
    {
      ...appTarget,
      text: z.string(),
    },
    async (params: TypeTextParams) => toolResponse(await backend.typeText(params)),
  );

  server.tool(
    "press_key",
    "Press a key or key combination in an app.",
    {
      ...appTarget,
      key: z.string(),
    },
    async (params: PressKeyParams) => toolResponse(await backend.pressKey(params)),
  );

  server.tool(
    "set_value",
    "Set the value of a settable UI element.",
    {
      ...appTarget,
      element_index: z.string(),
      value: z.string(),
    },
    async (params: SetValueParams) => toolResponse(await backend.setValue(params)),
  );

  server.tool(
    "scroll",
    "Scroll a UI element.",
    {
      ...appTarget,
      direction: z.string(),
      element_index: z.string(),
      pages: z.number().int().min(1).optional(),
    },
    async (params: ScrollParams) => toolResponse(await backend.scroll(params)),
  );

  server.tool(
    "perform_secondary_action",
    "Invoke a secondary accessibility action on an element.",
    {
      ...appTarget,
      action: z.string(),
      element_index: z.string(),
    },
    async (params: PerformSecondaryActionParams) => toolResponse(await backend.performSecondaryAction(params)),
  );
}

function toolResponse(result: ComputerUseToolResult) {
  return {
    content: asContent(result),
    structuredContent: asStructuredContent(result),
    ...(result.ok ? {} : { isError: true }),
  };
}

export function createServer(backend: ComputerUseBackend): McpServer {
  const server = new McpServer({
    name: "computer-use-clone",
    version: createRequire(import.meta.url)("../package.json").version,
  });

  registerTools(server, backend);
  return server;
}

export async function startServer(): Promise<void> {
  const backend =
    process.env.COMPUTER_USE_BACKEND === "cli"
      ? new CliComputerUseBackend()
      : new NativeHelperBackend();

  const server = createServer(backend);
  const transport = new StdioServerTransport();
  await server.connect(transport);
}

if (process.argv[1]?.endsWith("server.ts")) {
  startServer().catch((error) => {
    console.error(error);
    process.exit(1);
  });
}
