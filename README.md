# mac-use

Mac Use gives MCP clients a local way to read and control macOS apps. It pairs a window screenshot with its Accessibility tree. An agent can press a button by its element ID, set a text field, or send pointer and keyboard input when an app needs focus.

The project started by comparing the public behavior of Codex Computer Use with a separate implementation. The MCP server runs in Node and launches the Swift helpers included here. The native backend runs independently of Codex. [Original comparison and live probes](./COMPARE.md)

![Mac Use inspecting a macOS app](https://raw.githubusercontent.com/TheGuyWithoutH/mac-computer-use/main/docs/mac-computer-use-picture.png)

[Release history](./CHANGELOG.md)

## Quickstart

You need macOS 14 or later, Node.js 20 or later, and the Xcode Command Line Tools. The unsigned npm package builds its Swift helpers locally on first use. Run `xcode-select --install` if `xcrun --find swiftc` cannot locate the Swift compiler.

Install the package, then check permissions from the terminal you plan to use:

```bash
npm install -g mac-use
mac-use doctor
```

For a source install, start from a fresh clone:

```bash
git clone https://github.com/TheGuyWithoutH/mac-computer-use.git
cd mac-computer-use
npm ci
node bin/mac-use.js doctor
npm run smoke
```

The smoke test opens Calculator, lists apps and reads its accessibility tree and screenshot. To check a different app, run `npm run smoke -- TextEdit`.

## Permissions setup

The native helpers check two separate permissions in **System Settings > Privacy & Security**.

| Setting | What it enables |
| --- | --- |
| Accessibility | Read UI elements and interact with controls. |
| Screen Recording (or Screen & System Audio Recording) | Include a screenshot in the app state. |

1. Identify what starts the MCP server. For a shell, this is normally Terminal, iTerm or Warp. For a desktop MCP client, it can be Codex, Cursor or Claude Desktop. Enable the permissions for that host, or for the helper if macOS lists it separately.
2. Fully quit and reopen the host after changing permissions. Restart the MCP connection so it launches fresh helpers.
3. From a shell, run `mac-use doctor`. In a desktop MCP client, call `check_permissions` on the configured server. This runs the checks in that client's own launch context. A grant for Terminal does not establish whether Cursor or Codex has access.
4. Call `list_apps`, then `get_app_state` for an open, visible app such as Calculator. Look for accessibility elements and a screenshot before trying a click.

The doctor reports the effective permission and executable path for both helpers without requesting access or taking a screenshot. It exits with status 0 when both permissions are granted and 1 when either is missing or the check fails. If a helper fails to build, check `xcrun --find swiftc` and that the helper cache directory is writable.

## Run

Run `mac-use` to start the installed MCP stdio server, or `npm start` from a source checkout. A healthy server waits for the client on standard input. `npm run start:cli` selects the comparison backend. `check_permissions` is available on the default native backend.

## MCP Client Config

Use the packaged launcher:

```json
{
  "mcpServers": {
    "computer-use": {
      "command": "mac-use"
    }
  }
}
```

If you are running from a local checkout instead of a global install:

```json
{
  "mcpServers": {
    "computer-use": {
      "command": "node",
      "args": ["/absolute/path/to/mac-computer-use/bin/mac-use.js"]
    }
  }
}
```

## Keep working while the agent runs

Set `"env": { "MAC_USE_FOCUS_POLICY": "background-only" }` in the `computer-use` MCP server configuration. The native helper can inspect another app quietly and replace a writable field’s value. It declines clicks, keyboard input and other actions that can interrupt you. To use the mode for one call, pass `background_only: true`. [Supported operations](./BACKGROUND.md#background-only-mode)

## Try it with Calculator

Open Calculator and keep another app in front. Ask your MCP client to inspect Calculator, find a digit button in the returned Accessibility tree, and press that button once using its element ID. The next snapshot shows the display value and the window screenshot. This gives you an observable result and lets you see whether your original app kept focus. [How each tool handles focus](./BACKGROUND.md)

Screenshots use one image pixel per logical window point, including on Retina displays. Coordinate clicks and drags use the top-left of that image as their origin. Element bounds in structured Accessibility results use global screen coordinates.

## What It Does

The server implements the nine desktop tools observed in the original comparison:

- `list_apps`
- `get_app_state`
- `click`
- `drag`
- `type_text`
- `press_key`
- `set_value`
- `scroll`
- `perform_secondary_action`

Under the hood:

- the MCP server is a Node `stdio` process
- the native behavior lives in [`helper/ComputerUseNativeHelper.swift`](./helper/ComputerUseNativeHelper.swift)
- the Swift helper is compiled into `~/Library/Caches/mac-use` at runtime, or into `MAC_USE_CACHE_DIR` when that environment variable is set
- the helper handles accessibility inspection/actions, pointer/keyboard events, screenshots, and the visible second cursor overlay

In addition, the native backend exposes `check_permissions` to diagnose setup in the current MCP client.

## Tool Summary

### `list_apps`

Lists running apps and recent apps when metadata is available. The cursor overlay first appears when you inspect or act on a specific app.

Structured result includes:

- `name`
- `bundleId`
- `pid`
- `running`
- `frontmost`
- `visible`
- `lastUsed`
- `uses`

### `get_app_state`

Returns:

- app identity
- window title
- accessibility tree text
- structured elements
- screenshot artifact when available

Structured elements include fields such as:

- `index`
- `id`
- `role`
- `title`
- `description`
- `value`
- `focused`
- `settable`
- `actions`
- `bounds`

### `click`

Pass an element index or semantic ID for a single left click. The helper first tries the element’s primary Accessibility action. Coordinate clicks use pointer input. [Focus behavior for each tool](./BACKGROUND.md)

### `drag`

Native pointer drag between coordinates.

### `type_text`

Literal text input using native event synthesis.

### `press_key`

Native key press support for:

- printable keys
- common special keys
- modifier combinations such as `cmd+c`, `shift+tab`

### `set_value`

Direct AX value mutation for settable UI elements.

This is one of the strongest background-safe paths.

### `scroll`

Scrolls the nearest scroll area by the requested number of pages. The native helper uses Accessibility page controls or the scrollbar where available. When a custom control exposes no readable position, the result marks wheel delivery as unverified.

### `perform_secondary_action`

Executes AX actions such as:

- `Press`
- `Raise`
- `ShowMenu`

Accepts either:

- traversal index like `9`
- semantic element ID like `AllClear`

## Current Behavior

What already works:

- app listing
- app/window state snapshots with accessibility tree text
- screenshot artifacts in MCP responses
- semantic element IDs like `main`, `AllClear`, `Delete`
- background-first AX actions where macOS allows it
- pointer actions with focus restore
- a visible animated second cursor overlay
- cursor observability during state reads, app activation, text input, and pointer actions

For a window in the Stage Manager strip, `get_app_state` first tries to capture that window without activating it. It checks the frame against the window’s Accessibility dimensions and rejects an enlarged or padded thumbnail. If it cannot verify the frame, it tries to bring the window onto the current stage through WindowManager and restore the previous app. If the window stays thumbnail-sized, the response includes the available Accessibility tree and a warning. Bring the window onto the current stage and refresh to get a screenshot.

Current limitations:

- unsigned packaging, so this is not a mainstream one-click install yet
- exact bundled text/localization parity is incomplete
- background semantics are strongest for AX-backed actions; pointer/keyboard actions are still best-effort restore, not guaranteed true background control

## Example Result Shape

See:

- [`RESULT_SCHEMA.md`](./RESULT_SCHEMA.md)
- [`SPECS.md`](./SPECS.md)
- [`COMPARE.md`](./COMPARE.md)
- [`NOTES.md`](./NOTES.md)

## Development

Useful commands:

```bash
npm run build
npm run check
npm test
npm run smoke
npm run start:native
```

Main files:

- [`src/server.ts`](./src/server.ts)
- [`src/native-helper-backend.ts`](./src/native-helper-backend.ts)
- [`helper/ComputerUseNativeHelper.swift`](./helper/ComputerUseNativeHelper.swift)

## Troubleshooting

### The cursor appears but does not disappear

- restart the MCP host app after pulling new changes
- re-run a real pointer action like `click` or `scroll`
- verify you are using the default native-helper backend:

```bash
npm run start
```

### Actions fail or screenshots are missing

Run `check_permissions` inside the MCP client. A missing Accessibility grant can leave the tree empty. A missing Screen Recording grant can leave a valid tree without an image. Follow [Permissions setup](#permissions-setup) for the host that starts this client.

### `npm run smoke` fails on `get_app_state`

Try again with an app that is currently open and visible:

```bash
npm run smoke -- com.apple.calculator
```

or:

```bash
npm run smoke -- TextEdit
```

### Pointer actions work but do not feel fully background-safe

That is expected.

- AX-backed actions like `set_value` and some `perform_secondary_action` cases can stay background-first
- pointer and keyboard actions are still best-effort restore, not guaranteed true background control across all apps

## Native distribution

The current npm package builds the Swift helpers on the user's Mac. The next packaging step is a signed, notarized helper that users can install without the compiler. [Proposed distribution and migration plan](./docs/distribution.md)

## Testing

Run `npm run check`, `npm test` and `node scripts/test-packed.mjs` to typecheck, exercise the helper, and start both installed launchers from an unrelated directory. The hosted release workflow runs the desktop test on a disposable Mac. To reproduce it, use a disposable logged-in desktop with Accessibility and Screen Recording enabled. Run `npm run build` and `MAC_USE_DISPOSABLE_DESKTOP=1 node scripts/test-desktop.mjs`. The fixture sends real keystrokes to the active window and records exactly which document receives them.
