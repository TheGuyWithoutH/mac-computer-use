struct FixtureNode {
  let label: String
  var attributes: [String: AnyObject]
  var children: [String: [AXUIElement]] = [:]
  var actions: [String] = []
  var writable = false
}
var fixtureNodes: [ObjectIdentifier: FixtureNode] = [:]
var fixtureHandles: [AXUIElement] = []
var counts = [String: Int]()
var maxChunk = 0
var batchUnsupported = false
var unreadableLabel: String?
func makeNode(_ label: String, _ role: String, _ fields: [String: AnyObject] = [:]) -> AXUIElement {
  // Create opaque CF handles; the test replaces every AX read. No real PID or UI is queried.
  let handle = AXUIElementCreateApplication(pid_t(2_000_000 + fixtureHandles.count))
  fixtureHandles.append(handle)
  var attrs = fields
  attrs[kAXRoleAttribute] = role as NSString
  attrs[kAXRoleDescriptionAttribute] = String(role.dropFirst(2)).lowercased() as NSString
  fixtureNodes[ObjectIdentifier(handle)] = FixtureNode(label: label, attributes: attrs)
  return handle
}
func descriptor(_ handle: AXUIElement) -> FixtureNode { fixtureNodes[ObjectIdentifier(handle)]! }
func chain(_ parent: AXUIElement, _ children: [AXUIElement]) {
  fixtureNodes[ObjectIdentifier(parent)]!.children[kAXChildrenAttribute] = children
  for child in children { fixtureNodes[ObjectIdentifier(child)]!.attributes[kAXParentAttribute] = parent }
}
func fakeCopyAttributeValue(_ handle: AXUIElement, _ name: CFString, _ result: inout CFTypeRef?) -> AXError {
  counts["scalar", default: 0] += 1
  let node = descriptor(handle)
  if let array = node.children[name as String] {
    counts["fullArrays", default: 0] += 1
    result = array as CFArray
  } else { result = node.attributes[name as String] }
  return result == nil ? .attributeUnsupported : .success
}
func fakeCopyMultipleAttributeValues(_ handle: AXUIElement, _ names: CFArray, _ options: AXCopyMultipleAttributeOptions, _ result: inout CFArray?) -> AXError {
  counts["batch", default: 0] += 1
  if batchUnsupported { return .notImplemented }
  if descriptor(handle).label == unreadableLabel { return .cannotComplete }
  let attributes = descriptor(handle).attributes
  var missing = AXError.attributeUnsupported
  let error = AXValueCreate(.axError, &missing)!
  let values: [AnyObject] = (names as! [String]).enumerated().map { index, name in
    if let value = attributes[name] { return value }
    if index % 2 == 0 { return error }
    return NSNull()
  }
  result = values as CFArray
  return .success
}
func fakeCopyAttributeValues(_ handle: AXUIElement, _ name: CFString, _ index: CFIndex, _ count: CFIndex, _ result: inout CFArray?) -> AXError {
  counts["range", default: 0] += 1
  maxChunk = max(maxChunk, count)
  guard let array = descriptor(handle).children[name as String] else { return .attributeUnsupported }
  guard index >= 0, count > 0, index <= array.count else { return .illegalArgument }
  result = Array(array.dropFirst(index).prefix(count)) as CFArray
  return .success
}
func fakeGetAttributeValueCount(_ handle: AXUIElement, _ name: CFString, _ result: inout CFIndex) -> AXError {
  counts["count", default: 0] += 1
  guard let array = descriptor(handle).children[name as String] else { return .attributeUnsupported }
  result = array.count
  return .success
}
func fakeCopyActionNames(_ handle: AXUIElement, _ result: inout CFArray?) -> AXError {
  counts["actions", default: 0] += 1
  result = descriptor(handle).actions as CFArray
  return .success
}
func fakeIsAttributeSettable(_ handle: AXUIElement, _ name: CFString, _ result: inout DarwinBoolean) -> AXError {
  counts["settable", default: 0] += 1
  result = DarwinBoolean(descriptor(handle).writable)
  return .success
}
func encoded<T: Encodable>(_ value: T) throws -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  return String(decoding: try encoder.encode(value), as: UTF8.self)
}
func fixturePath(_ root: AXUIElement, _ id: String) -> [String] {
  (axPathByIndex(root: root, index: id) ?? []).map { descriptor($0).label }
}
let root = makeNode("root", kAXWindowRole, [kAXTitleAttribute: "Documents" as NSString])
let toolbar = makeNode("tools", kAXToolbarRole)
let hidden = makeNode("group", kAXGroupRole, [kAXIdentifierAttribute: "group1" as NSString])
let ok = makeNode("ok", kAXButtonRole, [kAXIdentifierAttribute: "OK" as NSString, kAXTitleAttribute: "Valider" as NSString, kAXHelpAttribute: "Une\naide" as NSString, kAXEnabledAttribute: kCFBooleanTrue])
let total = makeNode("total", kAXStaticTextRole, [kAXValueAttribute: " Résumé  " as NSString])
let amount = makeNode("amount", kAXTextFieldRole, [kAXIdentifierAttribute: "Amount" as NSString, kAXDescriptionAttribute: "Montant" as NSString, kAXValueAttribute: NSNumber(value: 42.25), kAXFocusedAttribute: kCFBooleanTrue])
let scroll = makeNode("scroll", kAXScrollAreaRole)
let splitter = makeNode("split", kAXSplitterRole)
let duplicate = (0..<3).map { makeNode("dupe\($0)", kAXButtonRole, [kAXTitleAttribute: ($0 < 2 ? "X" : "X2") as NSString, kAXEnabledAttribute: kCFBooleanFalse]) }
var location = CGPoint(x: 12, y: 10), size = CGSize(width: 43, height: 13)
fixtureNodes[ObjectIdentifier(ok)]!.attributes[kAXPositionAttribute] = AXValueCreate(.cgPoint, &location)
fixtureNodes[ObjectIdentifier(ok)]!.attributes[kAXSizeAttribute] = AXValueCreate(.cgSize, &size)
fixtureNodes[ObjectIdentifier(ok)]!.actions = [kAXPressAction, kAXShowMenuAction]
fixtureNodes[ObjectIdentifier(amount)]!.writable = true
chain(root, [toolbar, hidden, scroll, splitter] + duplicate)
chain(toolbar, [ok])
chain(hidden, [total])
chain(scroll, [amount])
let snapshot = buildAXSnapshot(root: root)
let snapshotCounts = counts
counts = [:]
var paths: [String: [String]] = [:]
for item in snapshot.elements {
  paths[item.index] = fixturePath(root, item.index)
  if let id = item.id { paths[id] = fixturePath(root, id) }
}
precondition(paths["OK"] == ["root","tools","ok"] && paths["X2"] == [])
print(try encoded(snapshot.elements))
print(try encoded(snapshot.treeText))
print(try encoded(snapshot.warnings))
print(try encoded(paths))
print(try encoded(["snapshot":snapshotCounts, "lookup":counts]))
let partial = buildAXSnapshot(root: root, maxElements: 3)
precondition(try! encoded(partial.elements) == encoded(Array(snapshot.elements.prefix(3))))
precondition(partial.warnings.contains { $0.contains("truncated") })
for item in partial.elements {
  precondition(fixturePath(root, item.index) == paths[item.index])
  precondition(fixturePath(root, item.id!) == paths[item.id!])
}
batchUnsupported = true
precondition(try! encoded(buildAXSnapshot(root: root).elements) == encoded(snapshot.elements))
batchUnsupported = false
fixtureNodes[ObjectIdentifier(total)]!.attributes[kAXValueAttribute] = "Fresh nonce 2" as NSString
precondition(buildAXSnapshot(root: root).treeText.contains("Fresh nonce 2"))
let table = makeNode("table", kAXTableRole)
let header = makeNode("header", kAXButtonRole, [kAXTitleAttribute: "Sort" as NSString])
let footer = makeNode("footer", kAXButtonRole, [kAXTitleAttribute: "More" as NSString])
let columnHeader = makeNode("columnHeader", "AXGroup", [kAXTitleAttribute: "Columns" as NSString])
let rows = (0..<10_000).map { makeNode("row\($0)", kAXRowRole, [kAXIdentifierAttribute: "Row\($0)" as NSString]) }
chain(table, [header, rows[0], footer] + Array(rows.dropFirst()) + [columnHeader])
fixtureNodes[ObjectIdentifier(table)]!.attributes[kAXHeaderAttribute] = columnHeader
fixtureNodes[ObjectIdentifier(table)]!.children[kAXRowsAttribute] = rows
fixtureNodes[ObjectIdentifier(table)]!.children[kAXVisibleRowsAttribute] = Array(rows[7840...7851])
counts = [:]; maxChunk = 0
let scrolled = buildAXSnapshot(root: table)
precondition(scrolled.elements.map(\.id) == ["Table","Sort"] + (7840...7851).map { "Row\($0)" } + ["More","Columns"])
precondition(scrolled.warnings.contains { $0.contains("truncated") })
precondition(fixturePath(table, "Row7842") == ["table","row7842"])
precondition(fixturePath(table, "4") == ["table","row7842"])
precondition(counts["fullArrays"] == nil && maxChunk <= 121)
let scrolledCounts = counts
let outside = makeNode("foreign", kAXRowRole, [kAXIdentifierAttribute: "Outsider" as NSString])
fixtureNodes[ObjectIdentifier(table)]!.children[kAXVisibleRowsAttribute] = [outside]
let fallback = buildAXSnapshot(root: table)
precondition(fallback.elements.contains { $0.id == "Row0" } && !fallback.treeText.contains("Outsider"))
let hiddenRoot = makeNode("hidden-root", kAXWindowRole)
let groups = (0..<50).map { makeNode("hidden-group\($0)", kAXGroupRole) }
chain(hiddenRoot, groups)
chain(groups[0], [hiddenRoot])
var emitted: [String] = []
counts = [:]
let hiddenWarnings = walkPresentedAXTree(root: hiddenRoot, maxVisitedElements: 10) { _,_,id,_,_ in emitted.append(id); return true }
precondition(emitted == ["main"] && counts["batch"] == 10)
precondition(hiddenWarnings.warnings.contains { $0.contains("cyclic") } && hiddenWarnings.warnings.contains { $0.contains("hidden groups") })
print(try encoded(["scrolledSnapshotAndTwoLookups":scrolledCounts, "hiddenBudget": counts]))

let sheet = makeNode("sheet", kAXSheetRole)
let split = makeNode("splitgroup","AXSplitGroup")
let accept = makeNode("accept", kAXButtonRole, [kAXTitleAttribute: "Open" as NSString])
let browser = makeNode("browser",kAXBrowserRole)
let columns = (0..<140).map { makeNode("folder\($0)", kAXScrollAreaRole, [kAXTitleAttribute: "Folder\($0)" as NSString]) }
let fileList = makeNode("filelist", kAXListRole)
let files = (0..<125).map { makeNode("file\($0)",kAXStaticTextRole,[kAXValueAttribute: "File\($0)" as NSString]) }
let columnWrapper = makeNode("wrapper", kAXScrollAreaRole, [kAXTitleAttribute: "Folders" as NSString])
let side = makeNode("side", kAXGroupRole)
let cancel = makeNode("cancel", kAXButtonRole, [kAXTitleAttribute: "Cancel" as NSString])
chain(sheet, [split,side,accept]); chain(side, [cancel]); chain(split,[browser]); chain(browser, [columnWrapper])
chain(columnWrapper, columns)
chain(columns.last!, [fileList]); chain(fileList, files)
fixtureNodes[ObjectIdentifier(fileList)]!.children[kAXVisibleChildrenAttribute] = [files.last!]
let previousList = makeNode("previous", kAXListRole)
let oldItems = (0..<150).map { makeNode("old\($0)", kAXRowRole, [kAXTitleAttribute: "Old\($0)" as NSString]) }
let previousBar = makeNode("previousBar", kAXScrollBarRole, [kAXTitleAttribute: "PreviousScrollbar" as NSString])
chain(columns[138], [previousList, previousBar])
chain(previousList, oldItems)
fixtureNodes[ObjectIdentifier(previousList)]!.children[kAXSelectedRowsAttribute] = [oldItems[134]]
fixtureNodes[ObjectIdentifier(previousList)]!.children[kAXVisibleChildrenAttribute] = Array(oldItems.prefix(60))
counts = [:]
maxChunk = 0
let filePanel = buildAXSnapshot(root: sheet)
let sheetIDs = filePanel.elements.map(\.id)
precondition(sheetIDs.firstIndex(of: "Cancel")! < sheetIDs.firstIndex(of: "File124")!)
precondition(sheetIDs.firstIndex(of: "Open")! < sheetIDs.firstIndex(of: "File124")!)
precondition(sheetIDs.firstIndex(of: "Folder139")! < sheetIDs.firstIndex(of: "Folder138")!)
precondition(filePanel.warnings.contains { $0.contains("truncated") })
precondition(fixturePath(sheet,"File124") == ["sheet","splitgroup","browser","wrapper","folder139","filelist","file124"])

precondition(sheetIDs.contains("Old134") && sheetIDs.contains("PreviousScrollbar") && !sheetIDs.contains("Old0"))
precondition(filePanel.warnings.contains { $0.contains("selected path items") })
let selected = filePanel.elements.first { $0.id == "Old134" }!
precondition(fixturePath(sheet, selected.index) == fixturePath(sheet, "Old134"))
precondition(fixturePath(sheet, "Old134").last == "old134")
precondition(maxChunk <= 121 && counts["fullArrays"] == nil)

unreadableLabel = "dupe2"
let interrupted = buildAXSnapshot(root: root)
precondition(interrupted.warnings.contains { $0.contains("could not be read") })
precondition(fixturePath(root, "X2").isEmpty)
unreadableLabel = nil
