import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("exact AX/CG window matching rejects ambiguous siblings, stale refs and malformed IDs", {
  skip: process.platform !== "darwin",
}, async () => {
  const helper = await readFile(new URL("../helper/ComputerUseNativeHelper.swift", import.meta.url), "utf8");
  const fixture = String.raw`
let hitBounds = BoundsPayload(x: 268, y: 324, width: 800, height: 448)
let hitPoint = CGPoint(x: 885, y: 449)
func cgRow(_ pid: pid_t, _ id: UInt32, _ rect: CGRect, alpha: Double = 1) -> [String: Any] {
  [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowNumber as String: NSNumber(value: id),
   kCGWindowAlpha as String: NSNumber(value: alpha), kCGWindowBounds as String: rect.dictionaryRepresentation]
}
let panelBounds = CGRect(x: 268, y: 324, width: 800, height: 448)
let parentRow = cgRow(12, 28, CGRect(x: 460, y: 296, width: 415, height: 274))
let sheetRow = cgRow(12, 41, panelBounds)
let opaqueCover = cgRow(22, 45, CGRect(x: 870, y: 440, width: 40, height: 40))
let clearCover = cgRow(22, 45, CGRect(x: 870, y: 440, width: 40, height: 40), alpha: 0)
func hitSurface(_ rows: [[String: Any]], at p: CGPoint = hitPoint) -> UInt32? {
  try? sheetPointerSurface(rows, at: p, bounds: hitBounds, allowedOwners: [12], parentID: 28).windowID
}
precondition(hitSurface([clearCover, sheetRow, parentRow]) == 41)
precondition(hitSurface([opaqueCover, sheetRow, parentRow]) == nil)
precondition(hitSurface([sheetRow, cgRow(12, 42, panelBounds)]) == nil)
precondition(hitSurface([cgRow(22, 41, panelBounds)]) == nil)
precondition(hitSurface([cgRow(12, 28, panelBounds)]) == nil)
precondition(hitSurface([sheetRow], at: .zero) == nil)
for unsupported in [AXError.attributeUnsupported, .actionUnsupported, .notImplemented] {
  precondition(mayUseSheetPointer(unsupported, hasSheet: true, backgroundOnly: false))
  precondition(!mayUseSheetPointer(unsupported, hasSheet: false, backgroundOnly: false))
  precondition(!mayUseSheetPointer(unsupported, hasSheet: true, backgroundOnly: true))
}
for uncertain in [AXError.success, .failure, .cannotComplete, .invalidUIElement, .illegalArgument] {
  precondition(!mayUseSheetPointer(uncertain, hasSheet: true, backgroundOnly: false))
}

let unacknowledged = windowActionFailure(.cannotComplete, backgroundOnly: false)!
let uncertain = makeErrorResult(toolName: "click", code: unacknowledged.code, message: unacknowledged.message)
precondition(!uncertain.ok && uncertain.error?.code == "accessibility_error" && uncertain.error?.retryable == false)
precondition(unacknowledged.message.contains("-25204") && unacknowledged.message.contains("get_app_state"))
precondition(windowActionFailure(.success, backgroundOnly: false) == nil)
let fileActions = ["AXOpen", "AXConfirm", "AXShowMenu"]
precondition(scopedActionName("Open", advertised: fileActions) == "AXOpen")
precondition(scopedActionName("AXOpen", advertised: fileActions) == "AXOpen")
precondition(scopedActionName("Press", advertised: ["AXPress"]) == "AXPress")
precondition(scopedActionName("Open", advertised: ["AXOpen", "AXOPEN"]) == nil)
precondition(scopedActionName("Delete", advertised: fileActions) == nil)
for status in [AXError.attributeUnsupported, .actionUnsupported, .notImplemented] {
  let outcome = try selectionOutcome(status) { fatalError("Unsupported setters need no readback") }
  precondition(outcome == nil)
}
for status in [AXError.cannotComplete, .failure, .invalidUIElement, .illegalArgument] {
  let outcome = try selectionOutcome(status) { fatalError("An uncertain result must not replay selection") }
  precondition(outcome == status)
}
let success = try selectionOutcome(.success) { true }
precondition(success == .success)
do {
  _ = try selectionOutcome(.success) { false }
  fatalError("Unverified selection reported success")
} catch let error as WindowTargetError { precondition(error.code == "accessibility_error") }

// The hosted NSOpenPanel exposed two direct confirmation buttons after an AXSplitGroup.
func sheetChildOrder(parent: String, childRoles: [String]) -> [Int] {
  orderedSheetChildren(parent: parent, children: Array(childRoles.indices)) { childRoles[$0] }
}
let sheetRoles = ["AXSplitGroup", "AXStaticText", "AXGroup", "AXMenuButton", "AXButton", "AXButton"]
precondition(sheetChildOrder(parent: "AXSheet", childRoles: sheetRoles) == [1, 3, 4, 5, 0, 2])
precondition(sheetChildOrder(parent: "AXSplitGroup", childRoles: ["AXScrollArea", "AXSplitter", "AXSplitGroup"]) == [2, 0, 1])
precondition(sheetChildOrder(parent: "AXBrowser", childRoles: ["AXScrollArea", "AXScrollArea", "AXScrollArea"]) == [2, 1, 0])
precondition(sheetChildOrder(parent: "AXWindow", childRoles: sheetRoles) == Array(sheetRoles.indices))
// macOS 26 wrapped all directory columns in one scroll area. The confirmation
// controls were siblings of the browser branch inside a common split group.
struct TestNode {
  let role: String
  let name: String
  let children: [TestNode]
  init(_ role: String, _ name: String = "", _ children: [TestNode] = []) {
    self.role = role; self.name = name; self.children = children
  }
}
let oldFiles = (0..<120).map { number in
  TestNode("AXGroup", "", (0..<4).map { TestNode("AXTextField", "ancestor-\(number)-\($0)") })
}
let ancestorColumn = TestNode("AXScrollArea", "", [TestNode("AXList", "", oldFiles)])
let currentColumn = TestNode("AXScrollArea", "", [TestNode("AXList", "", [
  TestNode("AXGroup", "", [TestNode("AXTextField", "beta.txt")])])])
let wrapper = TestNode("AXScrollArea", "", [ancestorColumn, currentColumn])
let browserBranch = TestNode("AXSplitGroup", "", [TestNode("AXBrowser", "", [wrapper])])
let controls = TestNode("AXSplitGroup", "", [browserBranch, TestNode("AXButton", "Cancel"), TestNode("AXButton", "Open")])
let testSheet = TestNode("AXSheet", "", [controls])
func sample(_ sheetPolicy: Bool) -> [String] {
  var names: [String] = []
  typealias Visit = (node: TestNode, inBrowser: Bool)
  let first: Visit = (testSheet, false)
  traverseAXTree(root: first, shallowDepth: sheetPolicy ? 3 : nil, isFull: { names.count >= 400 }) { visit in
    let node = visit.node
    names.append(node.name)
    let inBrowser = visit.inBrowser || node.role == "AXBrowser"
    let children = sheetPolicy ? orderedSheetChildren(parent: node.role, inColumnBrowser: inBrowser, children: node.children) { $0.role } : node.children
    return children.map { ($0, inBrowser) }
  }
  return names
}
let scopedTree = sample(true), documentTree = sample(false)
precondition(scopedTree.count == 400 && scopedTree.contains("beta.txt") && scopedTree.prefix(10).contains("Open"))
precondition(scopedTree == sample(true)) // identical element IDs for observation and follow-up action
precondition(!documentTree.contains("beta.txt") && !documentTree.contains("Open"))

let b = BoundsPayload(x: 100, y: 120, width: 400, height: 300)
func window(_ id: CGWindowID, _ title: String?, dx: CGFloat = 0) -> WindowEntry {
  WindowEntry(pid: 12, windowID: id, ownerName: "Fixture", title: title,
    bounds: CGRect(x: b.x + dx, y: b.y, width: b.width, height: b.height))
}
let a = window(11, "A"), documentB = window(12, "B"), twin = window(13, "B")
let axA = AXWindowGeometry(bounds: b, title: "A"), axB = AXWindowGeometry(bounds: b, title: "B")
let anonymous = AXWindowGeometry(bounds: b, title: nil)
let matched = try exactAXWindowIndex(entry: documentB, siblings: [a, documentB], windows: [axA, axB])
precondition(matched == 1)
func ambiguous(_ entry: WindowEntry, _ siblings: [WindowEntry], _ windows: [AXWindowGeometry]) -> Bool {
  do { _ = try exactAXWindowIndex(entry: entry, siblings: siblings, windows: windows); return false }
  catch let error as WindowTargetError { return error.code == "ambiguous_window" } catch { return false }
}
precondition(ambiguous(documentB, [a, documentB], [axA]))
precondition(ambiguous(documentB, [documentB], [axB, axB]))
precondition(ambiguous(documentB, [documentB, twin], [axB]))
precondition(ambiguous(documentB, [a, documentB], [anonymous]))
precondition(ambiguous(window(12, "B", dx: 5), [documentB], [axB]))
do {
  _ = try exactAXWindowIndex(entry: window(12, "B", dx: 84), siblings: [documentB], windows: [axA, axB])
  fatalError("A window moving to fit its sheet must not borrow its old Accessibility geometry")
} catch let error as WindowTargetError {
  precondition(error.code == "ambiguous_window" && error.message.contains("0 of 2") && error.message.contains("0 had matching bounds"))
}
do {
  _ = try exactAXWindowIndex(entry: documentB, siblings: [documentB], windows: [axB, axB])
  fatalError("Identical Accessibility windows must remain ambiguous")
} catch let error as WindowTargetError {
  precondition(error.code == "ambiguous_window" && error.message.contains("matched 2 Accessibility windows"))
}
func scoped(_ method: String, _ p: [String: JSONValue]) -> String? {
  windowRequestResult(Request(id: "1", method: method, params: p))?.error?.code
}
for id in [JSONValue.bool(true), .number(0), .number(-1), .number(3.5), .number(4_294_967_296), .string("12")] {
  precondition(scoped("get_app_state", ["app": .string("fixture"), "window_id": id]) == "window_not_found")
}
precondition(scoped("get_app_state", ["app": .string("fixture"), "sheet_ref": .string("old")]) == "window_not_found")
precondition(scoped("click", ["app": .string("fixture"), "window_id": .number(12), "sheet_ref": .null]) == "stale_sheet")
precondition(scoped("click", ["window_id": .number(12), "background_only": .bool(true)]) == "requires_foreground")
precondition(scoped("get_app_state", ["app": .string("fixture")]) == nil)
print("passed")
exit(0)
`;
  const result = spawnSync("xcrun", ["swift", "-"], {
    input: fixture + helper, encoding: "utf8", timeout: 180_000,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), "passed");
});
