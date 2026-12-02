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
// On macOS 26 the last column of an actual open panel placed beta.txt at x=2334,
// while each individual column was narrower than the visible sheet viewport.
let scroller = BoundsPayload(x: 324, y: 257, width: 700, height: 300)
let sheetFrame = BoundsPayload(x: 144, y: 182, width: 880, height: 448)
let browserColumns = (0..<10).map { BoundsPayload(x: 324 + Double($0 * 230), y: 257, width: 230, height: 300) }
func position(_ axis: ScrollDirection, _ before: Double, pages: Int = 1, contents: [BoundsPayload] = browserColumns) -> Double? {
  sheetScrollPosition(area: scroller, sheet: sheetFrame, contents: contents, before: before, range: 0...1, axis: axis, pages: pages)
}
precondition(position(.right, 0) == 700.0 / 1600)
precondition(position(.right, 0, pages: 3) == 1)
precondition(position(.left, 1) == 1 - 700.0 / 1600)
precondition(position(.up, 0.5) == nil) // A horizontal column layout supplies no vertical range.
precondition(position(.down, 0.5, contents: [BoundsPayload(x: 324, y: 257, width: 230, height: 1500)]) == 0.75)
precondition(position(.right, 0, contents: []) == nil)
precondition(position(.right, 0, pages: 0) == nil)
precondition(position(.right, 0, contents: [BoundsPayload(x: .nan, y: 0, width: 230, height: 300)]) == nil)
precondition(sheetScrollPosition(area: browserColumns.last!, sheet: sheetFrame, contents: browserColumns,
  before: 0, range: 0...1, axis: .right, pages: 1) == nil)
precondition(mayUseSheetPointer(.unavailableBeforeDispatch, hasSheet: true, backgroundOnly: false))
precondition(!mayUseSheetPointer(.unavailableBeforeDispatch, hasSheet: false, backgroundOnly: false))
precondition(!mayUseSheetPointer(.unavailableBeforeDispatch, hasSheet: true, backgroundOnly: true))
precondition(!mayUseSheetPointer(.dispatched(.success), hasSheet: true, backgroundOnly: false))
precondition(!mayUseSheetPointer(.selectionUnconfirmed, hasSheet: true, backgroundOnly: false))
// The hosted panel delivered the requested beta.txt despite replying -25205 to AXOpen.
for status in [AXError.attributeUnsupported, .cannotComplete, .actionUnsupported, .notImplemented, .failure, .invalidUIElement, .illegalArgument] {
  precondition(!mayUseSheetPointer(.dispatched(status), hasSheet: true, backgroundOnly: false))
  let failure = windowActionFailure(status)!
  let reply = makeErrorResult(toolName: "perform_secondary_action", code: failure.code, message: failure.message)
  precondition(!reply.ok && reply.error?.code == "accessibility_error" && reply.error?.retryable == false)
  precondition(failure.message.contains("Accessibility error \(status.rawValue)") && failure.message.contains("get_app_state") && failure.message.contains("receipt"))
  let write = selectionOutcome(status) { fatalError("Never treat a failed setter as an acknowledged write") }
  precondition(write == .dispatched(status) && !mayUseSheetPointer(write, hasSheet: true, backgroundOnly: false))
}
precondition(windowActionFailure(.success) == nil)
let fileActions = ["AXOpen", "AXConfirm", "AXShowMenu"]
precondition(scopedActionName("Open", advertised: fileActions) == "AXOpen")
precondition(scopedActionName("AXOpen", advertised: fileActions) == "AXOpen")
precondition(scopedActionName("Press", advertised: ["AXPress"]) == "AXPress")
precondition(scopedActionName("Open", advertised: ["AXOpen", "AXOPEN"]) == nil)
precondition(scopedActionName("Delete", advertised: fileActions) == nil)
precondition(selectionOutcome(.success) { true } == .dispatched(.success))
precondition(selectionOutcome(.success) { false } == .selectionUnconfirmed)

// The hosted NSOpenPanel exposed two direct confirmation buttons after an AXSplitGroup.
func sheetChildOrder(parent: String, childRoles: [String]) -> [Int] {
  orderedSheetChildren(parent: parent, children: Array(childRoles.indices)) { childRoles[$0] }.map(\.element)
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
let selectedFolder = TestNode("AXGroup", "selected folder", [TestNode("AXStaticText", "Projects")])
let ancestorScroll = TestNode("AXScrollBar", "previous directory scrollbar")
let ancestorColumn = TestNode("AXScrollArea", "", [TestNode("AXList", "", oldFiles + [selectedFolder]), ancestorScroll])
let currentColumn = TestNode("AXScrollArea", "", [TestNode("AXList", "", [
  TestNode("AXGroup", "", [TestNode("AXTextField", "beta.txt")])])])
let wrapper = TestNode("AXScrollArea", "", [ancestorColumn, currentColumn])
let browserBranch = TestNode("AXSplitGroup", "", [TestNode("AXBrowser", "", [wrapper])])
let controls = TestNode("AXSplitGroup", "", [browserBranch, TestNode("AXButton", "Cancel"), TestNode("AXButton", "Open")])
let testSheet = TestNode("AXSheet", "", [controls])
func sample(_ sheetPolicy: Bool, limit: Int = 400) -> [String] {
  var names: [String] = []
  typealias Visit = (node: TestNode, inBrowser: Bool, earlierColumn: Bool)
  let first: Visit = (testSheet, false, false)
  traverseAXTree(root: first, shallowDepth: sheetPolicy ? 3 : nil, isFull: { names.count >= limit }) { visit in
    let node = visit.node
    names.append(node.name)
    let inBrowser = visit.inBrowser || node.role == "AXBrowser"
    let compact = sheetPolicy && visit.earlierColumn && isSheetCollection(node.role)
    let rows = compact ? node.children.filter { $0.name == "selected folder" } : node.children
    let children = sheetPolicy ? orderedSheetChildren(parent: node.role, inColumnBrowser: inBrowser, children: rows) { $0.role }
      : rows.map { (element: $0, earlierColumn: false) }
    return children.map { ($0.element, inBrowser, $0.earlierColumn || (visit.earlierColumn && !compact)) }
  }
  return names
}
let scopedTree = sample(true), documentTree = sample(false)
precondition(scopedTree.count < 25 && scopedTree.contains("beta.txt") && scopedTree.prefix(10).contains("Open"))
precondition(scopedTree.contains("Projects") && scopedTree.contains("previous directory scrollbar"))
precondition(!scopedTree.contains { $0.hasPrefix("ancestor-") })
let itemIndex = scopedTree.firstIndex(of: "beta.txt")!
precondition(sample(true, limit: lookupPresentationLimit(String(itemIndex))!) == Array(scopedTree.prefix(itemIndex + 1)))
precondition(lookupPresentationLimit("0") == 1 && lookupPresentationLimit("399") == 400)
precondition(lookupPresentationLimit("01") == nil && lookupPresentationLimit("400") == nil)
precondition(lookupPresentationLimit("Button2") == 400) // detect semantic-ID collisions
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
precondition(scoped("scroll", ["window_id": .number(12), "sheet_ref": .string("old"), "background_only": .bool(true)]) == "requires_foreground")
precondition(scoped("scroll", ["app": .string("fixture"), "window_id": .number(12)]) == "unsupported_action")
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
