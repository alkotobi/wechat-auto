# macOS GUI automation / WeChat AX — handoff notes

Created 2026-11-20. Purpose: let a future AI/agent resume this work without rediscovery.

## User's original question

- Can macOS apps be automated by simulating keystrokes/mouse clicks and by reading text areas?
- Difference for native Cocoa apps vs web stacks (Electron)?
- On Windows you can target a control by HWND/"hwid" — what is the macOS equivalent?

## Answers established

- macOS equivalent of Windows HWND control automation is the **Accessibility API (`AXUIElement`)**. You get an element tree, can read attributes, set values, and perform actions (`AXPress`). Requires Accessibility permission.
- Synthetic input: **CGEvent (Quartz)** for mouse/keyboard, `AppleScript`/System Events or JXA for quick GUI scripting, XCTest UI Testing for apps you own.
- Electron: AX tree exists only if renderer accessibility is enabled (`--force-renderer-accessibility`), and is unreliable. Preferred route: launch with `--remote-debugging-port` and use **Chrome DevTools Protocol** (Playwright/Puppeteer `connectOverCDP`) for exact DOM selectors/text.
- Fallback for text that is only drawn on screen: Screen Recording permission + Vision OCR.

## WeChat app analysis (installed locally)

- Path: `/Applications/WeChat.app`, bundle id `com.tencent.xinWeChat`, version `4.1.15` (build `270115`, WeChatBundleVersion `4.1.15.35`), min macOS 12.0.
- **Neither plain Cocoa nor Electron.**
  - Main executable links Cocoa/AppKit/Foundation/WebKit, but contains `FlueMain` and Skia strings.
  - Bundles Chromium-derived components: `mmcronet.framework` (Cronet), `libmmmojo.dylib`, `crashpad_handler`, `libEGL.dylib`, `libGLESv2.dylib`.
  - `WeChatAppEx.app` has bundle id `com.tencent.flue.WeChatAppEx` (mini-programs/web content).
  - No Qt, Electron, CEF strings found; no `.nib`/`.storyboardc` files.
  - Conclusion: Tencent's own **Flue** cross-platform Skia-based UI with Chromium networking/web bits.

## Permission state

- Terminal has Accessibility permission: `AXIsProcessTrusted()` returned `true`.
- Earlier it returned `false` until the user enabled it in System Settings → Privacy & Security → Accessibility.
- If a new process/tool is used, re-check: TCC permission is tied to the responsible app (terminal/editor), not necessarily to each child binary.

## WeChat AX tree structure (verified on the running app)

Main window title `WeChat` (there was also a secondary `Photos and Videos` image-preview window at one point — watch for overlapping windows when clicking by coordinates).

```
AXApplication
└ AXWindow "WeChat"
  ├ AXGroup (sidebar: AXButton "WeChat"/"Contacts"/"Favorites"/"Discover"/"Mobile"/"More")
  └ AXSplitGroup
    ├ AXGroup (right pane)
    │ ├ AXStaticText (chat title header, e.g. "REPORT (6)")
    │ ├ AXButton "Chat History" / "Import chat history from phone" / "Voice Call" / "Chat Info"
    │ ├ AXSplitGroup
    │ │ ├ AXTextArea title = current chat name (compose box, e.g. "REPORT")
    │ │ ├ AXButton "Send Sticker(⌥⌘E)", "Send Favorites Item", "Send File",
    │ │ │  "Screenshot(⌃⌘A)", "Voice Input (Hold Fn)", "Send Voice", "Send"
    │ │ └ AXList title = "Messages"   <-- message history
    │ │    └ AXStaticText per message/time/system notice
    └ AXGroup (left pane)
      ├ AXTextArea title = "Search"
      ├ AXButton "Shortcuts"
      └ AXList title = "Chats"          <-- chat list
         └ AXStaticText per chat: title = "Name\nlast message preview\ntime"
```

Key facts:
- Message text lives in `kAXTitleAttribute` of `AXStaticText`, **not** `kAXValueAttribute` (value is `-`/empty for most items).
- Compose box and search box are `AXTextArea`; their `kAXValueAttribute` is readable and settable via `AXUIElementSetAttributeValue`.
- `AXList` "Messages" and "Chats" children are virtualized: only ~6–9 items exist at a time. Scroll and merge snapshots by title to collect history.
- Chat-list rows and message rows have **no AXPress action**; click them with CGEvent mouse clicks at their AX position/size center.
- No stable per-message AX identifiers — match by title text and/or position.

## Gotchas learned

- The active chat changed unexpectedly between runs (from REPORT to MARINA MOTORS ALGERIE). Always **explicitly select the target chat** and verify the compose box title before reading.
- Raise the WeChat window (`AXUIElementPerformAction(win, kAXRaiseAction)`) before coordinate-based clicking/scrolling; another window (`Photos and Videos`) can be on top and swallow events.
- Scrolling with huge wheel amounts jumped far back in history; smaller increments (200–240 px, repeated) worked.
- Dedupe snapshots by full title string; timestamps appear as their own `AXStaticText` items.
- Placeholder `AXStaticText` children at position (0,0), size 0x0 — skip empty titles.

## Working Swift recipe (verified)

```swift
import ApplicationServices
import AppKit

func str(_ e: AXUIElement, _ k: String) -> String {
  var v: AnyObject?
  guard AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success, let v = v else { return "" }
  return String(describing: v)
}
func point(_ e: AXUIElement) -> CGPoint {
  var v: AnyObject?
  AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &v)
  var p = CGPoint.zero; AXValueGetValue(v as! AXValue, .cgPoint, &p); return p
}
func size(_ e: AXUIElement) -> CGSize {
  var v: AnyObject?
  AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &v)
  var s = CGSize.zero; AXValueGetValue(v as! AXValue, .cgSize, &s); return s
}
func find(_ e: AXUIElement, _ role: String, _ title: String? = nil) -> AXUIElement? {
  if str(e, kAXRoleAttribute) == role && (title == nil || str(e, kAXTitleAttribute) == title!) { return e }
  var kids: AnyObject?
  AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &kids)
  for k in (kids as? [AXUIElement]) ?? [] { if let f = find(k, role, title) { return f } }
  return nil
}
func click(_ p: CGPoint) {
  CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)!
    .post(tap: CGEventTapLocation.cghidEventTap)
  usleep(60000)
  CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)!
    .post(tap: CGEventTapLocation.cghidEventTap)
}
func scroll(_ p: CGPoint, _ amount: Int32) {
  let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                  wheel1: amount, wheel2: 0, wheel3: 0)!
  e.location = p; e.post(tap: CGEventTapLocation.cghidEventTap)
}

let app = NSWorkspace.shared.runningApplications
  .first(where: { $0.bundleIdentifier == "com.tencent.xinWeChat" })!
let root = AXUIElementCreateApplication(app.processIdentifier)
var w: AnyObject?; AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &w)
let win = ((w as? [AXUIElement]) ?? []).first(where: { str($0, kAXTitleAttribute) == "WeChat" })!
AXUIElementPerformAction(win, kAXRaiseAction as CFString); usleep(200_000)

let chats = find(win, "AXList", "Chats")!
var kids: AnyObject?; AXUIElementCopyAttributeValue(chats, kAXChildrenAttribute as CFString, &kids)
let item = ((kids as? [AXUIElement]) ?? []).first { str($0, kAXTitleAttribute).hasPrefix("REPORT\n") }!
let p = point(item), s = size(item)
click(CGPoint(x: p.x + s.width/2, y: p.y + s.height/2)); usleep(500_000)

let list = find(win, "AXList", "Messages")!
// snapshot children, merge titles, scroll with scroll(scrollPoint, 200) repeatedly
```

To write into the compose box (not done in this session):

```swift
AXUIElementSetAttributeValue(textArea, kAXValueAttribute as CFString, "hello" as CFString)
// then post Return via CGEvent, or AXPress the "Send" button
```

## Scratch scripts created (temp dir — may be cleaned by macOS)

Directory: `/var/folders/43/bkwh54p948vdgj1vtrz8r78r0000gn/T/opencode/`

| File | Purpose |
|---|---|
| `axdump.swift` | Shallow tree dump of all WeChat windows; first confirmed AX permission |
| `axdeep.swift` | Deeper filtered dump of main window (text/row/cell/group roles) |
| `axstruct.swift` | Full tree with roles, positions, sizes and action names |
| `axread.swift` | Quick read of text areas + visible static texts |
| `axhistory.swift` | Scroll-and-merge history collector (ran against wrong chat once) |
| `readreport.swift` | **Best one**: raises window, clicks REPORT in chat list, verifies compose title, scrolls/reads messages |

Run with `swift <path>`. Compile-free but requires Accessibility permission for the terminal.

## Result: contents of the REPORT group chat (as read)

- Group created **17:32** today by `Tracy|GroupMerhab@Group Merhab`, who invited SOFIA, Ava, MERHAB NOUREDDINE, and ALi. System note: members are WeCom users.
- Tracy changed group name to **REPORT**; MERHAB NOUREDDINE became group manager.
- **18:00** — file `REPORT-2026-11-20.xlsx` (10.2K).
- Three recalled messages (two by Tracy, one by Ava) — original text unavailable.
- **18:14** — files `TRACY-REPORT-2026-11-20.xlsx` (13.9K) and `AVA-REPORT-2026-11-20.xlsx` (12.9K).
- Last activity **18:17** (Ava's file preview in chat list).
- No plain text messages beyond system notices.

## Suggested next steps

1. Wrap `readreport.swift` into a reusable CLI: `--list-chats`, `--open <name>`, `--read [--all]`, `--send <text>`, with verification of compose title after each open.
2. Add OCR (Vision + Screen Recording permission) for images/voice/file previews that AX cannot expose.
3. For WeChat mini-programs / `WeChatAppEx`, investigate CDP or WebKit debugging instead of AX.
4. Persist the scratch scripts outside `/tmp`-style directories if they need to survive reboots.
