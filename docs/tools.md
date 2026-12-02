# Mac Use tool reference

Call `list_apps` to find a running app, then pass its bundle ID or app name to `get_app_state`. The native backend returns the selected window’s Accessibility (AX) tree and a PNG when capture is available. Use that snapshot to choose an element or a point.

For a shorter native snapshot, pass `max_elements` from 1 to 400 (default 400). The limit applies to the Accessibility tree. Returned IDs and indices use the normal traversal order. A warning identifies omitted elements. Large tables can show the current visible rows, so refresh references after scrolling.

## Tools

Every tool accepts an optional boolean `background_only`. Setting `MAC_USE_FOCUS_POLICY=background-only` on the server enforces it for all calls, including the snapshot after an edit. A request cannot override that setting. In the table, `?` marks an optional argument. App names, bundle IDs, element references, text, keys, actions and directions are strings. [Focus behavior](../BACKGROUND.md)

| Tool | Arguments | Default native behavior | Background-only mode |
| --- | --- | --- | --- |
| `check_permissions` | None | Reads the helpers’ Accessibility and Screen Recording grants without prompting. Check the booleans in `data.accessibility` and `data.screenRecording`. | Supported |
| `list_apps` | None | Returns running apps and available recent-use metadata in `data.apps`. Leaves focus and the cursor overlay alone. | Supported |
| `list_windows` | `app` | Lists window IDs, titles and bounds for one running app. | Supported |
| `get_app_state` | `app`, optional `max_elements` | Returns the AX tree, window title and optional PNG. A window in the Stage Manager strip may be brought onto the current stage for capture. | Reads without showing the overlay or revealing the window. An image may be unavailable. |
| `click` | `app`, `element_index?`, `x?`, `y?`, `mouse_button?`, `click_count?` | Supply an element reference or both coordinates. A single left click tries the element’s AX primary action first. Pointer clicks focus the target. Buttons are `left` (default), `right` or `middle`. Count is a positive integer, default `1`. | Returns `requires_foreground` |
| `drag` | `app`, `from_x`, `from_y`, `to_x`, `to_y` | Sends a left-button drag between two points inside the target window. | Returns `requires_foreground` |
| `type_text` | `app`, `text` | Inserts literal Unicode text at the active insertion point, replacing any selected text. | Returns `requires_foreground` |
| `press_key` | `app`, `key` | Sends a key or `+`-separated chord such as `return`, `left`, `cmd+a` or `cmd+shift+s`. Printable shortcuts use the target’s keyboard layout. | Returns `requires_foreground` |
| `set_value` | `app`, `element_index`, `value` | Replaces the whole AX value of a writable field. Can retry with focus. | Attempts one direct write to a verified writable field in a background app. |
| `scroll` | `app`, `element_index`, `direction`, `pages?` | Targets the element’s scroll area. Direction is `up`, `down`, `left` or `right`. Pages is a positive integer, default `1`. Check `data.scrollMovement` for `verified`, `at_boundary` or `unverified`. | Returns `requires_foreground` |
| `perform_secondary_action` | `app`, `element_index`, `action` | Invokes a named AX action from the element’s `actions` list. `Raise` explicitly brings the target forward and leaves it there. | Returns `requires_foreground` |

## Selecting a window or sheet

Call `list_windows` with the app’s bundle ID. Pass the chosen `windowId` as `window_id` in `get_app_state` and in each action on that document. The native helper can read the selected window, click an element by reference and set a writable field. It refuses a scoped operation when it cannot verify the recipient. The CLI backend requires app-only calls.

If the snapshot lists an attached sheet, pass its `ref` as `sheet_ref` with the same `window_id`. Read the sheet’s tree to find the filename. If the file advertises `AXOpen`, pass it to `perform_secondary_action`. Inspect the document afterward. A picker can deliver the file even when macOS reports an error. If the sheet remains open with the intended file selected, click its enabled Open button. A reopened picker has a new sheet reference.

In column view, the tree shows files in the current folder and the selected path through earlier columns. A file can still be offscreen. Pass its reference, `window_id`, and `sheet_ref` to `scroll` with direction `right` or `left`. Check the file’s new bounds in the sheet before clicking.

## Targeting elements and points

- **Element references.** Pass the `id` or string `index` from `snapshot.elements` as `element_index`. A digits-only string selects a traversal index. Refresh after the window, sheet or menu changes. A semantic ID must match a single element in the current tree.
- **Native coordinates.** Use numeric pixel positions in the returned window PNG, measured right and down from its top-left corner. Click and drag use the same convention, including on secondary displays. AX element `bounds` use desktop coordinates. To act on an element from the tree, pass its reference directly.
- **AppleScript fallback.** With `COMPUTER_USE_BACKEND=cli`, the available operations are running-app inventory, minimal app state with a desktop screenshot, a single left click at desktop coordinates, literal text and key input. Its click can move the system pointer. The fallback omits `check_permissions` and rejects background-only calls.

## Example calls

With Calculator open, inspect its window while continuing to work in another app. This JSON is the `params` object for an MCP `tools/call` request.

```json
{
  "name": "get_app_state",
  "arguments": { "app": "com.apple.calculator", "background_only": true }
}
```

If the returned tree lists an enabled Clear button with ID `AllClear`, this call presses it in the default mode. Use the reference from your own snapshot if it differs.

```json
{
  "name": "click",
  "arguments": { "app": "com.apple.calculator", "element_index": "AllClear" }
}
```

## Reading results

Read `structuredContent.ok` and `warnings`. Successful native actions normally return refreshed state. Check the changed field, display or scroll position when the effect matters. A completed permission check can return `ok: true` with a missing grant.

A tool failure sets MCP `isError: true` and returns `error.code`, `error.message` and `error.retryable`. For `app_not_found`, check the running app reference. For `invalid_element`, refresh the tree. `requires_foreground` means the background-only policy declined the operation. `permission_denied`, `unsupported_action`, `accessibility_error` and `internal_error` include a message describing the failure. If input may have been partially delivered, inspect the target before retrying. [Result schema](../RESULT_SCHEMA.md)
