import AppKit
import ApplicationServices
import CryptoKit
import Foundation
import Vision

struct GroupOCRLine {
    let text: String
    let center: CGPoint
}

struct GroupRecord {
    var title: String
    var sender: String
    var timeLabel: String
    var date: Date?
    var step: Int
    var y: CGFloat
}

struct GroupMessage {
    let key: String
    let date: Date?
    let timeLabel: String
    let datetime: String
    let sender: String
    let text: String
}

struct BriefWatermark: Codable {
    var datetime: String
    var text: String
}

struct BriefState: Codable {
    var version: Int = 1
    var chat: String
    var updatedAt: String
    var lastMessageKey: String?
    var watermark: BriefWatermark?
    var processedKeys: [String]
    var briefingPaths: [String]
    var sessionIDs: [String]
}

enum BriefError: Error {
    case message(String)
}

var didWarnOCR = false

func briefHash(_ s: String) -> String {
    let digest = SHA256.hash(data: Data(s.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

func briefStamp(_ date: Date = Date()) -> String {
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd_HHmmss"
    return df.string(from: date)
}

func briefISO(_ date: Date = Date()) -> String {
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
    return df.string(from: date)
}

func jsonOrNull(_ value: String?) -> Any { value ?? NSNull() }

func watermarkJSON(_ watermark: BriefWatermark?) -> Any {
    guard let watermark else { return NSNull() }
    return ["datetime": watermark.datetime, "text": watermark.text] as [String: Any]
}

func ocrScreenLines() -> [GroupOCRLine] {
    let screen = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    let shot = FileManager.default.temporaryDirectory.appendingPathComponent("wechat-brief-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: shot) }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    let rect = "\(Int(screen.minX)),\(Int(screen.minY)),\(Int(screen.width)),\(Int(screen.height))"
    task.arguments = ["-x", "-t", "png", "-R\(rect)", shot.path]
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    do { try task.run(); task.waitUntilExit() }
    catch {
        if !didWarnOCR { diag("screen capture failed: \(error)"); didWarnOCR = true }
        return []
    }
    guard task.terminationStatus == 0,
          let nsImage = NSImage(contentsOf: shot),
          let image = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        if !didWarnOCR {
            diag("screen capture unavailable; speaker labels need Screen Recording permission")
            didWarnOCR = true
        }
        return []
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["ar-SA", "fr-FR", "en-US", "zh-Hans"]
    request.usesLanguageCorrection = false
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    guard (try? handler.perform([request])) != nil else { return [] }
    let scale = screen.width > 0 ? CGFloat(image.width) / screen.width : 1
    var out: [GroupOCRLine] = []
    for obs in request.results ?? [] {
        guard let candidate = obs.topCandidates(1).first else { continue }
        let b = obs.boundingBox
        let x = screen.minX + (b.midX * CGFloat(image.width)) / scale
        let y = screen.maxY - (b.midY * CGFloat(image.height)) / scale
        out.append(GroupOCRLine(text: candidate.string.trimmingCharacters(in: .whitespacesAndNewlines),
                                center: CGPoint(x: x, y: y)))
    }
    return out
}

func normalizeSpeaker(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let junk = CharacterSet(charactersIn: " \t\n\r←→-/\\.,:;!?\"'()[]{}")
    s = s.trimmingCharacters(in: junk)
    let digitPrefix = try! NSRegularExpression(pattern: "^([0-9])(?=[A-Za-z])")
    s = digitPrefix.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "Z")
    let parts = s.split(whereSeparator: { $0 == " " }).map(String.init)
    if parts.count > 1, let last = parts.last, last.count == 1, last.first?.isLetter == true,
       let first = parts.first, first.count >= 3 {
        s = parts.dropLast().joined(separator: " ")
    }
    return s.trimmingCharacters(in: junk)
}

func groupSender(for rowY: CGFloat, in lines: [GroupOCRLine], listFrame: CGRect) -> String {
    for line in lines where !line.text.isEmpty && line.text.count <= 80 {
        guard line.center.x >= listFrame.minX - 4 && line.center.x <= listFrame.maxX + 8 else { continue }
        guard line.center.y >= rowY + 4 && line.center.y <= rowY + 20 else { continue }
        let lower = line.text.lowercased()
        if isTimeSeparator(line.text) || lower.contains("go to the latest message") { continue }
        if line.text.contains(":") || line.text.contains("(") || line.text.contains(")") { continue }
        if lower.contains("association") { continue }
        return line.text
    }
    return ""
}

func isGroupMedia(_ raw: String) -> Bool {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if t.isEmpty { return true }
    let exact = ["image", "photo", "picture", "voice", "audio", "video", "sticker", "gif",
                 "[image]", "[photo]", "[picture]", "[voice]", "[audio]", "[video]",
                 "[sticker]", "[gif]", "[语音]", "[图片]", "[视频]", "[动画表情]"]
    if exact.contains(t) { return true }
    let prefixes = ["[image]", "[photo]", "[picture]", "[voice]", "[audio]", "[video]",
                    "[sticker]", "[gif]", "[语音]", "[图片]", "[视频]", "[动画表情]"]
    if prefixes.contains(where: { t.hasPrefix($0) }) { return true }
    if t.contains("unplayed") { return true }
    if (t.hasPrefix("audio") || t.hasPrefix("voice")) &&
       (t.contains("sec") || t.contains("min") || t.contains("unplayed")) { return true }
    return false
}

func cleanGroupText(_ raw: String) -> String? {
    let lines = raw.components(separatedBy: "\n")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    let body = lines.filter { line in
        let lower = line.lowercased()
        return !(lower.hasPrefix("quote ") && lower.contains("'s message:"))
    }
    guard let first = body.first, !isGroupMedia(first) else { return nil }
    let lowerFirst = first.lowercased()
    let systemMarkers = ["joined the group", "left the group", "recalled a message",
                         "you were mentioned", "added you", " invited ", "加入群聊", "撤回了一条消息"]
    if systemMarkers.contains(where: { lowerFirst.contains($0) }) { return nil }
    return body.joined(separator: "\n")
}

func collectGroupMessages(_ win: AXUIElement, maxScrolls: Int) -> [GroupMessage] {
    guard let list = find(win, "AXList", "Messages") else { fail("message list not found") }
    let lp = point(list), ls = size(list)
    let scrollPoint = CGPoint(x: lp.x + ls.width / 2, y: lp.y + ls.height / 2)

    func jumpToLatest() {
        if let button = find(list, "AXButton", "Go to the latest message") {
            click(center(button))
            usleep(400_000)
        }
        for _ in 0..<25 { scroll(scrollPoint, -600); usleep(15_000) }
        usleep(250_000)
    }

    jumpToLatest()
    usleep(250_000)

    var records: [GroupRecord] = []
    var currentLabel = ""
    var currentDate: Date? = nil

    func add(_ rec: GroupRecord) {
        if let idx = records.firstIndex(where: { old in
            old.title == rec.title &&
            (old.sender == rec.sender || old.sender.isEmpty || rec.sender.isEmpty)
        }) {
            if records[idx].sender.isEmpty && !rec.sender.isEmpty { records[idx].sender = rec.sender }
            if records[idx].timeLabel.isEmpty && !rec.timeLabel.isEmpty {
                records[idx].timeLabel = rec.timeLabel
                records[idx].date = rec.date
            }
            if rec.step < records[idx].step || (rec.step == records[idx].step && rec.y < records[idx].y) {
                records[idx].step = rec.step
                records[idx].y = rec.y
            }
        } else {
            records.append(rec)
        }
    }

    func snapshot(_ step: Int) {
        let frame = CGRect(origin: point(list), size: size(list))
        let ocr = ocrScreenLines()
        for row in realChatRows(list) {
            let title = str(row, kAXTitleAttribute)
            guard !title.isEmpty, size(row).width > 0, size(row).height > 0 else { continue }
            if isTimeSeparator(title) {
                currentLabel = title
                currentDate = dateFromTimestamp(title)
                continue
            }
            let y = point(row).y
            add(GroupRecord(title: title,
                            sender: normalizeSpeaker(groupSender(for: y, in: ocr, listFrame: frame)),
                            timeLabel: currentLabel,
                            date: currentDate,
                            step: step,
                            y: y))
        }
    }

    snapshot(0)
    var stagnant = 0
    for step in 1...maxScrolls {
        scroll(scrollPoint, 200); usleep(20_000)
        usleep(180_000)
        let before = records.count
        snapshot(step)
        if records.count == before { stagnant += 1 } else { stagnant = 0 }
        if stagnant >= 8 { break }
    }
    jumpToLatest()
    snapshot(maxScrolls + 1)

    let ordered = records.sorted { a, b in
        if a.step != b.step { return a.step > b.step }
        return a.y < b.y
    }
    debug("group records=\(records.count) ordered=\(ordered.count)")

    var out: [GroupMessage] = []
    for rec in ordered {
        guard let text = cleanGroupText(rec.title) else { continue }
        let datetime = rec.date.map { dateString($0) } ?? rec.timeLabel
        let rawKey = "\(datetime)|\(text)"
        out.append(GroupMessage(key: briefHash(rawKey),
                                date: rec.date,
                                timeLabel: rec.timeLabel,
                                datetime: datetime,
                                sender: rec.sender,
                                text: text))
    }
    return out
}

func briefStatePath(outDir: URL, chat: String) -> URL {
    outDir.appendingPathComponent("state_\(safeFolderName(chat)).json")
}

func loadBriefState(at url: URL, chat: String) -> BriefState {
    if let data = try? Data(contentsOf: url),
       let decoded = try? JSONDecoder().decode(BriefState.self, from: data),
       decoded.chat == chat {
        return decoded
    }
    return BriefState(chat: chat, updatedAt: "", lastMessageKey: nil, watermark: nil,
                      processedKeys: [], briefingPaths: [], sessionIDs: [])
}

func saveBriefState(_ state: BriefState, at url: URL) throws {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try enc.encode(state)
    try data.write(to: url, options: .atomic)
}

func modelRef(_ value: String?) -> [String: Any]? {
    guard let value, let slash = value.firstIndex(of: "/") else { return nil }
    let provider = String(value[value.startIndex..<slash])
    let id = String(value[value.index(after: slash)...])
    guard !provider.isEmpty, !id.isEmpty else { return nil }
    return ["providerID": provider, "id": id]
}

func httpJSON(_ method: String, _ urlString: String, _ body: [String: Any]?, _ timeout: TimeInterval) throws -> [String: Any] {
    guard let url = URL(string: urlString) else { throw BriefError.message("invalid OpenCode URL") }
    var req = URLRequest(url: url)
    req.httpMethod = method
    req.timeoutInterval = timeout
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let env = ProcessInfo.processInfo.environment
    if let password = env["OPENCODE_SERVER_PASSWORD"], !password.isEmpty {
        let user = env["OPENCODE_SERVER_USERNAME"] ?? "opencode"
        let raw = "\(user):\(password)"
        if let data = raw.data(using: .utf8) {
            req.setValue("Basic \(data.base64EncodedString())", forHTTPHeaderField: "Authorization")
        }
    }
    if let body {
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let sem = DispatchSemaphore(value: 0)
    var responseData: Data?
    var response: HTTPURLResponse?
    var callError: Error?
    URLSession.shared.dataTask(with: req) { data, resp, error in
        responseData = data
        response = resp as? HTTPURLResponse
        callError = error
        sem.signal()
    }.resume()
    sem.wait()
    if let callError { throw callError }
    guard let response else { throw BriefError.message("no HTTP response from OpenCode") }
    guard (200..<300).contains(response.statusCode) else {
        var detail = ""
        if let data = responseData,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let msg = obj["message"] as? String {
            detail = String(msg.prefix(200))
        }
        throw BriefError.message("OpenCode HTTP \(response.statusCode)\(detail.isEmpty ? "" : ": \(detail)")")
    }
    guard let data = responseData, !data.isEmpty else { return [:] }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw BriefError.message("invalid JSON from OpenCode")
    }
    return json
}

func opencodeText(_ content: Any?) -> String? {
    guard let arr = content as? [Any] else { return nil }
    var collected: [String] = []
    for item in arr {
        guard let obj = item as? [String: Any] else { continue }
        if (obj["type"] as? String) == "text", let text = obj["text"] as? String, !text.isEmpty {
            collected.append(text)
        }
        if let part = obj["part"] as? [String: Any],
           (part["type"] as? String) == "text", let text = part["text"] as? String, !text.isEmpty {
            collected.append(text)
        }
    }
    return collected.isEmpty ? nil : collected.joined(separator: "\n")
}

func opencodeBrief(prompt: String, server serverInput: String, model: String?, chat: String, timeout: TimeInterval) throws -> (String, String) {
    let server = serverInput.hasSuffix("/") ? String(serverInput.dropLast()) : serverInput
    var createBody: [String: Any] = ["title": "WeChat briefing \(chat)"]
    if let ref = modelRef(model) { createBody["model"] = ref }
    let created = try httpJSON("POST", "\(server)/api/session", createBody, min(timeout, 60))
    guard let info = created["data"] as? [String: Any], let sessionID = info["id"] as? String else {
        throw BriefError.message("OpenCode did not return a session id")
    }
    do {
        _ = try httpJSON("POST", "\(server)/api/session/\(sessionID)/prompt",
                         ["prompt": ["text": prompt]], min(timeout, 60))
    } catch {
        _ = try httpJSON("POST", "\(server)/api/session/\(sessionID)/prompt",
                         ["text": prompt], min(timeout, 60))
    }
    let deadline = Date().addingTimeInterval(timeout)
    var polls = 0
    while Date() < deadline {
        let remaining = min(30, max(1, deadline.timeIntervalSinceNow))
        let response = try httpJSON("GET", "\(server)/api/session/\(sessionID)/message", nil, remaining)
        var answer: String?
        var lastError = ""
        if let messages = response["data"] as? [Any] {
            for item in messages {
                guard let msg = item as? [String: Any], (msg["type"] as? String) == "assistant" else { continue }
                if let text = opencodeText(msg["content"]) { answer = text }
                if let err = msg["error"] as? [String: Any], let text = err["message"] as? String {
                    lastError = text
                }
            }
        }
        if let answer { return (answer, sessionID) }
        polls += 1
        if !lastError.isEmpty && polls >= 4 {
            throw BriefError.message("OpenCode assistant error: \(String(lastError.prefix(200)))")
        }
        sleep(1)
    }
    throw BriefError.message("OpenCode did not finish within \(Int(timeout))s")
}

func buildBriefPrompt(chat: String, messages: [GroupMessage]) -> String {
    var lines: [String] = []
    lines.append("You are preparing a concise briefing from a read-only WeChat group export.")
    lines.append("Group: \(chat)")
    lines.append("Voice messages and pictures were excluded before this prompt was created.")
    lines.append("Each message below is in chronological order and has the form [timestamp] speaker: text.")
    lines.append("")
    lines.append("Task:")
    lines.append("1. Produce a briefing in Markdown with exactly these sections: Summary, By speaker, Action items, Open questions.")
    lines.append("2. Attribute every important point to the exact speaker name shown below. Do not invent names.")
    lines.append("3. Preserve concrete details exactly: dates, times, numbers, prices, phone numbers, car makes/models, locations, and file names.")
    lines.append("4. Focus on requests, offers, decisions, commitments, problems, and unresolved questions. Ignore greetings and chatter unless they affect action.")
    lines.append("5. Do not translate names. If a message is ambiguous, say so instead of guessing.")
    lines.append("6. Do not mention that you are an AI or describe this prompt. Return only the briefing.")
    lines.append("")
    lines.append("Messages (\(messages.count)):")
    for m in messages {
        let speaker = m.sender.isEmpty ? "unknown" : m.sender
        let text = m.text.replacingOccurrences(of: "\n", with: " ⏎ ")
        lines.append("[\(m.datetime)] \(speaker): \(text)")
    }
    return lines.joined(separator: "\n")
}

func writeBriefJSON(_ value: Any, to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: value,
                                          options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try data.write(to: url, options: .atomic)
}

func cmdBrief(chat: String, days: Int, limit: Int, outDirRaw: String,
              serverRaw: String?, modelRaw: String?, dryRun: Bool,
              includeAll: Bool, timeout: Int) {
    let win = ensureWindow()
    let target = openChat(name: chat, win: win)
    let collected = collectGroupMessages(win, maxScrolls: 400)
    let now = Date()
    let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
    let inWindow = collected.filter { m in
        guard let d = m.date else { return true }
        return d >= cutoff && d <= now.addingTimeInterval(3600)
    }.sorted { a, b in
        let ad = a.date ?? Date.distantPast
        let bd = b.date ?? Date.distantPast
        if ad != bd { return ad < bd }
        if a.datetime != b.datetime { return a.datetime < b.datetime }
        if a.sender != b.sender { return a.sender < b.sender }
        return a.text < b.text
    }
    let fm = FileManager.default
    let outDir = URL(fileURLWithPath: (outDirRaw as NSString).expandingTildeInPath)
    do { try fm.createDirectory(at: outDir, withIntermediateDirectories: true) }
    catch { fail("could not create briefing directory: \(error)") }

    let stateURL = briefStatePath(outDir: outDir, chat: target)
    var state = loadBriefState(at: stateURL, chat: target)
    let processed = includeAll ? Set<String>() : Set(state.processedKeys)
    var candidates = inWindow
    if !includeAll, let watermark = state.watermark {
        candidates = inWindow.filter { !$0.datetime.isEmpty && $0.datetime > watermark.datetime }
    }
    var newMessages = candidates.filter { !processed.contains($0.key) }
    let skippedMedia = collected.count - inWindow.count
    if newMessages.count > limit { newMessages = Array(newMessages.prefix(limit)) }
    let stamp = briefStamp()
    let folder = outDir.appendingPathComponent(safeFolderName(target))
    do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    catch { fail("could not create briefing folder: \(error)") }
    let messagesURL = folder.appendingPathComponent("messages_\(stamp).json")
    let promptURL = folder.appendingPathComponent("prompt_\(stamp).txt")
    let briefingURL = folder.appendingPathComponent("briefing_\(stamp).md")

    do {
        try writeBriefJSON(newMessages.map {
            ["key": $0.key, "datetime": $0.datetime, "time": $0.timeLabel,
             "speaker": $0.sender, "text": $0.text] as [String: Any]
        }, to: messagesURL)
    } catch { fail("could not write brief messages: \(error)") }

    guard !newMessages.isEmpty else {
        emit(["chat": target, "windowDays": days, "collected": collected.count,
              "skippedOutsideWindow": skippedMedia, "newCount": 0, "dryRun": dryRun,
              "statePath": stateURL.path,
               "checkpoint": ["lastAnalyzedAt": state.updatedAt,
                              "lastMessageKey": jsonOrNull(state.lastMessageKey),
                              "watermark": watermarkJSON(state.watermark),
                              "briefingPath": jsonOrNull(state.briefingPaths.last)],
              "messagesPath": messagesURL.path] as [String: Any])
        return
    }

    let prompt = buildBriefPrompt(chat: target, messages: newMessages)
    do { try prompt.write(to: promptURL, atomically: true, encoding: .utf8) }
    catch { fail("could not write brief prompt: \(error)") }

    var sessionID: String?
    if !dryRun {
        let env = ProcessInfo.processInfo.environment
        let server = serverRaw ?? env["OPENCODE_SERVER"] ?? "http://127.0.0.1:4097"
        let model = modelRaw ?? env["OPENCODE_MODEL"]
        do {
            let (answer, sid) = try opencodeBrief(prompt: prompt, server: server, model: model,
                                                  chat: target, timeout: TimeInterval(timeout))
            sessionID = sid
            try answer.write(to: briefingURL, atomically: true, encoding: String.Encoding.utf8)
        } catch {
            fail("briefing failed: \(error)")
        }
        let combined = Array(Set(state.processedKeys + newMessages.map { $0.key }))
        state.processedKeys = Array(combined.suffix(2000))
        state.lastMessageKey = newMessages.last?.key ?? state.lastMessageKey
        if let last = newMessages.last {
            state.watermark = BriefWatermark(datetime: last.datetime, text: last.text)
        }
        state.updatedAt = briefISO()
        state.briefingPaths = Array((state.briefingPaths + [briefingURL.path]).suffix(20))
        state.sessionIDs = Array((state.sessionIDs + [sessionID ?? ""]).filter { !$0.isEmpty }.suffix(20))
        do { try saveBriefState(state, at: stateURL) }
        catch { fail("could not save briefing checkpoint: \(error)") }
    }

    emit(["chat": target, "windowDays": days, "collected": collected.count,
          "skippedOutsideWindow": skippedMedia, "newCount": newMessages.count,
          "dryRun": dryRun, "statePath": stateURL.path,
          "checkpoint": ["lastAnalyzedAt": state.updatedAt,
                         "lastMessageKey": jsonOrNull(state.lastMessageKey),
                         "watermark": watermarkJSON(state.watermark),
                         "briefingPath": jsonOrNull(state.briefingPaths.last),
                         "sessionID": jsonOrNull(sessionID)],
          "messagesPath": messagesURL.path, "promptPath": promptURL.path,
          "briefingPath": dryRun ? NSNull() : (briefingURL.path as Any)] as [String: Any])
}
