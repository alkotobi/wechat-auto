# AGENTS.md — wechat_auto (read every session in this folder)

macOS-only CLI tools (plus an optional MCP server later) that drive the **real WeChat
desktop app** through the Accessibility (AX) API and synthetic input, for an AI agent
to call. This folder currently holds only the research handoff; the tools are to be
built here.

**Source of truth for verified technical findings:** [`WeChat-macOS-AX-automation-handoff.md`](./WeChat-macOS-AX-automation-handoff.md).
Read it before writing any automation code — it contains the exact AX tree, the
working Swift recipe, and the gotchas learned on the live app.

---

## 0. Hard rules (do not break these)

1. **This is the user's real WeChat account.** Never send test/dummy messages to real
   contacts. Confirm the **exact recipient and exact text** with the user before any
   send, then report what was sent and to whom. The only safe no-confirmation target
   is the user's own self-chat / "File Transfer", when one exists.
2. **Read-only by default.** Listing chats and reading messages are always allowed.
   Any write (send, edit, unsend, delete) happens **only** on explicit user instruction.
3. **Never delete, edit, unsend, or recall anything** unless explicitly asked. Never
   bulk-send, forward, or add/remove contacts.
4. **One chat is open at a time**, shared across calls: `open <name>` → then
   `read` / `send`. Always **verify the compose-box title matches the target** after
   opening and before reading or sending — the active chat changes unexpectedly.
5. **Raise and activate the WeChat window before any coordinate-based click/scroll**
   (`AXUIElementPerformAction(win, kAXRaiseAction)` plus `NSRunningApplication.activate()`).
   Raise alone does not always make WeChat frontmost, so clicks can be ignored. A
   secondary "Photos and Videos" window can also sit on top and swallow events.
6. **Accessibility permission is mandatory and tied to the responsible app**
   (terminal/editor), not necessarily to each child binary. Re-check
   `AXIsProcessTrusted()` whenever a new process/tool is used; if it is false, ask the
   user to enable it in System Settings → Privacy & Security → Accessibility.
7. **stdout is payload, stderr is diagnostics.** JSON results go to stdout; logs and
   errors go to stderr. Never leak captured message content into logs.
8. **Never commit** captured chat data, screenshots, session/state files, or anything
   containing private message content. Keep such files gitignored.
9. **macOS-only by design** (AXUIElement, CGEvent, Vision). Do not port to other OSes.

---

## 1. Environment / stack

- **Swift** with `ApplicationServices` (AXUIElement), `AppKit`, `CoreGraphics`
  (CGEvent). No third-party dependencies. Run with `swift <file>` or compile with
  `swiftc`.
- **WeChat:** `/Applications/WeChat.app`, bundle id `com.tencent.xinWeChat`, version
  `4.1.15`. Neither plain Cocoa nor Electron — Tencent's **Flue** Skia-based UI with
  Chromium networking bits (`mmcronet.framework`, `libmmmojo.dylib`, etc.). Its AX
  tree is exposed and usable (verified).
- **WeChat mini-programs / `WeChatAppEx`** (`com.tencent.flue.WeChatAppEx`): AX may be
  missing/unreliable. Investigate CDP / WebKit debugging only when a task needs it.
- **Text that is only drawn on screen** (images, file/voice previews): Vision OCR +
  Screen Recording permission. Add only when AX cannot expose the needed text.

---

## 2. WeChat AX facts (verified — details in the handoff)

- Main window title is `WeChat`. Message text lives in **`kAXTitleAttribute`** of
  `AXStaticText`, **not** `kAXValueAttribute`.
- Compose box and search box are `AXTextArea`; `kAXValueAttribute` is readable and
  settable via `AXUIElementSetAttributeValue`.
- `AXList` "Messages" and "Chats" are **virtualized** (~6–9 children at a time).
  Scroll in small 200–240 px increments and merge snapshots by full title string;
  timestamps are their own `AXStaticText` items.
- Chat-list rows and message rows have **no AXPress action** — click them with a
  CGEvent mouse click at their AX position + size center.
- No stable per-message AX identifiers — match by title text and/or position.
- Skip placeholder `AXStaticText` children at (0,0), size 0, with empty titles.
- Chat-list row title format: `"Name\nlast message preview\ntime"`.

---

## 3. CLI (built: `bin/wechat`)

Swift sources `main.swift`, `alerts.swift`, `send.swift`, `group.swift`, `files.swift`, `dispatch.swift` compiled with `make build` (`swiftc -O`) to `bin/wechat`.
Follow the Go/MCP + CLI pattern of the sibling `whatsapp-agent-tool` and `office-tool`
projects where it fits; the AX layer itself is Swift. `make check` rebuilds and runs
`doctor`. Step-by-step progress goes to stderr by default with elapsed times; pass
`--quiet` (or `WECHAT_QUIET=1`) to suppress it, `--verbose` (or `WECHAT_VERBOSE=1`) to force it.
`--debug` (or `WECHAT_DEBUG=1`) adds sanitized diagnostics. `--staff-count N` (default 2)
controls how many spreadsheet-sending staff contacts file discovery looks for. Never log message content.

| Command | Behaviour |
|---|---|
| `wechat doctor` | JSON: `AXIsProcessTrusted()`, running WeChat process, windows, on-screen state. |
| `wechat list-chats` | JSON list of chats found by scrolling the sidebar: name, preview, time. |
| `wechat open <name>` | Raise/activate WeChat, scroll the sidebar to the top, then scan older chats until the compose-box title matches; stop scrolling immediately on a match. |
| `wechat read [--chat <name>] [--days N] [--limit N]` | Scroll-and-merge message history, dedupe by title, filter to the last N days (default 7), JSON out. |
| `wechat report [--days N]` | Convenience: `read --chat REPORT --days N`. |
| `wechat files [--chat REPORT] [--out DIR] [file.xlsx ...]` | Find xlsx files mentioned in a chat, copy them from WeChat storage to `DIR` (default `data/report-xlsx`), and read every sheet through `office-tool excel sheets/read`. JSON out with non-empty rows only; pass explicit paths to skip chat discovery. Set `OFFICE_TOOL` to override the binary path. |
| `wechat people [--chat REPORT] [--days N] [--staff-count N]` | Scan messages from newest backward and stop once the latest spreadsheet from each of N staff contacts is seen (default 2), then derive worker names from filename prefixes in the rolling N-day window (default 7), skipping generic files such as `REPORT-*.xlsx`. JSON list of names. |
| `wechat staff-files [--chat REPORT] [--days N] [--staff-count N]` | Delete and recreate `./tmp`, create one folder per discovered worker, copy each worker's spreadsheet files from WeChat storage into `tmp/<WORKER>/`, and emit a JSON manifest with counts, paths, and warnings. Refuses to run outside the project directory or if `./tmp` is a symlink. |
| `wechat latest-file <worker> [--chat REPORT] [--days N] [--staff-count N] [--out DIR]` | Find one worker's newest spreadsheet in the rolling N-day window by the date embedded in the filename (with `(n)` duplicate suffix as tie-breaker), copy it to `DIR/<WORKER>` (default `data/latest/<WORKER>`), and emit JSON with fileDate/source/copy paths. Alias: `latest`. |
| `wechat alert-report [--chat REPORT] [--days N] [--date-days X] [--eta-days Y] [--staff-count N] [--out DIR]` | Build `DIR/alert_report_<today>.xlsx` from each worker's newest spreadsheet (default `data/alerts`). Scans newest-to-older and stops once `staffCount` (default 2) contacts' latest spreadsheets are seen. Rows match `DATE` age == X (default 3) or `ETA` within 0...Y days (default 10); adds `REASON` codes, a plain-English `WHY_SELECTED` column, and date/ETA metadata. Also writes `alert_report_<today>.txt` with one static English briefing line per matched rule: DATE problems say `⏰ the <GROUP REF> is late by <N> days task is <TASK> should be done by <WHO>`; ETA problems say `🚢 the <GROUP REF> left <N> days to ETA and we still in <TASK> should be done by <WHO>`. Uses `office-tool` for sheet reads/workbook creation. No LLM involved. |
| `wechat brief [--chat NAME] [--days N] [--limit N] [--out DIR] [--server URL] [--model provider/id] [--all] [--dry-run] [--timeout S]` | Read-only group briefing for `DzCarExporters_Association` (default). Collects who-said-what via AX text + Vision OCR speaker labels, skips voice/media placeholders, sends only unprocessed messages to a local OpenCode server, and writes prompt/messages/briefing/checkpoint under `data/group-briefings/` (gitignored). `--dry-run` never calls AI or updates checkpoint; `--all` ignores the checkpoint. |
| `wechat send-file <xlsx> --to <chat> [--to <chat> ...] [--message TEXT] [--message-file PATH] [--no-message] [--confirm] [--dry-run]` | Send one alert-report xlsx as a WeChat file to exact chats, preceded by the per-row English briefing lines from the companion text. By default it uses the companion `alert_report_<today>.txt` written by `alert-report`; `--message`/`--message-file` override it, `--no-message` disables it. `--dry-run` prints the exact text and plan only; real sending requires `--confirm` and exact compose-title verification. |
| `./alert-and-send.sh [--days N] [--date-days X] [--eta-days Y] [--staff-count N] [--dry-run | --confirm]` | Wrapper: runs `alert-report` then `send-file` to `SOFIA` and `merhab`. Defaults to dry-run; `--confirm` sends the generated report. |

WeChat 4.x stores received files under
`~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/<wxid>/msg/file/YYYY-MM/`.
Duplicate downloads get a `(n)` suffix before the extension, so match base name + suffix.
Keep copies/JSON under `data/` (gitignored). `staff-files` always resets the project-local `tmp/`
(gitignored) before copying; it never deletes anything in WeChat itself.

`wechat brief` uses `screencapture` + Vision OCR because WeChat 4.x group sender labels
are not exposed in the AX tree; Screen Recording permission is required for reliable
speaker names. The local OpenCode server must be started explicitly; set
`OPENCODE_SERVER` (or pass `--server`) and optionally `OPENCODE_MODEL` / `--model`.
The verified local API body is `POST /api/session` with
`{"title": ..., "model": {"providerID": "ollama", "id": "qwen3.8:27b-ctx64"}}`,
then `POST /api/session/{id}/prompt` with `{"prompt": {"text": ...}}`; poll
`GET /api/session/{id}/message` (there is no working `session.wait` in v1.19.0).
Ollama must be running. Checkpoint state lives in
`data/group-briefings/state_<chat>.json`; the watermark timestamp prevents reanalyzing
older messages even when the virtualized AX history returns a different subset.

Conventions:
- Exact-or-error chat matching; never silently guess a chat.
- `open` then **verify compose title** (AXTextArea that is not `Search`) before `read`/`send`.
- `ensureWindow()` reopens WeChat if its window is closed, moves it on-screen if needed,
  raises it, and activates the app — coordinate clicks silently fail when the window is
  off-screen or WeChat is not frontmost.
- In the message list, **positive** wheel delta scrolls toward older messages, negative toward
  newer (opposite of the sidebar). In the sidebar, negative scrolls toward older chats.
- `open` first scrolls the sidebar to the top (positive delta) and then scans older chats;
  it stops immediately when the compose title matches.
- File discovery starts at the newest message and scans backward, stopping as soon as the
  latest spreadsheet from `staffCount` contacts has been seen (default 2).
- Progress/debug logs must contain only counts and identifiers, never captured message content.
- Idempotent, machine-readable commands; non-zero exit + message on failure.
- Keep components small; no file should grow past ~800 lines (mirror sibling tools).

---

## 4. Automation recipe

Use the verified helpers in the handoff (`str`, `point`, `size`, `find`, `click`,
`scroll`). Reference flow from `readreport.swift`:

1. Find the WeChat process by bundle id, create `AXUIElementCreateApplication(pid)`.
2. Get the `AXWindow` titled `WeChat`, perform `kAXRaiseAction`, brief sleep.
3. Find `AXList` titled `Chats`; find the row whose title has the target prefix;
   click its center; verify the compose-box title equals the target.
4. Find `AXList` titled `Messages`; snapshot children; merge titles; scroll +200 px
   and repeat until enough history or no new items.

**Sending files (verified chooser flow):**

1. Click the `Send File` button's inner child at its AX center (outer button has no AXPress action).
2. A native `AXSheet` attached to the WeChat window appears. Press Cmd+Shift+G to open the
   nested "Go to Folder" sheet; paste the absolute xlsx path into its last `AXTextField`
   and press Return. This selects the exact file and enables `Open`.
3. Click `Open`, wait for the chooser to close, then click the main `Send` button's inner child.
   Setting the outer filename field or its row cell directly selects the first file instead —
   never do that. `wechat send-file` enforces exact chat verification and `--confirm`.

---

## 5. Scratch scripts

Temp dir: `/var/folders/43/bkwh54p948vdgj1vtrz8r78r0000gn/T/opencode/` (macOS may
clean it). `readreport.swift` is the best reference. Persist anything that must
survive reboots into this folder instead of `/tmp`-style paths.

---

## 6. Verification

Run `make check` (rebuild + `wechat doctor`) before finishing any change. For a live
read smoke test use `WECHAT_DEBUG=1 ./bin/wechat report --days 7` and confirm the
compose title is `REPORT` and the JSON contains the expected messages. For the worker
pipeline, `./bin/wechat people --chat REPORT --days 7` should list `AVA` and `TRACY`,
then `./bin/wechat staff-files --chat REPORT --days 7` should recreate `tmp/` with one
folder per worker. `./bin/wechat latest-file AVA --chat REPORT --days 7` should copy
`AVA-REPORT-2026-11-20(1).xlsx` to `data/latest/AVA/`. For the alert pipeline,
`./bin/wechat alert-report --chat REPORT --days 7` should create
`data/alerts/alert_report_<today>.xlsx` plus a companion `.txt` explanation, and
`./bin/wechat send-file data/alerts/alert_report_<today>.xlsx --to SOFIA --to merhab --dry-run`
should print the exact explanation text and plan without sending. Never automate sending during tests — the safe
target is the self-chat/"File Transfer" only, with user knowledge.

---

## 7. MCP registration (later)

If an MCP server is added, register it in `~/.config/opencode/opencode.jsonc` using
the absolute binary path, mirroring `office-tool` / `whatsapp-agent-tool`. Rebuild
after every code change since the config points at the built binary.
