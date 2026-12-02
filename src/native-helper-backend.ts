import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";
import { fileURLToPath } from "node:url";

import type { ComputerUseToolResult } from "./contract.js";
import type {
  ClickParams,
  ComputerUseBackend,
  DragParams,
  GetAppStateParams,
  ListAppsParams,
  PerformSecondaryActionParams,
  PressKeyParams,
  ScrollParams,
  SetValueParams,
  TypeTextParams,
} from "./backend.js";
import type { HelperRequest, HelperResponse, HelperMethod } from "./helper-protocol.js";
import { prepareHelpers } from "./helper-cache.js";

const moduleDir = path.dirname(fileURLToPath(import.meta.url));
const packageRoot = path.resolve(moduleDir, "..");
const helperSourceDir = path.join(packageRoot, "helper");

function helperCachePath(): string {
  return process.env.MAC_USE_CACHE_DIR ?? path.join(os.homedir(), "Library", "Caches", "mac-use");
}

interface HelperSession {
  process: ChildProcessWithoutNullStreams;
  pending: Map<string, {
    resolve: (result: ComputerUseToolResult) => void;
    reject: (error: Error) => void;
  }>;
}

export class NativeHelperBackend implements ComputerUseBackend {
  private session: HelperSession | null = null;
  private closeGeneration = 0;
  private nextId = 0;
  private helperReady: Promise<string> | null = null;

  async checkPermissions(): Promise<ComputerUseToolResult> {
    return this.send("check_permissions", {});
  }

  async listApps(_params: ListAppsParams): Promise<ComputerUseToolResult> {
    return this.send("list_apps", {});
  }

  async getAppState(params: GetAppStateParams): Promise<ComputerUseToolResult> {
    return this.send("get_app_state", params as unknown as Record<string, unknown>);
  }

  async click(_params: ClickParams): Promise<ComputerUseToolResult> {
    return this.send("click", _params as unknown as Record<string, unknown>);
  }

  async drag(_params: DragParams): Promise<ComputerUseToolResult> {
    return this.send("drag", _params as unknown as Record<string, unknown>);
  }

  async typeText(_params: TypeTextParams): Promise<ComputerUseToolResult> {
    return this.send("type_text", _params as unknown as Record<string, unknown>);
  }

  async pressKey(_params: PressKeyParams): Promise<ComputerUseToolResult> {
    return this.send("press_key", _params as unknown as Record<string, unknown>);
  }

  async setValue(_params: SetValueParams): Promise<ComputerUseToolResult> {
    return this.send("set_value", _params as unknown as Record<string, unknown>);
  }

  async scroll(_params: ScrollParams): Promise<ComputerUseToolResult> {
    return this.send("scroll", _params as unknown as Record<string, unknown>);
  }

  async performSecondaryAction(_params: PerformSecondaryActionParams): Promise<ComputerUseToolResult> {
    return this.send("perform_secondary_action", _params as unknown as Record<string, unknown>);
  }

  close(): void {
    this.closeGeneration++;
    if (this.session) {
      this.endSession(this.session, new Error("Native helper was closed."));
    }
  }

  private async send(method: HelperMethod, params: Record<string, unknown>): Promise<ComputerUseToolResult> {
    const generation = this.closeGeneration;
    const helperBinary = await this.ensureHelperBinary();
    if (generation !== this.closeGeneration) throw new Error("Native helper was closed.");
    const session = this.ensureChild(helperBinary);
    const id = `req_${++this.nextId}`;
    const request: HelperRequest = { id, method, params };
    const line = JSON.stringify(request) + "\n";
    return new Promise<ComputerUseToolResult>((resolve, reject) => {
      session.pending.set(id, { resolve, reject });
      try {
        session.process.stdin.write(line, (error) => {
          if (error) this.endSession(session, error);
        });
      } catch (error) {
        this.endSession(session, error instanceof Error ? error : new Error(String(error)));
      }
    });
  }

  private ensureChild(helperBinary: string): HelperSession {
    if (this.session) return this.session;

    const child = spawn(helperBinary, [], {
      cwd: process.cwd(),
      stdio: ["pipe", "pipe", "pipe"],
      env: process.env,
    });

    const session: HelperSession = { process: child, pending: new Map() };
    this.session = session;
    const fail = (error: Error) => this.endSession(session, error);
    const stdout = readline.createInterface({ input: child.stdout });
    stdout.on("line", (line) => {
      if (!line.trim()) {
        return;
      }

      let parsed: HelperResponse;
      try {
        parsed = JSON.parse(line) as HelperResponse;
        if (!parsed || typeof parsed.id !== "string" || typeof parsed.ok !== "boolean") {
          throw new Error("Missing response ID or status.");
        }
      } catch (error) {
        fail(new Error(`Failed to parse native helper response: ${String(error)}`));
        return;
      }

      const pending = session.pending.get(parsed.id);
      if (!pending) {
        return;
      }
      session.pending.delete(parsed.id);

      if (parsed.result) {
        pending.resolve(parsed.result);
        return;
      }

      pending.reject(new Error(parsed.error ?? "Native helper request failed."));
    });

    let stderr = "";
    child.stderr.on("data", (chunk: Buffer | string) => {
      const text = chunk.toString();
      stderr += text;
    });

    child.on("error", fail);
    child.stdin.on("error", fail);
    stdout.on("error", fail);
    child.stderr.on("error", fail);
    const detach = () => {
      if (this.session === session) this.session = null;
    };
    // Buffered stdout can still resolve this process's final requests after exit.
    child.once("exit", detach);
    stdout.once("close", () => {
      const detail = stderr.trim();
      fail(new Error(`Native helper output closed.${detail ? " " + detail : ""}`));
    });
    child.once("close", (code, signal) => {
      const detail = stderr.trim();
      fail(new Error(`Native helper exited with ${signal ?? "code " + code}.${detail ? " " + detail : ""}`));
    });
    return session;
  }

  private async ensureHelperBinary(): Promise<string> {
    if (this.helperReady) {
      return this.helperReady;
    }

    this.helperReady = prepareHelpers(helperSourceDir, helperCachePath()).catch((error) => {
      this.helperReady = null;
      throw error;
    });

    return this.helperReady;
  }

  private endSession(session: HelperSession, error: Error): void {
    if (this.session === session) this.session = null;
    for (const request of session.pending.values()) request.reject(error);
    session.pending.clear();
    const child = session.process;
    if (!child.killed && child.exitCode === null && child.signalCode === null) child.kill();
  }
}
