# What happens to focus

The native helper can read and act on many Accessibility (AX) elements while you use another app. Start with `get_app_state`. If the snapshot shows a button with ID `AllClear`, for example, call `click` with `{"app":"com.apple.calculator","element_index":"AllClear"}`. The helper asks that button to perform its primary action before considering a pointer click.

| Tool | What the native helper does |
| --- | --- |
| `list_apps` | Reads running apps and recent-use metadata. Listing apps leaves focus and the cursor overlay alone. |
| `get_app_state` | Reads the target window and its AX tree. For a Stage Manager thumbnail, it first tries a window-only capture without activation. If it cannot verify a full-size frame, it tries to bring the window onto the current stage, then restore the previous app. If only thumbnail-sized bounds are available, the snapshot carries a warning and omits the image. Action results include this same snapshot step. |
| `click` with an element | For a single left click, tries the selected element’s advertised `AXPress` or `AXPick` in the background. If the element lacks a primary action or explicitly rejects it as unsupported, the helper focuses the app and clicks the element’s bounds. A disabled, missing, or ambiguous element returns an error. |
| `set_value` | Writes the element’s AX value in the background, then retries with focus if the write fails. This replaces the whole value. |
| `perform_secondary_action` | Tries the named AX action in the background. On an unsupported `Press` or `ShowMenu`, it retries with focus. `Press` can fall back to a pointer click. `Raise` explicitly brings the app forward and leaves it there. |
| Coordinate clicks, right clicks, multiple clicks, `drag` | Bring the target app forward, check its window and focus, then send events directly to that process and window. The overlay shows the location. The helper leaves the system pointer in place. |
| `scroll` | Uses the scroll area’s Accessibility page controls or a writable scrollbar in the background. If these are unavailable, sends a wheel event to the focused target window. The result records whether movement could be verified. |
| `type_text`, `press_key` | Wait for the target to take focus and send key events to its process ID. Typing preserves the current selection and inserts literal Unicode text into the active control. Printable shortcuts such as `cmd+a` use the target’s active keyboard layout, including layouts with a separate Command mapping. Use `set_value` when replacing all of a settable field’s contents is appropriate. |

If an AX action or a foreground fallback activates the target, the helper tries to restore the prior app. It checks again after the refreshed snapshot and leaves other foreground apps alone. The target app can also open a window or change focus in response to an AX action. Treat window movement, menu tracking, and keyboard shortcuts as app-specific.

## Background-only mode

Set `MAC_USE_FOCUS_POLICY=background-only` in the MCP server environment, then reconnect. Calls can also opt in individually with `background_only: true`. The server setting applies to every call, including the snapshot returned after an edit.

- List apps, check permissions, or call `get_app_state` without showing the helper cursor or bringing a window onto the current stage. An unavailable screenshot can leave you with just the Accessibility tree.
- Use `set_value` on a writable Accessibility field in another app to replace its entire value. Mac Use attempts one direct write. A third-party app controls how it responds to that write.
- Clicks, keyboard input, drags, scrolling, named actions and writes to the foreground app return `requires_foreground` before input. The AppleScript backend declines background-only requests.

### Working in a second window

In the hosted AppKit trial, the fixture created a second document behind the first and restored its frame exactly after moving it. Typing stayed in the foreground editor. An app-only request still selected the original document, so Mac Use declined the second field reference. Bringing the second document forward redirected typing into it. [Desktop test results](https://github.com/TheGuyWithoutH/mac-computer-use/actions/runs/46976584070)

## Choosing and verifying a target

Use the `id` or `index` returned in the latest snapshot. The helper resolves it against the current AX tree for each action. Digit-only references select a traversal index. Refresh after a window, sheet, or menu changes because indices and generated IDs can move.

A control that reads the system mouse position or tracks system-wide button state can ignore a process-addressed event. Check the returned snapshot to see whether the click, scroll, or drag took effect.

Mac Use checks the window bounds again after asking Stage Manager to reveal a thumbnail. The Stages project observed WindowManager returning success for both `AXAddToStage` and `AXPress` while the window stayed in the strip. [Stages test notes](https://github.com/Creative-Oak/stages/blob/2a6b34cd18d0c79c50b97efed7d9238f05b620bd/NOTES.md#L126-L139)

Some apps expose controls they cannot reliably operate in the background. A contributor reported Cocoa controls accepting `AXPress` and `AXShowMenu`, and Chromium ignoring some actions when its window was inactive. Check the returned state for the intended change before retrying. A timeout leaves delivery uncertain, so the helper stops an indexed click without replaying a pointer event. [Field report in issue 2](https://github.com/TheGuyWithoutH/mac-computer-use/issues/2#issuecomment-4293862201)

The optional CLI backend (`COMPUTER_USE_BACKEND=cli`) uses AppleScript. Its coordinate click uses System Events and can move the system pointer. Use the default native backend for pointer isolation.
