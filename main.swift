import ApplicationServices
import AppKit
import Foundation

let bundleID = "com.tencent.xinWeChat"

let debugOn = ProcessInfo.processInfo.environment["WECHAT_DEBUG"] != nil

func diag(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

func debug(_ s: String) {
    if debugOn { diag("[debug] " + s) }
}

func fail(_ s: String) -> Never {
    diag("wechat: " + s)
    exit(1)
}

func emit(_ obj: Any) {
    let opts: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: opts),
          let text = String(data: data, encoding: .utf8) else { fail("could not encode JSON") }
    print(text)
}

// MARK: - AX primitives

func attr(_ e: AXUIElement, _ key: String) -> AnyObject? {
    var v: AnyObject?
    guard AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success else { return nil }
    return v
}

func str(_ e: AXUIElement, _ key: String) -> String {
    guard let v = attr(e, key) else { return "" }
    return String(describing: v)
}

func point(_ e: AXUIElement) -> CGPoint {
    guard let raw = attr(e, kAXPositionAttribute) else { return .zero }
    let v = raw as! AXValue
    var p = CGPoint.zero
    AXValueGetValue(v, .cgPoint, &p)
    return p
}

func size(_ e: AXUIElement) -> CGSize {
    guard let raw = attr(e, kAXSizeAttribute) else { return .zero }
    let v = raw as! AXValue
    var s = CGSize.zero
    AXValueGetValue(v, .cgSize, &s)
    return s
}

func children(_ e: AXUIElement) -> [AXUIElement] {
    attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

func find(_ e: AXUIElement, _ role: String, _ title: String? = nil) -> AXUIElement? {
    if str(e, kAXRoleAttribute) == role && (title == nil || str(e, kAXTitleAttribute) == title!) { return e }
    for kid in children(e) {
        if let hit = find(kid, role, title) { return hit }
    }
    return nil
}

func click(_ p: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?
        .post(tap: .cghidEventTap)
    usleep(60_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?
        .post(tap: .cghidEventTap)
}

func scroll(_ p: CGPoint, _ amount: Int32) {
    let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                    wheel1: amount, wheel2: 0, wheel3: 0)
    e?.location = p
    e?.post(tap: .cghidEventTap)
}

func key(_ code: CGKeyCode) {
    CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
    usleep(50_000)
    CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
}

func center(_ e: AXUIElement) -> CGPoint {
    let p = point(e), s = size(e)
    return CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
}

// MARK: - Window management

func wechatApp() -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }
}

func windowList() -> [AXUIElement] {
    guard let app = wechatApp() else { return [] }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    return attr(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
}

func onScreen(_ e: AXUIElement) -> Bool {
    let p = point(e), s = size(e)
    let frame = CGRect(origin: p, size: s)
    let screens = NSScreen.screens.map { $0.frame }
    return screens.contains { $0.intersects(frame) }
}

func ensureWindow(openIfNeeded: Bool = true) -> AXUIElement {
    var wins = windowList()
    if wins.isEmpty && openIfNeeded {
        diag("WeChat has no window; opening it")
        let task = Process()
        task.launchPath = "/usr/bin/open"
        task.arguments = ["-a", "WeChat"]
        try? task.run()
        for _ in 0..<30 {
            usleep(200_000)
            wins = windowList()
            if !wins.isEmpty { break }
        }
    }
    guard let win = wins.first(where: { str($0, kAXTitleAttribute) == "WeChat" }) ?? wins.first else {
        fail("WeChat is not running or has no window (bundle id \(bundleID))")
    }
    if !onScreen(win) {
        diag("WeChat window is off-screen; moving it on-screen")
        var p = CGPoint(x: 80, y: 64)
        let v = AXValueCreate(.cgPoint, &p)!
        let r = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, v)
        if r != .success { diag("could not move window (AX error \(r.rawValue))") }
        usleep(200_000)
    }
    AXUIElementPerformAction(win, kAXRaiseAction as CFString)
    wechatApp()?.activate()
    usleep(600_000)
    return win
}

func textAreas(_ e: AXUIElement) -> [AXUIElement] {
    var out: [AXUIElement] = []
    if str(e, kAXRoleAttribute) == "AXTextArea" { out.append(e) }
    for kid in children(e) { out.append(contentsOf: textAreas(kid)) }
    return out
}

func composeTitle(_ win: AXUIElement) -> String {
    let titles = textAreas(win).map { str($0, kAXTitleAttribute) }
        .filter { !$0.isEmpty && $0 != "Search" }
    return titles.first ?? ""
}

// MARK: - Chat list

func realChatRows(_ list: AXUIElement) -> [AXUIElement] {
    children(list).filter { c in
        !str(c, kAXTitleAttribute).isEmpty && size(c).width > 0 && size(c).height > 0
    }
}

func chatName(_ row: AXUIElement) -> String {
    let title = str(row, kAXTitleAttribute)
    return title.components(separatedBy: "\n").first ?? title
}

func matches(name: String, row: AXUIElement) -> Bool {
    let rowName = chatName(row)
    if rowName == name { return true }
    if rowName.caseInsensitiveCompare(name) == .orderedSame { return true }
    if rowName.hasPrefix(name) { return true }
    return false
}

struct ChatInfo {
    let name: String
    let preview: String
    let time: String
    let raw: String
}

func info(_ row: AXUIElement) -> ChatInfo {
    let lines = str(row, kAXTitleAttribute).components(separatedBy: "\n")
    return ChatInfo(name: lines.first ?? "",
                    preview: lines.count > 1 ? lines[1] : "",
                    time: lines.count > 2 ? lines[2] : "",
                    raw: str(row, kAXTitleAttribute))
}

func openChat(name: String, win: AXUIElement) -> String {
    let initial = composeTitle(win)
    if initial == name || initial.hasPrefix(name) {
        debug("chat already open: \(initial)")
        return initial
    }
    guard let list = find(win, "AXList", "Chats") else { fail("chat list not found") }
    let lp = point(list), ls = size(list)
    let sp = CGPoint(x: lp.x + ls.width / 2, y: lp.y + ls.height / 2)

    func tryVisible() -> AXUIElement? {
        realChatRows(list).first { matches(name: name, row: $0) }
    }
    func candidates() -> [String] {
        realChatRows(list).map { chatName($0) }
    }

    if let row = tryVisible() {
        debug("found visible row \(chatName(row)) at \(center(row)), list \(sp)")
        usleep(200_000)
        click(center(row))
    } else {
        var found = false
        search: for direction in [Int32(-400), Int32(400)] {
            for step in 0..<120 {
                scroll(sp, direction)
                usleep(120_000)
                if let row = tryVisible() {
                    debug("found row \(chatName(row)) at \(center(row)) after \(step+1) scrolls of \(direction)")
                    usleep(200_000)
                    click(center(row))
                    found = true
                    break search
                }
            }
        }
        if !found { fail("chat '\(name)' not found in the visible chat list (examples: \(candidates().prefix(8)))") }
    }
    var actual = ""
    for _ in 0..<3 {
        for _ in 0..<20 {
            usleep(200_000)
            actual = composeTitle(win)
            if actual == name || actual.hasPrefix(name) { break }
        }
        if actual == name || actual.hasPrefix(name) { break }
        if let row = tryVisible() { click(center(row)) }
    }
    debug("compose after click: \(actual)")
    if actual != name && !actual.hasPrefix(name) {
        fail("opened chat '\(actual)' but expected '\(name)'")
    }
    return actual
}

func listChats(win: AXUIElement) -> [ChatInfo] {
    guard let list = find(win, "AXList", "Chats") else { fail("chat list not found") }
    let lp = point(list), ls = size(list)
    let sp = CGPoint(x: lp.x + ls.width / 2, y: lp.y + ls.height / 2)
    var seen: [String: ChatInfo] = [:]
    func collect() {
        for row in realChatRows(list) {
            let x = info(row)
            if !x.name.isEmpty { seen[x.raw] = x }
        }
    }
    collect()
    for direction in [Int32(-400), Int32(400)] {
        for _ in 0..<60 {
            scroll(sp, direction)
            usleep(110_000)
            collect()
        }
    }
    return seen.values.sorted { $0.name < $1.name }
}

// MARK: - Timestamp parsing

func regex(_ pattern: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: pattern)
}

let timeOnlyRE = regex("^(\\d{1,2}):(\\d{2})$")
let timeSuffixRE = regex("(\\d{1,2}):(\\d{2})")
let numericDateRE = regex("(\\d{4})[/\\-.](\\d{1,2})[/\\-.](\\d{1,2})")
let copyIndexRE = regex("\\((\\d+)\\)\\.[^.]+$")

func digits(_ s: String, in r: NSRegularExpression, group: Int) -> Int? {
    let ns = s as NSString
    guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
          m.numberOfRanges > group else { return nil }
    let txt = ns.substring(with: m.range(at: group))
    return Int(txt)
}

let fullDateRE = regex("^\\d{4}[/\\-.]\\d{1,2}[/\\-.]\\d{1,2}(?:\\s+\\d{1,2}:\\d{2})?$")
let shortDateRE = regex("^(\\d{1,2})[/\\-.](\\d{1,2})(?:\\s+\\d{1,2}:\\d{2})?$")

func fileNameDate(_ name: String) -> Date? {
    guard let y = digits(name, in: numericDateRE, group: 1),
          let mo = digits(name, in: numericDateRE, group: 2),
          let d = digits(name, in: numericDateRE, group: 3) else { return nil }
    var c = DateComponents()
    c.year = y; c.month = mo; c.day = d
    return Calendar.current.date(from: c)
}

func fileCopyIndex(_ name: String) -> Int { digits(name, in: copyIndexRE, group: 1) ?? 0 }

func isTimeSeparator(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty || t.count > 30 || t.contains("\n") { return false }
    let ns = t as NSString
    let range = NSRange(location: 0, length: ns.length)
    if timeOnlyRE.firstMatch(in: t, range: range) != nil { return true }
    if fullDateRE.firstMatch(in: t, range: range) != nil { return true }
    if shortDateRE.firstMatch(in: t, range: range) != nil { return true }
    let lower = t.lowercased()
    let markers = ["yesterday", "today", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
                   "昨天", "今天", "星期", "周"]
    return markers.contains { lower.contains($0) }
}

func dateFromTimestamp(_ s: String, now: Date = Date()) -> Date? {
    let cal = Calendar.current
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = t.lowercased()
    var h = 0, mi = 0
    if let m = timeSuffixRE.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) {
        let ns = t as NSString
        h = Int(ns.substring(with: m.range(at: 1))) ?? 0
        mi = Int(ns.substring(with: m.range(at: 2))) ?? 0
    }
    func withTime(_ base: Date) -> Date? {
        cal.date(bySettingHour: h, minute: mi, second: 0, of: base)
    }
    if let m = numericDateRE.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) {
        let ns = t as NSString
        let y = Int(ns.substring(with: m.range(at: 1))) ?? 0
        let mo = Int(ns.substring(with: m.range(at: 2))) ?? 0
        let d = Int(ns.substring(with: m.range(at: 3))) ?? 0
        var comps = DateComponents()
        comps.year = y; comps.month = mo; comps.day = d; comps.hour = h; comps.minute = mi
        return cal.date(from: comps)
    }
    if shortDateRE.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) != nil {
        var comps = cal.dateComponents([.year], from: now)
        comps.month = digits(t, in: shortDateRE, group: 1)
        comps.day = digits(t, in: shortDateRE, group: 2)
        comps.hour = h; comps.minute = mi; comps.second = 0
        var parsed: Date? = cal.date(from: comps)
        if let p = parsed, p.timeIntervalSince(now) > 86400 {
            comps.year = (comps.year ?? cal.component(.year, from: now)) - 1
            parsed = cal.date(from: comps)
        }
        return parsed
    }
    if lower.contains("yesterday") || lower.contains("昨天") {
        return withTime(cal.date(byAdding: .day, value: -1, to: now)!)
    }
    if lower.contains("today") || lower.contains("今天") {
        return withTime(now)
    }
    if timeOnlyRE.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) != nil {
        return withTime(now)
    }
    let weekdays: [(String, Int)] = [("sunday", 1), ("monday", 2), ("tuesday", 3), ("wednesday", 4),
                                     ("thursday", 5), ("friday", 6), ("saturday", 7)]
    for (word, wd) in weekdays {
        if lower.contains(word) || lower.contains("星期\(wd == 1 ? "日" : "")") {
            var comps = cal.dateComponents([.year, .month, .day], from: now)
            comps.hour = h; comps.minute = mi; comps.second = 0
            comps.weekday = wd
            if let d = cal.nextDate(after: cal.startOfDay(for: now), matching: comps,
                                    matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .backward) {
                return d
            }
        }
    }
    return nil
}

// MARK: - Message collection

struct RawItem {
    let title: String
    let step: Int
    let y: CGFloat
}

struct Message {
    let date: Date?
    let timeLabel: String
    let text: String
}

func collectMessages(_ win: AXUIElement, maxScrolls: Int) -> [Message] {
    guard let list = find(win, "AXList", "Messages") else { fail("message list not found") }
    let lp = point(list), ls = size(list)
    let sp = CGPoint(x: lp.x + ls.width / 2, y: lp.y + ls.height / 2)

    for _ in 0..<25 { scroll(sp, -600); usleep(15_000) }
    usleep(250_000)

    func snap(_ step: Int) -> [RawItem] {
        realChatRows(list).map { RawItem(title: str($0, kAXTitleAttribute), step: step, y: point($0).y) }
    }
    var records = snap(0)
    func add(_ xs: [RawItem]) {
        for x in xs where !records.contains(where: { $0.title == x.title }) { records.append(x) }
    }
    var stagnant = 0
    for step in 1...maxScrolls {
        for _ in 0..<3 { scroll(sp, 200); usleep(20_000) }
        usleep(180_000)
        let before = records.count
        add(snap(step))
        if records.count == before { stagnant += 1 } else { stagnant = 0 }
        if stagnant >= 3 { break }
    }
    for _ in 0..<60 { scroll(sp, -600); usleep(10_000) }
    usleep(250_000)
    add(snap(maxScrolls + 1))

    var best: [String: RawItem] = [:]
    for r in records {
        if let old = best[r.title] {
            if r.step < old.step || (r.step == old.step && r.y < old.y) { best[r.title] = r }
        } else { best[r.title] = r }
    }
    let ordered = best.values.sorted { a, b in
        if a.step != b.step { return a.step > b.step }
        return a.y < b.y
    }
    debug("raw records=\(records.count) unique=\(ordered.count)")
    for r in ordered { debug("  step=\(r.step) y=\(Int(r.y)) \(r.title.replacingOccurrences(of: "\n", with: " | "))") }

    var out: [Message] = []
    var currentLabel = ""
    var currentDate: Date? = nil
    for item in ordered {
        if isTimeSeparator(item.title) {
            currentLabel = item.title
            currentDate = dateFromTimestamp(item.title)
        } else {
            out.append(Message(date: currentDate, timeLabel: currentLabel, text: item.title))
        }
    }
    return out
}

// MARK: - Commands

func cmdDoctor() {
    let trusted = AXIsProcessTrusted()
    let app = wechatApp()
    let wins = windowList()
    let screen = NSScreen.main?.frame ?? .zero
    emit([
        "trusted": trusted,
        "wechatRunning": app != nil,
        "wechatPID": app?.processIdentifier ?? 0,
        "windows": wins.map { str($0, kAXTitleAttribute) },
        "mainWindowOnScreen": wins.first.map { onScreen($0) } ?? false,
        "display": "\(Int(screen.width))x\(Int(screen.height))"
    ] as [String: Any])
    if !trusted { fail("Accessibility permission missing; enable the responsible terminal/editor in System Settings") }
}

func cmdListChats() {
    let win = ensureWindow()
    let rows = listChats(win: win)
    emit(["count": rows.count, "chats": rows.map { ["name": $0.name, "preview": $0.preview, "time": $0.time] }] as [String: Any])
}

func cmdOpen(name: String) {
    let win = ensureWindow()
    let actual = openChat(name: name, win: win)
    emit(["opened": actual, "verified": true] as [String: Any])
}

func cmdRead(chat: String?, days: Int, limit: Int?) {
    let win = ensureWindow()
    var target = composeTitle(win)
    if let chat = chat {
        target = openChat(name: chat, win: win)
    } else if target.isEmpty {
        fail("no chat is open; use --chat <name>")
    }
    let all = collectMessages(win, maxScrolls: 120)
    let now = Date()
    let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now)!
    var selected = all.filter { m in
        guard let d = m.date else { return true }
        return d >= cutoff && d <= now.addingTimeInterval(3600)
    }
    if let limit = limit, selected.count > limit { selected = Array(selected.suffix(limit)) }
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm"
    let messages: [[String: Any]] = selected.map { m in
        var o: [String: Any] = ["time": m.timeLabel, "text": m.text]
        if let d = m.date { o["datetime"] = df.string(from: d) }
        return o
    }
    emit(["chat": target,
          "windowDays": days,
          "since": df.string(from: cutoff),
          "collected": all.count,
          "count": messages.count,
          "messages": messages] as [String: Any])
}

// MARK: - Excel files

func officeToolPath() -> String {
    ProcessInfo.processInfo.environment["OFFICE_TOOL"]
        ?? "/Users/merhab/dev/ai_tools/office-tool/bin/office-tool"
}

func officeJSON(_ arguments: [String]) -> [String: Any]? {
    let p = Process()
    p.launchPath = officeToolPath()
    p.arguments = arguments
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard let json = try? JSONSerialization.jsonObject(with: data),
          let obj = json as? [String: Any] else { return nil }
    return obj
}

func wechatFileRoot() -> URL? {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return home.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files")
}

func fileNames(in messages: [Message]) -> [String] {
    var out: [String] = []
    for m in messages {
        let lines = m.text.components(separatedBy: "\n")
        guard lines.first == "File", lines.count > 1 else { continue }
        let name = lines[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = name.lowercased()
        if lower.hasSuffix(".xlsx") || lower.hasSuffix(".xls") { out.append(name) }
    }
    return Array(Set(out)).sorted()
}

func resolveFile(name: String, under root: URL) -> URL? {
    let fm = FileManager.default
    let base = (name as NSString).deletingPathExtension
    let ext = (name as NSString).pathExtension
    guard let subs = try? fm.subpathsOfDirectory(atPath: root.path) else { return nil }
    var hits: [(URL, Date)] = []
    for sub in subs {
        guard sub.contains("msg/file/") else { continue }
        let fn = (sub as NSString).lastPathComponent
        let exact = fn == name
        let dedup = fn.hasPrefix(base + "(") && fn.hasSuffix(")." + ext)
        guard exact || dedup else { continue }
        let url = root.appendingPathComponent(sub)
        let date = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? nil
        hits.append((url, date ?? .distantPast))
    }
    return hits.sorted { $0.1 > $1.1 }.first?.0
}

func compactRows(_ rows: [[String]]) -> [[String]] {
    rows.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
        .filter { $0.contains { !$0.isEmpty } }
}

func readWorkbook(_ url: URL) -> [[String: Any]] {
    guard let sheetsObj = officeJSON(["excel", "sheets", url.path]),
          let names = sheetsObj["sheets"] as? [String] else { return [] }
    return names.map { sheet in
        var rows: [[String]] = []
        if let obj = officeJSON(["excel", "read", url.path, "--sheet", sheet, "--range", "A1:T300"]),
           let raw = obj["rows"] as? [[String]] { rows = compactRows(raw) }
        return ["sheet": sheet, "nonEmptyRows": rows.count, "rows": rows] as [String: Any]
    }
}

func cmdFiles(chat: String, outDir: String, explicit: [String]) {
    let fm = FileManager.default
    let out = URL(fileURLWithPath: (outDir as NSString).expandingTildeInPath)
    try? fm.createDirectory(at: out, withIntermediateDirectories: true)

    var sources: [(String, URL)] = []
    if explicit.isEmpty {
        let win = ensureWindow()
        let target = openChat(name: chat, win: win)
        let messages = collectMessages(win, maxScrolls: 120)
        guard let root = wechatFileRoot() else { fail("WeChat file storage not found") }
        for name in fileNames(in: messages) {
            guard let found = resolveFile(name: name, under: root) else {
                diag("file not found locally: \(name)")
                continue
            }
            sources.append((name, found))
        }
        _ = target
    } else {
        for path in explicit {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard fm.fileExists(atPath: url.path) else { fail("file not found: \(path)") }
            sources.append((url.lastPathComponent, url))
        }
    }
    guard !sources.isEmpty else { fail("no spreadsheet files found") }

    var results: [[String: Any]] = []
    for (name, src) in sources {
        let dst = out.appendingPathComponent(src.lastPathComponent)
        if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
        try? fm.copyItem(at: src, to: dst)
        results.append([
            "name": name,
            "source": src.path,
            "copy": dst.path,
            "sheets": readWorkbook(dst)
        ] as [String: Any])
    }
    emit(["chat": chat, "outputDir": out.path, "files": results] as [String: Any])
}

struct StaffFile {
    let worker: String
    let messageName: String
    let messageTime: String
}

func staffPrefix(_ fileName: String, chat: String) -> String? {
    let base = (fileName as NSString).deletingPathExtension
    let token = base.components(separatedBy: CharacterSet.alphanumerics.inverted).first ?? ""
    let lower = token.lowercased()
    guard !token.isEmpty, lower != chat.lowercased() else { return nil }
    let generic = ["report", "file", "files", "system", "bot", "wechat", "wecom", "group", "transfer"]
    if generic.contains(lower) || lower.contains("system") || lower.contains("bot") { return nil }
    return token
}

func recentStaffFiles(in messages: [Message], days: Int, chat: String) -> (cutoff: Date, files: [StaffFile]) {
    let now = Date()
    let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now)!
    var seen: Set<String> = []
    var out: [StaffFile] = []
    for m in messages {
        guard let d = m.date, d >= cutoff, d <= now.addingTimeInterval(3600) else { continue }
        for name in fileNames(in: [m]) {
            guard let worker = staffPrefix(name, chat: chat) else { continue }
            let key = "\(worker.lowercased())|\(name.lowercased())"
            guard seen.insert(key).inserted else { continue }
            out.append(StaffFile(worker: worker, messageName: name, messageTime: m.timeLabel))
        }
    }
    return (cutoff, out)
}

func staffNames(_ files: [StaffFile]) -> [String] {
    var seen: Set<String> = []
    return files.map { $0.worker }
        .filter { seen.insert($0.lowercased()).inserted }
        .sorted { $0.caseInsensitiveCompare($1) == .orderedAscending }
}

func safeFolderName(_ s: String) -> String {
    let allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"
    let mapped = String(s.map { allowed.contains($0) ? $0 : "_" })
    let out = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
    return out.isEmpty ? "worker" : out
}

func dateString(_ d: Date) -> String {
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm"
    return df.string(from: d)
}

func resetTempDir(cwd: URL) -> URL {
    let fm = FileManager.default
    guard fm.fileExists(atPath: cwd.appendingPathComponent("main.swift").path) else { fail("run this command from the wechat_auto project directory") }
    let tmp = cwd.appendingPathComponent("tmp")
    if (try? fm.destinationOfSymbolicLink(atPath: tmp.path)) != nil { fail("tmp directory is a symlink; refusing to delete it") }
    do {
        if fm.fileExists(atPath: tmp.path) { try fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
    } catch { fail("could not reset tmp directory: \(error)") }
    return tmp
}

func cmdPeople(chat: String, days: Int) {
    let win = ensureWindow()
    let target = openChat(name: chat, win: win)
    let found = recentStaffFiles(in: collectMessages(win, maxScrolls: 120), days: days, chat: target)
    let names = staffNames(found.files)
    emit(["chat": target, "windowDays": days, "since": dateString(found.cutoff), "count": names.count, "people": names] as [String: Any])
}

func cmdStaffFiles(chat: String, days: Int) {
    let fm = FileManager.default
    let tmp = resetTempDir(cwd: URL(fileURLWithPath: fm.currentDirectoryPath))
    let win = ensureWindow()
    let target = openChat(name: chat, win: win)
    let found = recentStaffFiles(in: collectMessages(win, maxScrolls: 120), days: days, chat: target)
    let names = staffNames(found.files)
    var folderByWorker: [String: String] = [:]
    var used: Set<String> = []
    for name in names {
        let base = safeFolderName(name)
        var folder = base
        var n = 2
        while used.contains(folder.lowercased()) { folder = "\(base)_\(n)"; n += 1 }
        used.insert(folder.lowercased())
        folderByWorker[name.lowercased()] = folder
        do { try fm.createDirectory(at: tmp.appendingPathComponent(folder), withIntermediateDirectories: false) } catch { fail("could not create worker folder \(folder): \(error)") }
    }
    guard let root = wechatFileRoot() else { fail("WeChat file storage not found") }
    var counts: [String: Int] = [:], results: [[String: Any]] = [], warnings: [String] = []
    for name in names { counts[name] = 0 }
    for file in found.files {
        guard let src = resolveFile(name: file.messageName, under: root) else {
            warnings.append("file not found locally: \(file.messageName)")
            continue
        }
        let folder = folderByWorker[file.worker.lowercased()] ?? safeFolderName(file.worker)
        let dst = tmp.appendingPathComponent(folder).appendingPathComponent(src.lastPathComponent)
        do {
            if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
            try fm.copyItem(at: src, to: dst)
        } catch { warnings.append("copy failed: \(file.messageName)"); continue }
        counts[file.worker, default: 0] += 1
        results.append(["worker": file.worker, "source": src.path, "copy": dst.path,
                        "messageTime": file.messageTime] as [String: Any])
    }
    emit(["chat": target, "windowDays": days, "since": dateString(found.cutoff), "tmpDir": tmp.path, "deletedTmp": true, "people": names, "counts": counts, "files": results, "warnings": warnings] as [String: Any])
}

func cmdLatestFile(worker: String, chat: String, days: Int, outDir: String) {
    let fm = FileManager.default
    let win = ensureWindow()
    let target = openChat(name: chat, win: win)
    let found = recentStaffFiles(in: collectMessages(win, maxScrolls: 120), days: days, chat: target)
    let matches = found.files.filter { $0.worker.caseInsensitiveCompare(worker) == .orderedSame }
    guard !matches.isEmpty else { fail("worker '\(worker)' not found in last \(days) days") }
    guard let root = wechatFileRoot() else { fail("WeChat file storage not found") }
    var best: (file: StaffFile, url: URL)?
    var bestDate = Date.distantPast; var bestIndex = -1
    for file in matches {
        guard let url = resolveFile(name: file.messageName, under: root) else { continue }
        let name = url.lastPathComponent
        let meta = (fileNameDate(name) ?? fileNameDate(file.messageName), fileCopyIndex(name))
        guard let date = meta.0 else { continue }
        if date > bestDate || (date == bestDate && meta.1 > bestIndex) { best = (file, url); bestDate = date; bestIndex = meta.1 }
    }
    guard let best else { fail("no dated spreadsheet files found for worker '\(worker)'") }
    let out = URL(fileURLWithPath: (outDir as NSString).expandingTildeInPath).appendingPathComponent(safeFolderName(best.file.worker))
    do {
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let dst = out.appendingPathComponent(best.url.lastPathComponent)
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        try fm.copyItem(at: best.url, to: dst)
        emit(["chat": target, "worker": best.file.worker, "windowDays": days, "since": dateString(found.cutoff), "fileDate": dateString(bestDate), "name": best.url.lastPathComponent, "source": best.url.path, "copy": dst.path, "messageTime": best.file.messageTime] as [String: Any])
    } catch { fail("could not copy latest file: \(error)") }
}

runCLI()
