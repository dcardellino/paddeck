# PadDeck plan

PadDeck turns an iPad into a desk panel and control deck for a Mac. The iPad shows live widgets: the Mac's system
stats, AI coding sessions, media, clocks and timers. It also shows Stream Deck-style buttons. A small menu-bar agent
on the Mac supplies the data and runs the actions.

The iPad has two clients:
- **The web panel** is the main one. The agent serves it over HTTPS, and Safari can add it to the Home Screen.
- **The native SwiftUI app** is kept. Getting a native app onto an iPad needs Xcode signing, and a free Apple ID's
  builds expire after 7 days. The web panel needs neither.

It is modelled on [PhoneBox](https://github.com/ersinkoc/phonebox) (MIT), which does this for old Android phones with
a .NET agent and an HTML panel in a WebView. PhoneBox also runs on iPads (in Safari, or an experimental iOS shell),
but as a phone-sized web panel. PadDeck is built for the iPad first:

- **Native rendering** at the display's refresh rate, with low battery use.
- **A big canvas** with several pages, edited on the iPad itself (move and resize like the Home Screen).
- **No setup typing**: Bonjour finds the Mac; pairing is one QR scan or one pasted link.
- **Old iPads welcome**: the app targets iPadOS 15, so a 2014 iPad Air 2 can still be a panel.

## Decisions

| Topic | Choice | Reason |
|---|---|---|
| Host computers | macOS only | iPads pair naturally with Macs. One Swift codebase shares protocol types between the agent and the app, and the agent can use macOS APIs directly (IOKit, CoreAudio, NSWorkspace, Shortcuts, AppleScript). |
| iPad UI | Native SwiftUI | Smooth, battery-friendly, native gestures. Widgets are Swift views. |
| Minimum iPadOS | 15.0 (lowest the Xcode 27 SDK allows) | Repurposing spare iPads is the point. Newer APIs are used behind `#available`. |
| Minimum macOS | 13.0 | `MenuBarExtra` for the agent's menu-bar UI. |
| Transport | TLS 1.2 `ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` over TCP (Network.framework), carrying length-prefixed JSON frames | No third-party code. Mutual authentication from the pre-shared key, forward secrecy from ECDHE. Verified on this Mac: several keys on one listener work, wrong keys and unknown identities are refused. TLS 1.3 refuses external PSKs, so 1.2 it is. |
| Discovery | Bonjour `_paddeck._tcp` (TXT record carries the agent id), with stored addresses as fallback | DHCP address changes don't break the panel. |
| Pairing | A QR code or `paddeck://pair?...` link carrying a 256-bit one-time secret, served by a separate listener that is open only for 5 minutes | A short typed code is not safe as a TLS PSK: one spoofed handshake lets an attacker brute-force it offline. Network.framework also can't tell which PSK a connection used, so pairing gets its own listener. |
| Layout storage | On the iPad (app); for the web panel, `~/Library/Application Support/PadDeck/layout.json`, edited in the menu-bar app's screen editor and served by the agent, with the built-in `Web/Static/layout.json` when there's none | The app edits its layouts on the iPad. Web panels can't keep screens of their own, and editing on the Mac means a big screen, a mouse, and pickers for apps and Shortcuts. A plain file can also be edited by hand or copied to another Mac. |
| Screen changes | The agent checks the file's modification date, size and file number every second, then tells open web panels (`layoutChanged` with the file's hash). They fetch `/layout.json` again and rebuild only what changed | The terminal agent picks up what the menu-bar app's editor saves, without the two talking to each other. Widgets that stay keep their state (a running timer, history charts). |
| Main iPad client | Web panel in Safari, added to the Home Screen | No signing, no 7-day expiry, nothing to install. The agent serves plain HTML, CSS and ES modules, with no build step and no third-party code. |
| Web transport | HTTPS (TLS 1.2+) with a certificate from an agent-made CA. A WebSocket carries the same JSON as the native protocol, Swift's synthesized `Codable` shapes included | Safari needs a secure context for Wake Lock, geolocation and Service Workers. A self-signed leaf can't be trusted on iOS; a CA can, once, through a configuration profile. One message format serves both clients. |
| Web CA | ECDSA P-256, made with CryptoKit; DER written by hand. It has a critical name constraint permitting only `.local`, `localhost` and private, link-local, Tailscale and loopback IPv4 ranges | Trusting a root on the iPad is the risky step. With the constraint, iOS rejects any certificate from this CA for other sites (checked in tests with Apple's trust engine). Keys stay in memory (`SecIdentityCreate`), so no keychain prompts. |
| Web pairing | An 8-character code (31 symbols, about 40 bits), single use, 5 minutes, 10 wrong guesses closes it. It trades for a bearer token, which is the device's 256-bit key | It's typed or carried in the QR link's fragment, so it never crosses the network in cleartext. Unlike a PSK, it can only be guessed online, against the attempt limit. |
| Home Screen hand-over | After pairing, the tab reloads with a single-use claim (24 h) in its address. A Home Screen copy redeems it once for the same token | Home Screen web apps don't share storage with Safari. The token itself never appears in a URL (except the WebSocket's, inside TLS). |
| Plan usage | Claude Code: its status line input, forwarded by a status line command that then runs the user's own. Codex: the last `token_count` event in its newest session logs | Claude Code gives `rate_limits` only to the status line (documented). Codex documents `account/rateLimits/read` only in its experimental `app-server`, which would mean launching a Codex binary and calling OpenAI with the user's login. Its logs hold the same numbers, can be read without either, and nothing leaves the Mac. |
| Agent settings | `~/Library/Application Support/PadDeck/agent.json`, mode 0600 | Holds per-iPad keys; no keychain prompts for an unsigned dev build. |
| Gmail and Google Calendar | Google's own APIs through an OAuth client the user creates (Google Cloud's Personal mode, type Desktop app), with the loopback redirect and PKCE. Scopes: `gmail.metadata`, `calendar.calendarlist.readonly`, `calendar.events.readonly`. Read on the Mac only while a panel shows them; the client and refresh token in `google.json` (0600) | IMAP and app passwords don't work for every account and read whole messages. A PadDeck-owned OAuth client would need Google's security assessment for a restricted Gmail scope; the user's own Personal-mode app needs no review and has no 7-day expiry. Metadata gives sender, subject and date, never message contents. Reading calendars through Google, not macOS Calendar, needs no Calendar permission and no account added to the Mac. |

## Architecture

```mermaid
flowchart LR
  subgraph iPad["iPad (SwiftUI app, iPadOS 15+)"]
    Panel["Pages & widgets<br/>(on-device editor)"] --> Link["AgentLink<br/>Bonjour + reconnect"]
    Panel --> Local(("Local: clock, timers,<br/>calendar, weather"))
  end
  subgraph Mac["Mac (menu-bar agent, macOS 13+)"]
    Editor["Screen editor<br/>(menu-bar app)"] -->|"saves"| LayoutFile[("layout.json")]
    LayoutFile -.->|"checked every second"| Server
    Server["AgentServer<br/>TLS-PSK listener + Bonjour"]
    Server --- Stats["Stats sampler<br/>CPU, GPU, RAM, net, disks, battery"]
    Server --- Media["Media<br/>Music / Spotify"]
    Server --- Actions["Action runner<br/>apps, URLs, Shortcuts, keys, volume"]
    Server --- Claude["Claude Code bridge<br/>sessions, permission prompts, plan usage"]
    Hooks["Claude Code hooks + status line"] -->|"HTTP on 127.0.0.1 only"| Claude
    CodexLogs[("Codex session logs")] -.->|"read every 15 s"| Claude
    Server --- Google["Google service<br/>Gmail every minute, calendars every 5 min,<br/>only while shown"]
    GoogleFile[("google.json<br/>OAuth client, refresh token")] -.-> Google
  end
  Google -->|"HTTPS, read-only scopes"| GoogleAPIs(("Gmail API,<br/>Calendar API"))
  subgraph Safari["iPad (Safari or Home Screen web app)"]
    WebPanel["Web panel<br/>HTML + ES modules"]
    Setup["Setup page<br/>(first time only)"]
  end
  Link -->|"TLS 1.2 ECDHE-PSK, framed JSON"| Server
  WebPanel -->|"HTTPS + WSS, JSON<br/>port 47825"| WebServer["Web server<br/>panel, API, WebSocket"]
  Setup -->|"HTTP, port 47826:<br/>profile with the CA"| SetupServer["Setup server"]
  WebServer --- Server
```

Code layout:

```
Package.swift                SwiftPM: PadDeckKit, PadDeckAgentCore, PadDeckEditor, paddeck-agent, tests
Sources/PadDeckKit/          shared: messages, models (PanelLayout too), framing, TLS-PSK connection, pairing link
Sources/PadDeckAgentCore/    macOS agent: server, pairing, stats, media, actions, Claude bridge, LayoutStore
  Google/                    Gmail and Google Calendar: OAuth sign-in, readers, the polling service
Sources/PadDeckEditor/       the screen editor (SwiftUI for macOS), used by the menu-bar app
Sources/paddeck-agent/       command-line agent (development and headless use)
Apps/project.yml             XcodeGen: the iPad app and the Mac menu-bar app
Apps/iPad/                   SwiftUI iPad app
Apps/Mac/                    SwiftUI menu-bar app wrapping PadDeckAgentCore
```

## Protocol

- One TCP connection per iPad. Each frame is a 4-byte big-endian length followed by a JSON message (max 4 MiB).
- The iPad sends `hello`, then `subscribe` with the topics on screen (`stats`, `media`, `sessions`, `calendar`,
  `mail`), plus `approvals` if it answers Claude Code's permission prompts. The agent samples only what someone is
  looking at; Gmail and Google Calendar are read only while subscribed.
- Live data is pushed: stats once a second, media and sessions on change.
- Commands are `perform(action)`, answered by `actionResult`, and `decide(permission)` for AI permission prompts.
- `ping`/`pong` every 5 s. The iPad reconnects after 15 s without traffic; the agent drops sessions silent for 30 s.
- Message types are Swift enums with synthesized `Codable`; an unknown message is skipped, not fatal.

## Security model

- Every connection authenticates both ways with a per-iPad 256-bit key. Both sides also check that the negotiated
  cipher suite is the ECDHE one and close the connection otherwise.
- Pairing secrets are single-use and expire after 5 minutes. The pairing listener accepts only `pairRequest`.
- Revoking an iPad removes its key, restarts the listener and drops all sessions; the others reconnect on their own.
- On the iPad the key is stored in the Keychain with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
- Shell-command buttons are off until enabled on the Mac. Other actions (apps, URLs, Shortcuts, keys, media, volume)
  are allowed for paired iPads.
- The Claude Code bridge listens on 127.0.0.1 only and needs a per-install secret. Installing the hooks is opt-in,
  backs up `~/.claude/settings.json` and can be undone. If no iPad is connected or nobody answers in time, Claude Code
  shows its normal terminal prompt.
- The status line command carries the same secret and posts only to 127.0.0.1. The user's own status line command
  gets the same input, byte for byte, and what Claude Code shows is its output and exit status. PadDeck's variable
  isn't exported, so scripts it runs don't see it. Uninstalling puts the user's command back. A wrapper someone edited
  by hand is left alone, with an error, rather than guessed at.
- Codex's session logs are read on the Mac only, from the end, and only their usage events are parsed.
- Pairing links only carry private, link-local, Tailscale, loopback and `.local` addresses, and the iPad asks before it
  pairs, so a link from a web page can't point it at a server on the internet without the user noticing.
- **Google.** The OAuth client and refresh token stay in `google.json` (0600, in the 0700 folder); iPads get only
  what the widgets show. The sign-in uses PKCE (S256) and a random `state`, on a listener at 127.0.0.1 with a port
  the system picks, which closes when the sign-in ends; an answer with another `state` is turned away without ending
  it. Scopes are read-only, and Gmail's is metadata only: headers and labels, no message bodies, no search.
  Disconnecting revokes the token at Google. Mail subjects and senders go into the page as text, like everything else.

Web panel:

- **Setup is trust on first use.** The setup page is plain HTTP, so an active attacker on the same network could
  hand out their own profile. The defence is the CA fingerprint: the Mac shows it when pairing, the setup page shows
  it, and iOS shows it in the profile's details. The setup page carries no secrets. The pairing code travels in the
  URL fragment, which browsers never send, and the API, socket and panel files aren't served on the HTTP port.
- **The CA can't be misused for other sites.** Its critical name constraint limits it to local names and private
  addresses, and iOS enforces this. Its private key stays in `web-ca.json` (mode 0600) on the Mac. A leaked key would
  still only let someone impersonate hosts on local networks.
- **Pairing** codes are single use, last 5 minutes, and are compared in constant time. Ten wrong guesses close the
  code. The token is the device's 256-bit key, kept in the page's local storage. Unpairing on either side removes it
  and closes the socket.
- **Other sites can't drive the API.** POSTs must be `application/json`, which forces a CORS preflight that the
  server never answers, and must not carry a foreign `Origin`. The WebSocket refuses foreign origins. Only
  `/api/ping` allows any origin, so the setup page can check trust.
- **Hostile text can't become code.** Session messages, calendar titles and track names go into the page only as
  text (DOM `textContent`, never `innerHTML`). The Content Security Policy allows only the agent's own scripts. A
  script injected into the panel could approve permission prompts, so this rule matters.
- **Weather** comes straight from Open-Meteo, with the location rounded to about 1 km. The location never goes
  through the Mac.

## v1 scope

| Area | Widgets and features |
|---|---|
| System stats | CPU (total, per core, history), memory (used, pressure, swap), GPU utilization, network up/down with history, disks, battery, thermal state, uptime and load |
| Control deck | Buttons that open apps and URLs, run Shortcuts, send key combinations, control media, change volume, mute the microphone, lock the screen or sleep the display; optional shell commands |
| AI coding | Live Claude Code sessions (working, waiting for permission, waiting for input) from Claude Code's hooks; permission prompts answered on the iPad with Allow, Deny or Ask on Mac; plan usage (5-hour and weekly limits) for Claude Code and Codex. Token counts come later (see below) |
| Media & everyday | Now Playing with artwork and controls (Music, Spotify), clock, date, timer, calendar (EventKit on the iPad), weather (Open-Meteo, no key) |

## Claude Code integration

Checked against the hooks documentation (code.claude.com/docs) on 2026-12-19:

- `paddeck-agent hooks install` adds command hooks to `~/.claude/settings.json` that pipe the event JSON to the agent
  with `curl` (and `|| true`, so a stopped agent never breaks Claude Code). Events: `SessionStart`, `SessionEnd`,
  `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `Notification`, `Stop` and `PermissionRequest`.
- **PermissionRequest** is the only blocking hook. If an iPad subscribes to `approvals`, the agent holds the request
  until the iPad answers or the wait ends (60 s by default, `permissionWaitSeconds` in `agent.json`; the hook's own
  timeout is 15 s longer). Allow and Deny return `{"hookSpecificOutput": {"hookEventName": "PermissionRequest",
  "decision": {"behavior": "allow"}}}` (or `deny` with a message). Ask on Mac, a timeout or no iPad return `{}`, which
  lets Claude Code show its normal prompt.
- Session state comes only from hook payloads (`last_assistant_message` on `Stop`, `model` on `SessionStart`,
  `notification_type` on `Notification`). Transcripts are an internal format, so they are not parsed; token usage waits
  for a documented source.
- **Plan usage.** Claude Code gives `rate_limits` only to the status line command: `five_hour` and `seven_day` windows
  on Pro, Max and Ultra plans, and `spend_limit` (dollars, with a daily, weekly or monthly period) behind a gateway
  that caps spending. It leaves out a window once it resets, until the next reply, so the agent keeps the last report
  of such a window and the panel shows it as started over.
  So `hooks install` also sets `statusLine.command`: a short shell command that posts the status line's input to
  `/hooks/claude/status`, then runs the user's own command, if there is one, with the same input through `eval`. The
  user's pipes, `&&` and comments behave as before. `hooks uninstall` restores the original. Installs from before
  the usage widget show as "needs updating" until installed again. The agent keeps the last numbers in `usage.json`,
  so the panel has them after a restart. The format is documented at code.claude.com/docs/en/statusline.
- **Codex** has no hooks for usage. Every 15 s the agent looks at its four most recently written session logs under
  `$CODEX_HOME/sessions` (default `~/.codex/sessions`). It reads each from the end for the last `token_count` event
  whose `rate_limits` belong to the general `codex` limit. Windows are named by length (give or take 5 %), because
  `primary` was the weekly window in older logs. Compressed `.jsonl.zst` logs are at least a week old and skipped.
- Not documented: whether the terminal prompt is usable while a `PermissionRequest` hook is still waiting. Until that
  is known, the wait stays short and the iPad offers Ask on Mac.
- Overlap: Claude Code's own Remote Control already lets claude.ai and the Claude iOS app answer prompts. PadDeck's
  angle is a glanceable desk panel next to the Mac, without a phone in hand.
- Managed Macs may set `allowManagedHooksOnly`, which ignores user hooks; then sessions and prompts won't appear.

## Status (2026-12-20)

Built and tested:

- **Web panel**: the HTTPS/WebSocket server and the name-constrained CA, plus the setup page with its profile
  download. Also code pairing with the Home Screen hand-over, and all five pages with every v1 widget. The panel's
  calendar comes from the Mac via EventKit; its weather comes from Open-Meteo in the browser. Permission prompts,
  settings and offline caching (Service Worker) work too.
- **AI usage widget** on the AI page: Claude Code's and Codex's 5-hour and weekly limits, with reset times and the
  time of each report. It marks windows that have started over since, and says what to do when Claude Code isn't
  set up. It switches to two columns in portrait and gets tighter on 11-inch iPads.
- **Screen editor** in the menu-bar app (**Screens › Customize…**): pages (add, rename, reorder, delete), widgets on
  the grid (add, drag, resize, arrow keys) in landscape and portrait, and buttons (title, icon, color, and an action
  with pickers for apps and Shortcuts and a key recorder). It saves as you go, with undo, and can go back to the
  built-in screens. Open web panels switch to saved screens right away, and the terminal agent serves them too.
- **Calendars per widget**: each Calendar widget shows all calendars, or the ones ticked for it in the editor, from
  this Mac and from Google. Google calendars that aren't ticked in Google Calendar can be chosen too. The editor lists
  the calendars through the agent without asking macOS for access. The agent reads only what the widgets show. An
  event in two calendars is sent once, with the other calendar in `alsoIn`, so each widget filters on its own.
- **Panels follow updates**: the agent writes a digest of the panel's files into the page it serves and into the
  welcome (`panelTag`). A panel that reconnects to an agent serving other files reloads, once nothing would get lost
  (a running or paused timer, a prompt or the settings on screen, typing), and only while the Mac answers. A reload
  that didn't bring the new files isn't repeated for 10 minutes.
- **Gmail and Google Calendar**: a Mail widget (unread count, newest unread conversations, tap to open in Gmail on
  the Mac), and Google's events in the Calendar widget, merged with the Mac's. The menu-bar app's **Google** window
  walks through creating the OAuth client, choosing its file and signing in; `paddeck-agent google` does the same.
  Tested against a stand-in for Google; not yet signed in to a real Google account.
- `swift test` runs 108 tests. They cover real TLS connections, pairing, revocation, the web API and WebSocket
  framing, the JSON shapes, the certificate checks, and permission prompts and plan usage end to end. Also the Codex
  log reader, and the status line wrapper, run through `/bin/sh` against commands with quotes, pipes, comments and
  exit codes. And screens: the layout file round-trips byte for byte, problems are found, widgets are placed, the
  store notices changes from other processes, an open panel gets new screens, and the editor model adds, places,
  undoes and resets. The editor's widget kinds, colors and icons are checked against the web panel's. And Google:
  PKCE against RFC 7636's example, the client file, token and API errors, senders with encoded words, calendar
  events, and a stand-in for Google that the browser sign-in, token refresh, refused sign-ins, disconnecting and the
  panel's mail and calendar messages run against. And the calendars chosen per widget: the layout field, what the
  agent reads for them, events in two calendars, and the editor's choosing. And the version of the panel's files
  that the page and the welcome carry, before and after an update.
  `PADDECK_EDITOR_SNAPSHOTS=<folder> swift test --filter "rendersTheEditor|rendersTheGoogleWindow"` draws the
  editor and the Google window offscreen into PNGs.
  - `scripts/web-test.sh` drives Mobile Safari on the simulator against a real agent. It goes from an untrusted
    certificate to a paired panel, then browses every page in both orientations, answers a permission prompt and
    relaunches Safari. It also checks the usage widget, with Claude Code's numbers posted as its status line would
    and a Codex log written by the script. And it saves changed screens while the panel is open, then checks that a
    renamed page and a new page with a button show up without a reload, on the page it was showing. Gmail and
    Google's events come from `scripts/fake-google.py`. The new page's calendar shows only the two calendars chosen
    for it, one of them not ticked in Google Calendar, which the calendar showing all calendars leaves out. Last, it
    updates the agent as a new build would (a restart, serving a changed copy of the panel's files) and checks that
    the panel reloads itself into the new files, on the same page, but not while its timer runs.

- **Shared package and agent**: protocol, TLS-PSK transport, pairing, Bonjour, stats sampler, media (Music/Spotify),
  actions, the Claude Code bridge and hook installer, and the `paddeck-agent` command line.
- **iPad app**: pairing (camera QR scan, the `paddeck://` link, or a pasted link), reconnecting link, five pages
  (Home, System, Deck, AI, Today) with layouts for landscape, portrait and narrow windows, all v1 widgets, permission
  prompts, settings. `scripts/ui-test.sh` runs a UI test in the simulator against a real agent: it pairs, browses every
  page in both orientations, answers a permission prompt, then relaunches and checks that it reconnects.

The **Mac menu-bar app** (`Apps/Mac`, scheme PadDeckAgent) runs on the development Mac with the real config. It shows:
- status, including the web panel's address
- paired iPads (web and app), with revoke
- a pairing window: web code and QR by default, or the app's QR
- the screen editor's window
- the Google connection, and its setup window
- Claude Code hooks install and remove
- Accessibility status, the shell-button switch and launch at login

The editor itself is tested through its model and offscreen drawing.

Next:
1. Try the web panel on a real iPad (certificate install, Home Screen, Wake Lock) and the menu-bar app on a real Mac.
2. Handle signing and distribution of the agent.
3. Let the native iPad app use the screens from the Mac too (today it keeps its own layouts).

## Milestones

1. **M0 Walking skeleton**: package, protocol, pairing, TLS-PSK connection, Bonjour, iPad app with live CPU and
   memory, a clock and buttons that open apps. Runs in the iPad simulator against the command-line agent.
2. **M1 System stats**: all stats widgets, history charts, iPad layouts for landscape, portrait and Split View.
3. **M2 Control deck**: all action types, Accessibility and Automation permission handling, button editor.
4. **M3 AI coding**: hook installer, session tracking, permission prompts on the iPad, plan usage for Claude Code and
   Codex.
5. **M4 Media & everyday**: Now Playing, volume, timers, calendar, weather.
6. **M5 Editor**: edit mode in the iPad app (move, resize, add, remove, configure), the Mac's screen editor for the web
   panel (done), templates, several pages.
7. **M6 Ship**: menu-bar app polish, signed and notarized agent DMG, TestFlight build of the iPad app.

## Later

- USB-C: usbmuxd only lets the Mac connect *into* the iPad, so the app would listen on loopback and the agent would
  dial in, with TLS end to end through the pipe (PhoneBox's iOS design).
- Several Macs per iPad, with automatic switching.
- Temperatures and fans (private IOKit/SMC APIs), top processes.
- Token counts per day. Codex's usage from `codex app-server` (documented, but experimental), for numbers without a
  local session.
- Home Assistant, MQTT, incoming webhooks.
- iPad as a trackpad or keyboard for the Mac.

## Risks and open questions

- **Now Playing**: macOS 15.4 restricted the private MediaRemote framework, so v1 reads Music and Spotify through
  AppleScript (Automation permission). Other players are controlled with media keys (Accessibility permission).
- **Permissions**: key combinations and media keys need Accessibility; AppleScript needs Automation. The agent has to
  explain and request both.
- **Web panel on real iPads**: certificate trust, Home Screen web apps, Wake Lock and geolocation are only tested
  in the iOS 27.2 simulator so far. Home Screen web apps get no background time, so the panel reconnects whenever it
  comes back to the front.
- **Testing old iPads**: only iOS 26.5 and 27.x simulators are installed. The compiler enforces API availability for
  iPadOS 15, but runtime behaviour there is untested until someone runs it on an old iPad.
- **Installing on an iPad**: a free Apple ID signs builds for 7 days; TestFlight or the App Store needs the $99/year
  Apple Developer Program.
- **Claude Code hooks** may change; the bridge tolerates unknown fields and events.
- **Google.** Setup takes a few minutes in Google Cloud. Personal mode may not be offered for every account (Workspace
  accounts can use an Internal app instead); an External app in testing loses its sign-in after 7 days. Gmail
  refresh tokens also end when the password changes. Google could change Personal mode or the scope rules, and
  nothing here has run against the real Google yet.
- **Usage sources.** Claude Code reports `rate_limits` only on Pro, Max and Ultra plans (or behind a gateway with a
  spending cap), and only after a session's first reply; otherwise the widget says it got none. Codex's log format is internal and has changed several times: flat fields became nested windows,
  `resets_in_seconds` became `resets_at`, and limit ids were added. The reader handles the shapes it knows and skips
  the rest. Both are only as current as the last local reply, so the widget shows the time of each report. Claude's
  limits are shared with claude.ai, so chats there move the numbers between Claude Code's reports.
- **Local Network privacy on the Mac**: macOS drops the agent's replies on LAN addresses until the app it runs under
  is allowed under Privacy & Security › Local Network. The TCP connection still opens, so the iPad sees a stalled TLS
  handshake; it gives up after 8 s, tries the next address and explains the setting. The menu-bar app will ask for this
  permission itself; for the command line it is the terminal app.
