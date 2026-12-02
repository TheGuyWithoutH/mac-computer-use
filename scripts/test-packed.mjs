import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdtemp, mkdir, readFile, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";

const run = promisify(execFile);
const root = fileURLToPath(new URL("../", import.meta.url));
const pkg = JSON.parse(await readFile(path.join(root, "package.json"), "utf8"));
const temp = await mkdtemp(path.join(os.tmpdir(), "mac-use-pack-"));
const emptyCwd = path.join(temp, "unrelated-directory");
const install = path.join(temp, "install");
const env = { ...process.env, MAC_USE_CACHE_DIR: path.join(temp, "helper-cache") };
delete env.COMPUTER_USE_BACKEND;
try {
  await mkdir(emptyCwd);
  await run("npm", ["pack", "--pack-destination", temp], { cwd: root });
  const tarball = path.join(temp, pkg.name + "-" + pkg.version + ".tgz");
  await run("npm", ["install", "--prefix", install, "--no-fund", "--no-audit", "--ignore-scripts", tarball], { cwd: emptyCwd });
  const changelog = await readFile(path.join(install, "node_modules", pkg.name, "CHANGELOG.md"), "utf8");
  assert.ok(changelog.includes("## " + pkg.version + " ("), "Installed changelog lacks this version");
  const readme = await readFile(path.join(install, "node_modules", pkg.name, "README.md"), "utf8");
  for (const match of readme.matchAll(/\]\((\.\/[^)#]+)(?:#[^)]*)?\)/g)) {
    await readFile(path.join(install, "node_modules", pkg.name, match[1]));
  }
  for (const name of Object.keys(pkg.bin)) {
    const command = path.join(install, "node_modules", ".bin", name);
    const { stdout } = await run(command, ["--help"], { cwd: emptyCwd, env });
    assert.match(stdout, /mac-use/);
    const transport = new StdioClientTransport({ command, cwd: emptyCwd, env, stderr: "inherit" });
    const client = new Client({ name: "packed-install-test", version: "1" });
    try {
      await client.connect(transport);
      assert.equal(client.getServerVersion()?.version, pkg.version);
      const { tools } = await client.listTools();
      assert.deepEqual(tools.map(tool => tool.name).sort(), [
        "check_permissions", "click", "drag", "get_app_state", "list_apps", "list_windows", "perform_secondary_action",
        "press_key", "scroll", "set_value", "type_text",
      ]);
      const check = await client.callTool({ name: "check_permissions", arguments: {} }, undefined, { timeout: 180000 });
      assert.ok(!check.isError, JSON.stringify(check.content));
      assert.equal(check.structuredContent?.ok, true);
      const grants = check.structuredContent.data;
      assert.equal(typeof grants?.accessibility, "boolean");
      assert.equal(typeof grants?.screenRecording, "boolean");
      const miss = await client.callTool({ name: "get_app_state", arguments: { app: "org.example.mac-use-test.missing" } });
      assert.equal(miss.isError, true);
      assert.equal(miss.structuredContent?.error?.code, "app_not_found");
    } finally {
      await client.close();
    }
    console.log(name + " initialized, listed tools and checked native permissions from an unrelated directory.");
  }
} finally {
  await rm(temp, { recursive: true, force: true });
}
