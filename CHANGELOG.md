# Changelog

## 0.5.0 (2 December 2026)

- Native snapshots batch Accessibility metadata and request bounded child lists. Large tables can show their visible rows and report omitted elements. Pass `max_elements` to `get_app_state` for a smaller snapshot. Element IDs and indices use the same traversal as actions. [Tool reference](./docs/tools.md)
- A reproducible macOS benchmark measures fresh and warm snapshots, validates the Accessibility tree and PNG, and records stalls in a 10,000-row AppKit table. [Benchmark protocol](https://github.com/TheGuyWithoutH/mac-computer-use/blob/v0.5.0/benchmarks/macos/README.md)

## 0.4.0 (2 December 2026)

- Use `list_windows` to select a specific document, including when two windows have the same title. Attached sheets have their own references so a file-picker action stays tied to its document. [Tool reference](./docs/tools.md#selecting-a-window-or-sheet)

## 0.3.0 (2 December 2026)

- Keep working in your foreground app with `MAC_USE_FOCUS_POLICY=background-only`. The native helper can inspect another app and set a writable field. Actions that need focus return `requires_foreground` before sending input. [Background mode](./BACKGROUND.md#background-only-mode)

## 0.2.0 (2 December 2026)

### Desktop control

- Native clicks and drags send input to the target process and window without moving the system pointer. A single left click on an element ID tries its primary Accessibility action first. Scrolls use the native scrollbar when available and report whether movement could be verified.
- The cursor follows the target across displays, rotates around the tip of its rounded shape, and fades between requests. Listing apps leaves the overlay alone.
- Window screenshots use one pixel per logical window point on both Retina and external displays. Stage Manager capture first tries to read the window without activation. If only a thumbnail remains, the result includes a warning.
- Keyboard shortcuts follow the active layout, including French AZERTY and Dvorak Command mappings. Typing sends literal Unicode to the target process and preserves the current selection. Focus can still briefly switch for actions that require activation.
- Snapshot text uses localized macOS role descriptions. Structured Accessibility roles, IDs, and action names remain available to clients.

### Installation and diagnostics

- Run `mac-use doctor` from a terminal or call `check_permissions` inside an MCP host. Both show which native helper has Accessibility and which has Screen Recording.
- Updates build a matched helper pair from the packaged Swift sources. A delayed exit from a previous helper no longer interrupts its replacement. Large screenshot responses are drained while the capture process writes them.
- Both `mac-use` and `mac-computer-use` are tested from outside the project directory after a fresh npm installation. Thanks to Nate Kettles for the original launcher fix.

[Changes since the previous published source revision](https://github.com/TheGuyWithoutH/mac-computer-use/compare/cfde2533edb2dff6c1d6400e0d7004c8258a9944...v0.2.0) · [Focus behavior by tool](./BACKGROUND.md)
