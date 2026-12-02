import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);
const targets = ["ComputerUseNativeHelper", "WindowCaptureHelper"] as const;

// npm archives normalize source mtimes. Key the pair by its inputs so a running
// server also keeps using the matching capture helper during an upgrade.
export async function prepareHelpers(sourceDir: string, cacheDir: string): Promise<string> {
  const digest = createHash("sha256").update(process.arch).update(os.release());
  const sources = await Promise.all(targets.map(async name => ({
    name, contents: await fs.readFile(path.join(sourceDir, name + ".swift")),
  })));
  for (const { name, contents } of sources) digest.update(name).update(contents);
  const buildDir = path.join(cacheDir, digest.digest("hex"));
  const executable = path.join(buildDir, targets[0]);
  try {
    await fs.access(executable, fs.constants.X_OK);
    return executable;
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
  }

  await fs.mkdir(cacheDir, { recursive: true });
  const staging = await fs.mkdtemp(path.join(cacheDir, "build-"));
  const moduleCache = path.join(cacheDir, "modules");
  try {
    for (const { name, contents } of sources) {
      const source = path.join(staging, name + ".swift");
      await fs.writeFile(source, contents);
      await execFileAsync("swiftc", [source, "-o", path.join(staging, name)], {
        env: { ...process.env, CLANG_MODULE_CACHE_PATH: moduleCache, SWIFT_MODULECACHE_PATH: moduleCache },
      });
      await fs.unlink(source);
    }
    try {
      await fs.rename(staging, buildDir);
    } catch (error) {
      const code = (error as NodeJS.ErrnoException).code;
      if (code !== "ENOTEMPTY" && code !== "EEXIST") throw error;
      // Another process completed and published the same pair first.
      await fs.access(executable, fs.constants.X_OK);
    }
    return executable;
  } finally {
    await fs.rm(staging, { recursive: true, force: true });
  }
}
