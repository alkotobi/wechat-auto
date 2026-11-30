import Foundation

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
