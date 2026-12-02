#!/usr/bin/env node

async function main(): Promise<void> {
  const command = process.argv[2];

  if (command === undefined || command === "server") {
    const { startServer } = await import("./server.js");
    await startServer();
    return;
  }

  if (command === "doctor") {
    const { NativeHelperBackend } = await import("./native-helper-backend.js");
    const backend = new NativeHelperBackend();
    try {
      const result = await backend.checkPermissions();
      if (!result.ok) {
        throw new Error(result.error.message);
      }
      console.log(result.meta.rawText);
      process.exitCode = result.data?.accessibility === true && result.data?.screenRecording === true ? 0 : 1;
    } finally {
      backend.close();
    }
    return;
  }

  if (command === "--help" || command === "-h" || command === "help") {
    printHelp();
    return;
  }

  console.error(`Unknown command: ${command}`);
  printHelp();
  process.exit(1);
}

function printHelp(): void {
  console.log(`mac-use

Usage:
  mac-use            Start the MCP stdio server
  mac-use server     Start the MCP stdio server
  mac-use doctor     Check native helper permissions in this launch context
  mac-use --help     Show this help

Environment:
  COMPUTER_USE_BACKEND=cli      Use the fallback CLI backend
  MAC_USE_FOCUS_POLICY=background-only  Require background-only execution for all requests
  MAC_USE_CACHE_DIR=<path>      Override the Swift helper build cache
`);
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
