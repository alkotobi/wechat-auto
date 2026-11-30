import Foundation

struct LatestSource {
    let worker: String
    let url: URL
    let fileDate: Date
    let messageTime: String
}

func latestSources(days: Int, chat: String) -> (chat: String, sources: [LatestSource], warnings: [String]) {
    progress("finding latest staff files (target \(staffCount))")
    let win = ensureWindow()
    let target = openChat(name: chat, win: win)
    let found = recentStaffFiles(in: collectMessages(win, maxScrolls: 120, stopForStaffFiles: true, chat: target), days: days, chat: target)
    progress("staff file scan done: \(found.files.count) file(s)")
    debug("staff workers found=\(staffNames(found.files).count)")
    guard let root = wechatFileRoot() else { fail("WeChat file storage not found") }
    var warnings: [String] = []
    var sources: [LatestSource] = []
    for worker in staffNames(found.files) {
        var bestURL: URL?
        var bestDate = Date.distantPast
        var bestIndex = -1
        var bestTime = ""
        for file in found.files where file.worker.caseInsensitiveCompare(worker) == .orderedSame {
            guard let url = resolveFile(name: file.messageName, under: root) else {
                warnings.append("file not found locally: \(file.messageName)")
                continue
            }
            let name = url.lastPathComponent
            guard let date = fileNameDate(name) ?? fileNameDate(file.messageName) else {
                warnings.append("no date in filename: \(name)")
                continue
            }
            let index = fileCopyIndex(name)
            if date > bestDate || (date == bestDate && index > bestIndex) {
                bestURL = url; bestDate = date; bestIndex = index; bestTime = file.messageTime
            }
        }
        if let url = bestURL {
            sources.append(LatestSource(worker: worker, url: url, fileDate: bestDate, messageTime: bestTime))
            progress("latest file selected for staff \(sources.count)/\(staffCount)")
        } else {
            warnings.append("no dated file for worker \(worker)")
        }
    }
    return (target, sources, warnings)
}

func parseAlertDate(_ raw: String) -> Date? {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return nil }
    let formats = ["yyyy/MM/dd", "yyyy-MM-dd", "MM-dd-yy", "MM/dd/yy", "MM-dd-yyyy", "MM/dd/yyyy", "yyyy/M/d", "yyyy-M-d"]
    func shape(_ separator: String, _ first: Int, _ last: Int) -> Bool {
        let parts = t.components(separatedBy: separator)
        return parts.count == 3 && parts[0].count == first && parts[2].count == last
    }
    for format in formats {
        switch format {
        case "yyyy/MM/dd", "yyyy/M/d": guard shape("/", 4, 2) else { continue }
        case "yyyy-MM-dd", "yyyy-M-d": guard shape("-", 4, 2) else { continue }
        case "MM-dd-yy": guard shape("-", 2, 2) else { continue }
        case "MM/dd/yy": guard shape("/", 2, 2) else { continue }
        case "MM-dd-yyyy": guard shape("-", 2, 4) else { continue }
        case "MM/dd/yyyy": guard shape("/", 2, 4) else { continue }
        default: continue
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = Calendar.current.timeZone
        df.dateFormat = format
        df.twoDigitStartDate = Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1))
        if let d = df.date(from: t) { return Calendar.current.startOfDay(for: d) }
    }
    return nil
}

func alertDayDiff(_ from: Date, _ to: Date) -> Int {
    let cal = Calendar.current
    return cal.dateComponents([.day], from: cal.startOfDay(for: from), to: cal.startOfDay(for: to)).day ?? 0
}

func alertHeader(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
}

func alertPaddedRow(_ row: [String], _ count: Int) -> [String] {
    var out = Array(row.prefix(count))
    while out.count < count { out.append("") }
    return out
}

func alertSheetRows(_ url: URL, warnings: inout [String]) -> (header: [String], rows: [[String]])? {
    guard let obj = officeJSON(["excel", "sheets", url.path]), let names = obj["sheets"] as? [String] else {
        warnings.append("could not list sheets: \(url.lastPathComponent)")
        return nil
    }
    let ordered = names.sorted { $0 == "Sheet1" && $1 != "Sheet1" }
    for sheet in ordered {
        guard let read = officeJSON(["excel", "read", url.path, "--sheet", sheet, "--range", "A1:T300"]),
              let raw = read["rows"] as? [[String]] else { continue }
        let rows = compactRows(raw)
        if let i = rows.firstIndex(where: { alertHeaderColumns($0) != nil }) {
            return (rows[i], Array(rows.dropFirst(i + 1)))
        }
    }
    warnings.append("no DATE/ETA header found: \(url.lastPathComponent)")
    return nil
}

func alertHeaderColumns(_ row: [String]) -> (date: Int, eta: Int)? {
    let headers = row.map(alertHeader)
    guard let date = headers.firstIndex(of: "DATE"), let eta = headers.firstIndex(of: "ETA") else { return nil }
    return (date, eta)
}

func alertReasonDays(_ code: String, prefix: String) -> Int? {
    guard code.hasPrefix(prefix), code.hasSuffix("_DAYS") else { return nil }
    let start = code.index(code.startIndex, offsetBy: prefix.count)
    let end = code.index(code.endIndex, offsetBy: -"_DAYS".count)
    return start < end ? Int(code[start..<end]) : nil
}

func alertPlainReason(_ code: String) -> String {
    if let n = alertReasonDays(code, prefix: "DATE_") { return "DATE is exactly \(n) days old" }
    if let n = alertReasonDays(code, prefix: "ETA_WITHIN_") {
        return "ETA is within the next \(n) days (today through day \(n))"
    }
    return code.split(separator: "_").joined(separator: " ").lowercased()
}

func alertPlainReasons(_ codes: String) -> String {
    codes.split(separator: "+").map(String.init).map(alertPlainReason).joined(separator: " and ")
}

func alertInline(_ s: String) -> String {
    s.components(separatedBy: .newlines).joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

func alertCell(_ row: [String], header: [String], named name: String) -> String {
    guard let index = header.map(alertHeader).firstIndex(of: alertHeader(name)), index < row.count else { return "" }
    return alertInline(row[index])
}

func alertBriefingLines(groupRef: String, task: String, who: String, age: Int?, left: Int?) -> [String] {
    let ref = alertInline(groupRef).isEmpty ? "(no GROUP REF)" : alertInline(groupRef)
    let work = task.isEmpty ? "(no task)" : task
    let owner = who.isEmpty ? "(no owner)" : who
    var lines: [String] = []
    if let age { lines.append("⏰ the \(ref) is late by \(age) days task is \(work) should be done by \(owner)") }
    if let left { lines.append("🚢 the \(ref) left \(left) days to ETA and we still in \(work) should be done by \(owner)") }
    return lines
}

func writeAlertWorkbook(_ rows: [[String]], to url: URL) {
    let data = try! JSONSerialization.data(withJSONObject: rows, options: [])
    let json = String(data: data, encoding: .utf8)!
    _ = officeJSON(["excel", "create", url.path, "--sheet", "Alerts", "--rows", json])
}

func cmdAlertReport(chat: String, sourceDays: Int, dateDays: Int, etaDays: Int, outDir: String) {
    let fm = FileManager.default
    let found = latestSources(days: sourceDays, chat: chat)
    guard !found.sources.isEmpty else { fail("no latest staff files found") }
    progress("alert-report: \(found.sources.count) source file(s)")
    var warnings = found.warnings
    let generated = dateString(Date())
    let today = Calendar.current.startOfDay(for: Date())
    var outputRows: [[String]] = [["SOURCE_WORKER", "SOURCE_FILE", "REASON", "WHY_SELECTED", "DATE_AGE_DAYS", "ETA_DAYS_LEFT"]]
    var counts: [String: Int] = [:]
    var ruleCounts: [String: Int] = ["DATE": 0, "ETA": 0]
    var briefingLines: [String] = []
    var sources: [[String: Any]] = []
    for source in found.sources {
        sources.append(["worker": source.worker, "file": source.url.lastPathComponent,
                        "fileDate": dateString(source.fileDate), "source": source.url.path,
                        "messageTime": source.messageTime])
        progress("reading source sheet \(sources.count)/\(found.sources.count)")
        guard let sheet = alertSheetRows(source.url, warnings: &warnings), let columns = alertHeaderColumns(sheet.header) else { continue }
        let header = Array(sheet.header.prefix(20))
        if outputRows[0].count == 6 { outputRows[0].append(contentsOf: header) }
        for row in sheet.rows {
            let dateText = columns.date < row.count ? row[columns.date] : ""
            let etaText = columns.eta < row.count ? row[columns.eta] : ""
            let age = parseAlertDate(dateText).map { alertDayDiff($0, today) }
            let left = parseAlertDate(etaText).map { alertDayDiff(today, $0) }
            var reasons: [String] = []
            var briefingAge: Int?
            var briefingLeft: Int?
            if let age, age == dateDays {
                reasons.append("DATE_\(dateDays)_DAYS")
                ruleCounts["DATE", default: 0] += 1
                briefingAge = age
            }
            if let left, left >= 0 && left <= etaDays {
                reasons.append("ETA_WITHIN_\(etaDays)_DAYS")
                ruleCounts["ETA", default: 0] += 1
                briefingLeft = left
            }
            guard !reasons.isEmpty else { continue }
            let groupRef = alertCell(row, header: sheet.header, named: "GROUP REF")
            let task = alertCell(row, header: sheet.header, named: "TASK")
            let who = alertCell(row, header: sheet.header, named: "WHO")
            briefingLines.append(contentsOf: alertBriefingLines(groupRef: groupRef, task: task, who: who,
                                                                age: briefingAge, left: briefingLeft))
            let codes = reasons.joined(separator: "+")
            let base = [source.worker, source.url.lastPathComponent, codes, alertPlainReasons(codes),
                        age.map { String($0) } ?? "", left.map { String($0) } ?? ""]
            outputRows.append(base + alertPaddedRow(row, header.count))
            counts[source.worker, default: 0] += 1
        }
        let selected = counts[source.worker, default: 0]
        progress("source \(sources.count)/\(found.sources.count) done: \(selected) row(s) selected")
    }
    let out = URL(fileURLWithPath: (outDir as NSString).expandingTildeInPath)
        .appendingPathComponent("alert_report_\(String(generated.prefix(10))).xlsx")
    do {
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }
    } catch { fail("could not prepare alert report path: \(error)") }
    progress("writing workbook with \(outputRows.count - 1) row(s)")
    writeAlertWorkbook(outputRows, to: out)
    guard fm.fileExists(atPath: out.path) else { fail("office-tool did not create \(out.path)") }
    let message = briefingLines.joined(separator: "\n")
    let messageURL = out.deletingPathExtension().appendingPathExtension("txt")
    do {
        if fm.fileExists(atPath: messageURL.path) { try fm.removeItem(at: messageURL) }
        try message.write(to: messageURL, atomically: true, encoding: .utf8)
    } catch { fail("could not write explanation text: \(error)") }
    progress("briefing text written: \(briefingLines.count) line(s)")
    emit(["chat": found.chat, "sourceDays": sourceDays, "dateDays": dateDays, "etaDays": etaDays,
          "generatedAt": generated, "output": out.path, "messagePath": messageURL.path,
          "message": message, "briefingLines": briefingLines, "rowCount": outputRows.count - 1,
          "counts": counts, "ruleCounts": ruleCounts, "sources": sources, "warnings": warnings] as [String: Any])
}
