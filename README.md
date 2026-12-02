# Mac Use

Let your coding agent use the Mac apps you already have open. It can read a window, find buttons and fields by name, and check the result of a click or edit. A second cursor shows where the agent is working while your own pointer stays in place.

<img src="https://raw.githubusercontent.com/TheGuyWithoutH/mac-computer-use/main/docs/mac-computer-use-picture.png" width="420" alt="The agent cursor beside the display in macOS Calculator">

## Connect your agent

You need macOS 14 or later, Node.js 20 or later, and the Xcode Command Line Tools. Mac Use builds its native helpers on first use. If `xcrun --find swiftc` fails, run `xcode-select --install` first.

```sh
npm install -g mac-use
```

Run the command for your MCP client, then reconnect it.

| Client | Command |
| --- | --- |
| Codex | `codex mcp add mac-use -- mac-use` |
| Claude Code | `claude mcp add --scope user mac-use -- mac-use` |

<details>
<summary>Other MCP clients</summary>

Add this to the client's MCP configuration. If a desktop client cannot find `mac-use`, use the full path printed by `command -v mac-use`.

```json
{
  "mcpServers": {
    "mac-use": { "command": "mac-use" }
  }
}
```

</details>

In **System Settings → Privacy & Security**, enable **Accessibility** for controls and **Screen Recording** for screenshots. Give access to the app that launches Mac Use, or the named helper if macOS lists it separately. Reopen the client and ask it to run `check_permissions`. For a terminal session, use `mac-use doctor`.

## Try it

Open Calculator and give your agent this task.

> Use Mac Use to clear Calculator, multiply 17 by 23, and read the result from the display.

You should see **391**. The agent can identify Calculator’s buttons from the Accessibility tree and verify the display against the window screenshot.

## Keep working in another app

Add `MAC_USE_FOCUS_POLICY=background-only` to the MCP server’s environment and reconnect. The agent can inspect another app and update a writable field. If it needs a click or keystroke, it stops before sending input. For a single request, use `background_only: true`. [Focus behavior by tool](./BACKGROUND.md)

[Tool reference](./docs/tools.md) · [Snapshot benchmark](https://github.com/TheGuyWithoutH/mac-computer-use/tree/main/benchmarks/macos) · [Changelog](./CHANGELOG.md) · [Report an issue](https://github.com/TheGuyWithoutH/mac-computer-use/issues)
