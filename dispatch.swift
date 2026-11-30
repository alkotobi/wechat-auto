import Foundation

func runCLI() {
    let args = Array(CommandLine.arguments.dropFirst())
    func value(for flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    func has(_ flag: String) -> Bool { args.contains(flag) }
    func intValue(_ flag: String, default defaultValue: Int) -> Int {
        guard let raw = value(for: flag) else { return defaultValue }
        guard let parsed = Int(raw), parsed > 0 else { fail("\(flag) needs a positive integer") }
        return parsed
    }
    if has("--verbose") { verboseOn = true }
    if has("--quiet") { verboseOn = false }
    if has("--debug") { debugOn = true }
    staffCount = intValue("--staff-count", default: 2)

    let valueFlags: Set<String> = ["--chat", "--days", "--date-days", "--eta-days", "--staff-count",
                                   "--out", "--server", "--model", "--limit", "--timeout",
                                   "--to", "--text", "--image", "--message", "--message-file"]
    var positional: [String] = []
    var i = 0
    while i < args.count {
        if args[i].hasPrefix("--") {
            i += valueFlags.contains(args[i]) ? 2 : 1
        } else {
            positional.append(args[i])
            i += 1
        }
    }
    guard let command = positional.first else {
        diag("usage: wechat [--verbose|--quiet|--debug|--staff-count N] <doctor|list-chats|open <name>|read|report|files|people|staff-files|latest|alert-report|brief|send-file|send>")
        exit(2)
    }
    let tail = Array(positional.dropFirst())

    switch command {
    case "doctor":
        cmdDoctor()
    case "list-chats":
        cmdListChats()
    case "open":
        guard let name = tail.first else { fail("open needs a chat name") }
        cmdOpen(name: name)
    case "read":
        cmdRead(chat: value(for: "--chat"),
                days: intValue("--days", default: 7),
                limit: value(for: "--limit").flatMap { Int($0) })
    case "report":
        cmdRead(chat: "REPORT",
                days: intValue("--days", default: 7),
                limit: value(for: "--limit").flatMap { Int($0) })
    case "files":
        let rest = tail
        let explicit = rest.filter {
            $0.lowercased().hasSuffix(".xlsx") || $0.lowercased().hasSuffix(".xls")
        }
        cmdFiles(chat: value(for: "--chat") ?? "REPORT",
                 outDir: value(for: "--out") ?? "data/report-xlsx",
                 explicit: explicit)
    case "people":
        cmdPeople(chat: value(for: "--chat") ?? "REPORT",
                  days: intValue("--days", default: 7))
    case "staff-files":
        cmdStaffFiles(chat: value(for: "--chat") ?? "REPORT",
                      days: intValue("--days", default: 7))
    case "latest-file", "latest":
        guard let worker = tail.first else { fail("latest-file needs a worker name") }
        cmdLatestFile(worker: worker, chat: value(for: "--chat") ?? "REPORT",
                      days: intValue("--days", default: 7),
                      outDir: value(for: "--out") ?? "data/latest")
    case "alert-report":
        cmdAlertReport(chat: value(for: "--chat") ?? "REPORT",
                       sourceDays: intValue("--days", default: 7),
                       dateDays: intValue("--date-days", default: 3),
                       etaDays: intValue("--eta-days", default: 10),
                       outDir: value(for: "--out") ?? "data/alerts")
    case "brief":
        cmdBrief(chat: value(for: "--chat") ?? "DzCarExporters_Association",
                 days: intValue("--days", default: 7),
                 limit: intValue("--limit", default: 500),
                 outDirRaw: value(for: "--out") ?? "data/group-briefings",
                 serverRaw: value(for: "--server"),
                 modelRaw: value(for: "--model"),
                 dryRun: has("--dry-run"),
                 includeAll: has("--all"),
                 timeout: intValue("--timeout", default: 180))
    case "send-file":
        guard let path = tail.first else { fail("send-file needs an xlsx path") }
        cmdSendFile(path: path, recipients: sendFlagValues("--to", args),
                    confirm: has("--confirm"), dryRun: has("--dry-run"),
                    message: value(for: "--message"), messageFile: value(for: "--message-file"),
                    noMessage: has("--no-message"))
    case "send":
        cmdSend(text: value(for: "--text"), imagePath: value(for: "--image"),
                recipients: sendFlagValues("--to", args),
                confirm: has("--confirm"), dryRun: has("--dry-run"))
    default:
        fail("unknown command '\(command)'")
    }
}
