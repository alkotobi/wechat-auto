import ApplicationServices
import AppKit
import Foundation

func sendFlagValues(_ flag: String, _ args: [String]) -> [String] {
    var out: [String] = []
    for i in args.indices where args[i] == flag && i + 1 < args.count {
        let value = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { out.append(value) }
    }
    return out
}

func sendActionPoint(_ e: AXUIElement) -> CGPoint {
    center(children(e).first ?? e)
}

func sendSheets(_ e: AXUIElement) -> [AXUIElement] {
    var out = str(e, kAXRoleAttribute) == "AXSheet" ? [e] : []
    for kid in children(e) { out.append(contentsOf: sendSheets(kid)) }
    return out
}

func sendTextFields(_ e: AXUIElement) -> [AXUIElement] {
    var out = str(e, kAXRoleAttribute) == "AXTextField" ? [e] : []
    for kid in children(e) { out.append(contentsOf: sendTextFields(kid)) }
    return out
}

func sendKey(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
    down?.flags = flags
    down?.post(tap: .cghidEventTap)
    usleep(50_000)
    let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
    up?.flags = flags
    up?.post(tap: .cghidEventTap)
}

func waitForSheets(_ win: AXUIElement, _ count: Int) -> Bool {
    for _ in 0..<40 {
        if sendSheets(win).count == count { return true }
        usleep(200_000)
    }
    return sendSheets(win).count == count
}

func sendFileOnce(_ url: URL, chat: String, win: AXUIElement) {
    guard let button = find(win, "AXButton", "Send File"), attr(button, kAXEnabledAttribute) as? Bool != false else {
        fail("Send File button not found in \(chat)")
    }
    click(sendActionPoint(button))
    guard waitForSheets(win, 1), !sendSheets(win).isEmpty else { fail("file chooser did not open in \(chat)") }
    sendKey(5, [.maskCommand, .maskShift])
    guard waitForSheets(win, 2), let goTo = sendSheets(win).last,
          let field = sendTextFields(goTo).last else { fail("Go to Folder field not found in \(chat)") }
    click(center(field))
    usleep(100_000)
    let pb = NSPasteboard.general
    let previous = pb.string(forType: .string)
    defer {
        pb.clearContents()
        if let previous { pb.setString(previous, forType: .string) }
    }
    pb.clearContents()
    pb.setString(url.path, forType: .string)
    sendKey(0, [.maskCommand])
    usleep(80_000)
    sendKey(9, [.maskCommand])
    usleep(200_000)
    sendKey(36)
    guard waitForSheets(win, 1), let outer = sendSheets(win).first else { fail("file path was not accepted in \(chat)") }
    guard let openButton = find(outer, "AXButton", "Open"), attr(openButton, kAXEnabledAttribute) as? Bool == true else {
        fail("file path was not selected in \(chat): \(url.path)")
    }
    click(center(openButton))
    guard waitForSheets(win, 0) else { fail("file chooser did not close in \(chat)") }
    guard let sendButton = find(win, "AXButton", "Send") else { fail("Send button not found after attaching file in \(chat)") }
    click(sendActionPoint(sendButton))
    usleep(500_000)
    guard sendSheets(win).isEmpty else { fail("unexpected sheet after sending to \(chat)") }
}

func uniqueRecipients(_ recipients: [String]) -> [String] {
    var unique: [String] = []
    for r in recipients.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !r.isEmpty {
        if !unique.contains(r) { unique.append(r) }
    }
    return unique
}

func composeBox(_ win: AXUIElement, chat: String) -> AXUIElement {
    let boxes = textAreas(win).filter { str($0, kAXTitleAttribute) != "Search" }
    guard let box = boxes.first else { fail("compose box not found in \(chat)") }
    let title = str(box, kAXTitleAttribute)
    guard title == chat || title.hasPrefix(chat) else { fail("compose box title '\(title)' does not match '\(chat)'") }
    return box
}

func sendTextOnce(_ text: String, chat: String, win: AXUIElement) {
    let box = composeBox(win, chat: chat)
    let value = text as CFTypeRef
    let setErr = AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, value)
    guard setErr == .success else { fail("could not set compose text in \(chat): AX error \(setErr.rawValue)") }
    usleep(200_000)
    if let sendButton = find(win, "AXButton", "Send") {
        click(sendActionPoint(sendButton))
    } else {
        click(center(box))
        usleep(100_000)
        sendKey(36)
    }
    usleep(500_000)
}

func sendAttachmentOnce(_ url: URL, chat: String, win: AXUIElement) {
    guard let button = find(win, "AXButton", "Send File"), attr(button, kAXEnabledAttribute) as? Bool != false else {
        fail("Send File button not found in \(chat)")
    }
    click(sendActionPoint(button))
    guard waitForSheets(win, 1), !sendSheets(win).isEmpty else { fail("file chooser did not open in \(chat)") }
    sendKey(5, [.maskCommand, .maskShift])
    guard waitForSheets(win, 2), let goTo = sendSheets(win).last,
          let field = sendTextFields(goTo).last else { fail("Go to Folder field not found in \(chat)") }
    click(center(field))
    usleep(100_000)
    let pb = NSPasteboard.general
    let previous = pb.string(forType: .string)
    defer {
        pb.clearContents()
        if let previous { pb.setString(previous, forType: .string) }
    }
    pb.clearContents()
    pb.setString(url.path, forType: .string)
    sendKey(0, [.maskCommand])
    usleep(80_000)
    sendKey(9, [.maskCommand])
    usleep(200_000)
    sendKey(36)
    guard waitForSheets(win, 1), let outer = sendSheets(win).first else { fail("file path was not accepted in \(chat)") }
    guard let openButton = find(outer, "AXButton", "Open"), attr(openButton, kAXEnabledAttribute) as? Bool == true else {
        fail("file path was not selected in \(chat): \(url.path)")
    }
    click(center(openButton))
    guard waitForSheets(win, 0) else { fail("file chooser did not close in \(chat)") }
    guard let sendButton = find(win, "AXButton", "Send") else { fail("Send button not found after attaching file in \(chat)") }
    click(sendActionPoint(sendButton))
    usleep(500_000)
    guard sendSheets(win).isEmpty else { fail("unexpected sheet after sending to \(chat)") }
}

func cmdSendFile(path: String, recipients: [String], confirm: Bool, dryRun: Bool) {
    let fm = FileManager.default
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    guard fm.fileExists(atPath: url.path), fm.isReadableFile(atPath: url.path) else { fail("file not found or unreadable: \(path)") }
    guard url.pathExtension.lowercased() == "xlsx" else { fail("only .xlsx files can be sent") }
    guard url.lastPathComponent.hasPrefix("alert_report_") else { fail("refusing to send a file that is not an alert report") }
    let unique = uniqueRecipients(recipients)
    guard !unique.isEmpty else { fail("send-file needs at least one --to <chat>") }
    if !confirm && !dryRun { fail("refusing to send without --confirm") }
    let plan = unique.map { ["to": $0, "file": url.path] }
    if dryRun {
        emit(["dryRun": true, "confirmed": confirm, "plannedSends": plan] as [String: Any])
        return
    }
    var sent: [[String: Any]] = []
    for recipient in unique {
        let win = ensureWindow()
        let opened = openChat(name: recipient, win: win)
        guard opened == recipient else { fail("opened '\(opened)' but expected '\(recipient)'") }
        sendAttachmentOnce(url, chat: opened, win: win)
        sent.append(["to": opened, "file": url.path] as [String: Any])
    }
    emit(["dryRun": false, "confirmed": true, "sent": sent] as [String: Any])
}

func cmdSend(text: String?, imagePath: String?, recipients: [String], confirm: Bool, dryRun: Bool) {
    let fm = FileManager.default
    let msg = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var imageURL: URL? = nil
    if let imagePath, !imagePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        let url = URL(fileURLWithPath: (imagePath as NSString).expandingTildeInPath)
        guard fm.fileExists(atPath: url.path), fm.isReadableFile(atPath: url.path) else { fail("image not found or unreadable: \(imagePath)") }
        let ext = url.pathExtension.lowercased()
        guard ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(ext) else { fail("unsupported image type: \(url.pathExtension)") }
        imageURL = url
    }
    guard !msg.isEmpty || imageURL != nil else { fail("send needs --text and/or --image") }
    let unique = uniqueRecipients(recipients)
    guard !unique.isEmpty else { fail("send needs at least one --to <chat>") }
    if !confirm && !dryRun { fail("refusing to send without --confirm") }
    var plan: [[String: Any]] = []
    for r in unique {
        var item: [String: Any] = ["to": r]
        if !msg.isEmpty { item["text"] = msg }
        if let imageURL { item["image"] = imageURL.path }
        plan.append(item)
    }
    if dryRun {
        emit(["dryRun": true, "confirmed": confirm, "plannedSends": plan] as [String: Any])
        return
    }
    var sent: [[String: Any]] = []
    for recipient in unique {
        let win = ensureWindow()
        let opened = openChat(name: recipient, win: win)
        guard opened == recipient else { fail("opened '\(opened)' but expected '\(recipient)'") }
        var item: [String: Any] = ["to": opened]
        if !msg.isEmpty {
            sendTextOnce(msg, chat: opened, win: win)
            item["textSent"] = true
        }
        if let imageURL {
            sendAttachmentOnce(imageURL, chat: opened, win: win)
            item["image"] = imageURL.path
        }
        sent.append(item)
    }
    emit(["dryRun": false, "confirmed": true, "sent": sent] as [String: Any])
}
