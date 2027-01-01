import AppKit
import ApplicationServices
import Darwin
import Foundation

/// Newer Karabiner-Elements versions (17.0.0 here) keep the command-line tool inside the app,
/// older ones in Application Support.
private let karabinerCLIPaths = [
    "/Applications/Karabiner-Elements.app/Contents/Helpers/karabiner_cli",
    "/Library/Application Support/org.pqrs/Karabiner-Elements/bin/karabiner_cli",
]
private let bypassVariable = "plain_text_paste_bypass"
private let restoreDelay: TimeInterval = 1.25
private let stateDirectoryPath = "/tmp/karabiner-plain-text-paste-\(getuid())"
private let snapshotPath = "\(stateDirectoryPath)/snapshot.json"
private let lockPath = "\(stateDirectoryPath)/lock"
private let vKeyCode: CGKeyCode = 0x09

private struct PasteboardItemSnapshot {
    let values: [(NSPasteboard.PasteboardType, Data)]
}

private struct PersistedSnapshot: Codable {
    let replacementChangeCount: Int
    let items: [PersistedPasteboardItem]
}

private struct PersistedPasteboardItem: Codable {
    let values: [PersistedPasteboardValue]
}

private struct PersistedPasteboardValue: Codable {
    let type: String
    let data: Data
}

private enum PasteMode {
    case plain
    case rich
    case prepare
    case restoreAfterDelay
}

private func snapshot(_ pasteboard: NSPasteboard) -> [PasteboardItemSnapshot] {
    pasteboard.pasteboardItems?.map { item in
        let values = item.types.compactMap { type -> (NSPasteboard.PasteboardType, Data)? in
            guard let data = item.data(forType: type) else {
                return nil
            }
            return (type, data)
        }
        return PasteboardItemSnapshot(values: values)
    } ?? []
}

private func restore(_ savedItems: [PasteboardItemSnapshot], to pasteboard: NSPasteboard) {
    pasteboard.clearContents()

    let items = savedItems.map { savedItem in
        let item = NSPasteboardItem()
        for (type, data) in savedItem.values {
            item.setData(data, forType: type)
        }
        return item
    }

    pasteboard.writeObjects(items)
}

private func persistedSnapshot(
    from savedItems: [PasteboardItemSnapshot],
    replacementChangeCount: Int
) -> PersistedSnapshot {
    PersistedSnapshot(
        replacementChangeCount: replacementChangeCount,
        items: savedItems.map { savedItem in
            PersistedPasteboardItem(
                values: savedItem.values.map { type, data in
                    PersistedPasteboardValue(type: type.rawValue, data: data)
                }
            )
        }
    )
}

private func pasteboardSnapshotItems(from snapshot: PersistedSnapshot) -> [PasteboardItemSnapshot] {
    snapshot.items.map { item in
        PasteboardItemSnapshot(
            values: item.values.map { value in
                (NSPasteboard.PasteboardType(value.type), value.data)
            }
        )
    }
}

private func ensureStateDirectory() {
    let url = URL(fileURLWithPath: stateDirectoryPath, isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    chmod(stateDirectoryPath, S_IRWXU)
}

private func save(_ snapshot: PersistedSnapshot) {
    ensureStateDirectory()

    let url = URL(fileURLWithPath: snapshotPath)
    guard let data = try? JSONEncoder().encode(snapshot) else {
        return
    }

    try? data.write(to: url, options: .atomic)
}

private func loadSnapshot() -> PersistedSnapshot? {
    let url = URL(fileURLWithPath: snapshotPath)
    guard let data = try? Data(contentsOf: url) else {
        return nil
    }

    return try? JSONDecoder().decode(PersistedSnapshot.self, from: data)
}

private func removeSnapshot() {
    try? FileManager.default.removeItem(atPath: snapshotPath)
}

private func plainText(from pasteboard: NSPasteboard) -> String? {
    if let text = pasteboard.string(forType: .string) {
        return text
    }

    if let rtfData = pasteboard.data(forType: .rtf),
       let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil) {
        return attributed.string
    }

    if let htmlData = pasteboard.data(forType: .html),
       let attributed = NSAttributedString(html: htmlData, documentAttributes: nil) {
        return attributed.string
    }

    return nil
}

private func replaceClipboard(with text: String, pasteboard: NSPasteboard) -> Int {
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    return pasteboard.changeCount
}

private func run(_ executable: String, _ arguments: [String]) -> Bool {
    guard FileManager.default.isExecutableFile(atPath: executable) else {
        return false
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments

    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    } catch {
        return false
    }
}

private func setKarabinerBypass(_ enabled: Bool) {
    guard let karabinerCLI = karabinerCLIPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
        return
    }
    let value = enabled ? 1 : 0
    _ = run(karabinerCLI, ["--set-variables", "{\"\(bypassVariable)\":\(value)}"])
}

private func axChildren(of element: AXUIElement) -> [AXUIElement] {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
          let children = value as? [AXUIElement] else {
        return []
    }
    return children
}

private func axTitle(of element: AXUIElement) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value) == .success else {
        return nil
    }
    return value as? String
}

private func findMenuItem(named title: String, in element: AXUIElement) -> AXUIElement? {
    for child in axChildren(of: element) {
        if axTitle(of: child) == title {
            return child
        }

        if let nested = findMenuItem(named: title, in: child) {
            return nested
        }
    }

    return nil
}

/// Returns true if a "Paste" menu item was found and a press was attempted.
/// The press result is deliberately ignored: Electron/Chromium apps (e.g. VS Code)
/// often return an AX error even though the paste already ran. Treating that as
/// failure and falling back to Cmd+V pasted twice.
private func pressPasteMenuItem() -> Bool {
    let systemWide = AXUIElementCreateSystemWide()
    var focusedApplication: CFTypeRef?
    guard AXUIElementCopyAttributeValue(
        systemWide,
        kAXFocusedApplicationAttribute as CFString,
        &focusedApplication
    ) == .success,
          let focusedApplication else {
        return false
    }

    let application = focusedApplication as! AXUIElement
    var menuBarValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(
        application,
        kAXMenuBarAttribute as CFString,
        &menuBarValue
    ) == .success,
          let menuBarValue else {
        return false
    }

    let menuBar = menuBarValue as! AXUIElement
    guard let editMenu = axChildren(of: menuBar).first(where: { axTitle(of: $0) == "Edit" }) else {
        return false
    }

    if let pasteItem = findMenuItem(named: "Paste", in: editMenu) {
        _ = AXUIElementPerformAction(pasteItem, kAXPressAction as CFString)
        return true
    }

    // Menu not populated yet: open it once, then look again.
    _ = AXUIElementPerformAction(editMenu, kAXPressAction as CFString)
    Thread.sleep(forTimeInterval: 0.03)

    guard let pasteItem = findMenuItem(named: "Paste", in: editMenu) else {
        return false
    }

    _ = AXUIElementPerformAction(pasteItem, kAXPressAction as CFString)
    return true
}

private func postCommandV() {
    setKarabinerBypass(true)
    Thread.sleep(forTimeInterval: 0.03)
    defer {
        Thread.sleep(forTimeInterval: 0.03)
        setKarabinerBypass(false)
    }

    guard let source = CGEventSource(stateID: .combinedSessionState),
          let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
          let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
        return
    }

    keyDown.flags = .maskCommand
    keyUp.flags = .maskCommand
    keyDown.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.01)
    keyUp.post(tap: .cghidEventTap)
}

private func triggerPaste() {
    if !pressPasteMenuItem() {
        postCommandV()
    }
}

private func withPasteLock(_ work: () -> Void) {
    ensureStateDirectory()

    let fd = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    guard fd >= 0 else {
        work()
        return
    }

    flock(fd, LOCK_EX)
    defer {
        flock(fd, LOCK_UN)
        close(fd)
    }

    work()
}

private func preparePlainTextClipboard() {
    withPasteLock {
        let pasteboard = NSPasteboard.general

        if let existingSnapshot = loadSnapshot(),
           pasteboard.changeCount == existingSnapshot.replacementChangeCount {
            return
        }

        guard let text = plainText(from: pasteboard) else {
            removeSnapshot()
            return
        }

        let savedItems = snapshot(pasteboard)
        let replacementChangeCount = replaceClipboard(with: text, pasteboard: pasteboard)
        save(
            persistedSnapshot(
                from: savedItems,
                replacementChangeCount: replacementChangeCount
            )
        )
    }
}

private func restorePreparedClipboardAfterDelay() {
    Thread.sleep(forTimeInterval: restoreDelay)

    withPasteLock {
        guard let savedSnapshot = loadSnapshot() else {
            return
        }

        let pasteboard = NSPasteboard.general
        if pasteboard.changeCount == savedSnapshot.replacementChangeCount {
            restore(pasteboardSnapshotItems(from: savedSnapshot), to: pasteboard)
        }

        removeSnapshot()
    }
}

private func pastePlainText() {
    withPasteLock {
        let pasteboard = NSPasteboard.general

        guard let text = plainText(from: pasteboard) else {
            triggerPaste()
            return
        }

        let savedItems = snapshot(pasteboard)
        let replacementChangeCount = replaceClipboard(with: text, pasteboard: pasteboard)

        triggerPaste()
        Thread.sleep(forTimeInterval: restoreDelay)

        if pasteboard.changeCount == replacementChangeCount {
            restore(savedItems, to: pasteboard)
        }
    }
}

private func pasteRichText() {
    withPasteLock {
        triggerPaste()
    }
}

private func runSelfTest() {
    let pasteboard = NSPasteboard.withUniqueName()
    defer {
        pasteboard.releaseGlobally()
    }

    let text = "Bold text"
    let attributed = NSAttributedString(
        string: text,
        attributes: [.font: NSFont.boldSystemFont(ofSize: 16)]
    )
    let rtf = attributed.rtf(
        from: NSRange(location: 0, length: attributed.length),
        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
    )
    pasteboard.clearContents()
    let declaredTypes = rtf == nil ? [NSPasteboard.PasteboardType.string] : [.string, .rtf]
    pasteboard.declareTypes(declaredTypes, owner: nil)
    let wroteString = pasteboard.setString(text, forType: .string)
    var wroteRTF = true
    if let rtf {
        wroteRTF = pasteboard.setData(rtf, forType: .rtf)
    }

    guard plainText(from: pasteboard) == text else {
        let types = pasteboard.types?.map(\.rawValue).joined(separator: ", ") ?? "none"
        fputs(
            "self-test failed: could not read plain text; wroteString=\(wroteString) wroteRTF=\(wroteRTF) types=\(types)\n",
            stderr
        )
        exit(1)
    }

    let savedItems = snapshot(pasteboard)
    _ = replaceClipboard(with: text, pasteboard: pasteboard)
    restore(savedItems, to: pasteboard)

    guard pasteboard.string(forType: .string) == text,
          !(pasteboard.pasteboardItems?.isEmpty ?? true) else {
        fputs("self-test failed: restore did not preserve pasteboard item\n", stderr)
        exit(1)
    }

    let persisted = persistedSnapshot(from: savedItems, replacementChangeCount: 123)
    let persistedData = try! JSONEncoder().encode(persisted)
    let reloaded = try! JSONDecoder().decode(PersistedSnapshot.self, from: persistedData)

    guard reloaded.replacementChangeCount == 123,
          !pasteboardSnapshotItems(from: reloaded).isEmpty else {
        fputs("self-test failed: persisted snapshot did not round trip\n", stderr)
        exit(1)
    }

    print("self-test ok")
}

private func parseMode() -> PasteMode {
    if CommandLine.arguments.contains("--self-test") {
        runSelfTest()
        exit(0)
    }

    if CommandLine.arguments.contains("--rich") {
        return .rich
    }

    if CommandLine.arguments.contains("--prepare") {
        return .prepare
    }

    if CommandLine.arguments.contains("--restore-after-delay") {
        return .restoreAfterDelay
    }

    return .plain
}

switch parseMode() {
case .plain:
    pastePlainText()
case .rich:
    pasteRichText()
case .prepare:
    preparePlainTextClipboard()
case .restoreAfterDelay:
    restorePreparedClipboardAfterDelay()
}
