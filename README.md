# PadDeck

PadDeck turns an iPad into a desk panel and control deck for your Mac. It shows:
- live system stats
- Stream Deck-style buttons
- Claude Code sessions, with their permission prompts
- how much of your Claude Code and Codex plans you've used: the 5-hour and weekly limits
- Now Playing, a clock, timers and weather
- your calendars (the Mac's and Google's) and unread Gmail

It is inspired by [PhoneBox](https://github.com/ersinkoc/phonebox), but built for the iPad.

- **Web panel** (`Sources/PadDeckAgentCore/Web/Static`): the main way in. Safari on the iPad opens it from the Mac
  over HTTPS. Add it to the Home Screen and it runs full screen. There's nothing to install on the iPad and no Apple
  developer account needed. It comes with five pages (Home, System, Deck, AI, Today) laid out for landscape and
  portrait, and you can [change them](#customize-the-screens).
- **iPad app** (`Apps/iPad`): the same panel in native SwiftUI, for iPadOS 15 or later. It needs Xcode signing to get
  onto a real iPad.
- **Mac agent**: a menu-bar app (`Apps/Mac`) or the `paddeck-agent` command line. Both run the same engine,
  `PadDeckAgentCore`, and serve both the web panel and the app.

See [docs/PLAN.md](docs/PLAN.md) for the design, the security model and what comes next.

## Requirements

- macOS 13 or later for the agent. Xcode 16 or later (Swift 6 language mode); tested only with Xcode 27.3.
- An iPad with a current iPadOS and Safari, on the same network as the Mac (or on the same Tailscale network).
- For the Xcode projects: [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

## Run it

1. **Start the agent** and open a pairing code:

   ```sh
   swift run paddeck-agent run --pair
   ```

   It prints a QR code, a setup link and an 8-character code, all valid once for 5 minutes. Type `p` and Return for
   a new code later. Settings and pairings live in `~/Library/Application Support/PadDeck/`. The menu-bar app does the
   same: open scheme **PadDeckAgent** in the Xcode project, then choose **Pair an iPad…** in its menu.

2. **On the iPad**, point the Camera app at the QR code and open the link in Safari. The first time, the setup page
   asks you to trust the Mac's certificate:
   1. Download the profile, and tap **Allow** when Safari asks.
   2. In Settings, tap **Profile Downloaded**, then **Install**.
   3. In **Settings › General › About › Certificate Trust Settings**, turn on **PadDeck CA (your Mac's name)**.

   Go back to Safari. The page notices the trusted certificate, opens the panel over HTTPS and pairs.

3. **Tap Share › Add to Home Screen.** The Home Screen copy opens full screen, keeps the screen on, and stays paired.

When PadDeck on the Mac is updated, open panels reload themselves to match once they reconnect. They wait while the
timer runs or is paused, while a permission prompt or the settings are open, and while you type.

The agent serves the panel on port 47825 (HTTPS) and the setup page on port 47826 (plain HTTP, no secrets on it).
`paddeck-agent certificate` prints the certificate authority. Its fingerprint is also shown by the setup page and by
the Mac when pairing, so you can check you're trusting your own Mac. The certificate only works for `.local` names
and private addresses. It can't be used for other websites, and iOS enforces that.

macOS asks for a few permissions, each only when it's needed:

- **Local Network**: the agent's replies to the iPad. For the command line, allow your terminal app under
  System Settings › Privacy & Security › Local Network. Until then the iPad can't reach the panel.
- **Accessibility**: buttons that press key combinations or media keys.
- **Automation**: reading Now Playing from Music and Spotify (`--no-media` turns this off).
- **Calendars**: only once you tap **Show calendar** (or, with Google connected, **Also show this Mac's calendars**)
  in the panel's calendar widget, or **Allow Access…** in a Calendar widget's settings in the screen editor.
  `--no-calendar` leaves the Mac's calendars out. Google's calendars don't need this permission.

### The native iPad app

```sh
swift run paddeck-agent run --pair-app     # or type `a` while the agent runs
cd Apps && xcodegen generate && open PadDeck.xcodeproj
```

Run the **PadDeck** scheme on your iPad, with your own team and bundle ID prefix set in `Apps/project.yml`, or on an
iPad simulator. Then scan the code with the app's scanner or the Camera app, or paste the link. In the simulator,
start the agent with `--hosts 127.0.0.1` and open the link with `xcrun simctl openurl booted "<link>"`.

## Customize the screens

In the menu-bar app, choose **Customize…** next to **Screens**. The window shows your pages on the left and the
selected page in the middle, drawn the way the iPad shows it:

- **Pages**: add, rename, reorder (drag them in the list) and delete. A panel can have up to 8.
- **Widgets**: add them from **+** in the toolbar. Drag one to move it, drag its corner to resize it, and use the
  arrow keys or Delete for the selected one. Each widget has a spot in landscape and another in portrait: switch
  between them at the top to arrange both.
- **Buttons**: set the title, icon, color and what the button does: open an app (pick it from Applications), open a
  link, run a shortcut from the Shortcuts app, press keys (record them, or pick the modifiers and the key), control
  media or volume, mute the microphone, lock the Mac or turn off the display, or run a shell command (only when
  **Allow shell-command buttons** is on in the menu).
- **Calendars**: a Calendar widget shows all calendars, or only the ones you tick: this Mac's, grouped by account,
  and the connected Google account's, including Google calendars that aren't ticked in Google Calendar. Each Calendar
  widget has its own choice, so one can show work and another home. "All calendars" means all of this Mac's and the
  Google calendars ticked in Google Calendar.

Changes are saved as you make them, and open panels show them right away, without reloading. Undo and redo work as
usual. **Use Built-in Screens…** in the toolbar's menu goes back to the five pages PadDeck comes with; undo brings
yours back.

Your screens are saved in `~/Library/Application Support/PadDeck/layout.json`. Without that file, the panel shows the
built-in screens (`Sources/PadDeckAgentCore/Web/Static/layout.json`). The command-line agent serves the same file and
notices when it changes, so you can edit screens with the app while the agent runs in a terminal (only one of them can
run the panel at a time), or edit the file by hand. If the file can't be read, the iPad gets the built-in screens and
the agent says what's wrong.

In the file, each widget has a `kind` (`clock`, `timer`, `calendar`, `mail`, `weather`, `cpu`, `memory`, `gpu`,
`network`, `disks`, `system`, `nowPlaying`, `volume`, `sessions`, `aiUsage` or `button`) and its spot as `[column, row, width,
height]`, counted from 0: `frame` on a 12 × 8 grid for landscape and `portrait` on an 8 × 12 grid. A calendar can
have `calendars`, the calendars it shows, which the editor fills in: `mac:` and the calendar's identifier on this Mac,
or `google:` and its ID in Google Calendar. Without it, it shows all of them. Buttons also have a `button` with
`title`, `icon` (an SF Symbol name), `color` and `action`:

```json
{"kind": "button", "frame": [0, 4, 2, 2], "portrait": [0, 6, 2, 2],
 "button": {"title": "Screenshot", "icon": "camera.viewfinder", "color": "teal",
            "action": {"keystroke": {"combo": {"key": "4", "modifiers": ["command", "shift"]}}}}}
```

## Gmail and Google Calendar

The **Mail** widget shows how many unread conversations your inbox has, and the newest of them: who sent each one,
its subject and when. Tap one to open it in Gmail on the Mac. With Google connected, the **Calendar** widget shows
your Google calendars' events too (the ones ticked in Google Calendar), with the Mac's if you also allow those. To
show other calendars, or only some, choose them for the widget in the screen editor.

PadDeck signs in to Google with an OAuth client of your own, which you create once in Google Cloud. It asks only to
read: your email's metadata (labels and headers such as From and Subject, never what an email says) and your
calendars. The Mac talks to Google directly, and the iPad gets only what its widgets show.

### Connect

In the menu-bar app, choose **Set Up…** next to **Google** and follow the four steps:

1. **Create the OAuth client.** **Open Google Cloud** goes to Google Cloud's Personal mode, which makes an app that
   only you can sign in to, without a review by Google. Choose **Desktop app** as the application type, accept the
   terms, click **Continue**, then **Download JSON**. Google shows the client secret only once, in that file.
2. **Turn on the APIs.** Open the **Gmail API** and the **Google Calendar API** and click **Enable**, unless Google
   already did.
3. **Choose the file** you downloaded (`client_secret_….json`), or enter the client ID and secret.
4. **Sign In with Google.** Your browser opens Google's sign-in; leave every box ticked. Google then sends the browser
   back to PadDeck on 127.0.0.1, and you can close the tab.

Then add the **Mail** widget to a screen in **Customize Screens** (it's under **Today**).

The command line does the same, also while an agent runs (it notices within a few seconds):

```sh
swift run paddeck-agent google client ~/Downloads/client_secret_….json
swift run paddeck-agent google connect      # opens the browser
swift run paddeck-agent google status
swift run paddeck-agent google disconnect   # signs out at Google too
```

**No Personal mode?** If Google Cloud doesn't offer it for your account, create the client under **Google Auth
Platform** instead:
- Set the audience to **Internal** if your account belongs to a Google Workspace organization. Only its members can
  sign in, and Google doesn't review the app. Otherwise choose **External** and add yourself as a test user. While an
  External app is in testing, Google ends its sign-ins after 7 days, so PadDeck asks you to sign in again weekly.
- Under **Clients**, create one of type **Desktop app** and download its JSON file.
- In a Workspace organization, an administrator can block apps from reading Gmail. If Google refuses the sign-in,
  ask them.

### What PadDeck keeps, and how to stop it

- It reads Gmail every minute and the calendars every five minutes, and only while an iPad shows those widgets. It
  reads only the calendars the Calendar widgets show.
- The OAuth client and the sign-in are in `~/Library/Application Support/PadDeck/google.json`, which only your user can
  read. Tokens never go to the iPad.
- **Disconnect…** in the Google window, or `google disconnect`, revokes PadDeck's access at Google and deletes the
  sign-in. You can also remove the access in your Google Account's security settings.
- If Google stops accepting the sign-in (you removed its access, changed your password, or it went unused for six
  months), the widgets and the menu say so. Sign in again from the menu.
- If an API is turned off in your Google Cloud project, the widget says which one and links to where you turn it on.

## Claude Code

```sh
swift run paddeck-agent hooks install    # or: status, uninstall
```

This backs up `~/.claude/settings.json`, then adds hooks that report each session's state to the agent on 127.0.0.1.
The panel's AI page then shows what every session is doing. When Claude Code asks for permission, the iPad can answer
**Allow**, **Deny** or **Ask on Mac**.

It also sets Claude Code's status line command. Claude Code tells only the status line how much of your plan's
5-hour and weekly limits you've used, so the command passes that on to the agent for the AI usage widget. Then it runs
your own status line command, if you have one, with the same input: your status line looks as before.
`hooks uninstall` puts your command back. Claude Code reports these limits on Pro, Max and Ultra plans, and a spending
cap if your organization sets one through a gateway; with an API key there are none to show.

The widget shows Codex too. The agent reads Codex's usage from its session logs in `~/.codex/sessions` (or
`$CODEX_HOME`), on the Mac only. `--no-codex` turns that off. Both tools report their usage only with each reply, so
the widget shows when each report came in.

Claude Code shows its normal prompt in the terminal if:
- nobody answers within 60 seconds (`permissionWaitSeconds` in `agent.json`)
- no iPad is connected
- the agent isn't running

To keep prompts in the terminal, turn them off in the panel's settings, using the sliders icon at the top right.

## Tests

```sh
swift test                  # protocol, TLS, pairing, certificates, the web API and socket, a permission prompt,
                            # screens, the screen editor, and Gmail and Google Calendar against a stand-in for Google
scripts/web-test.sh shots/  # the web panel in Safari on the simulator, against a real agent, saving screenshots
scripts/ui-test.sh shots/   # the native iPad app in the simulator, against a real agent
```

The Safari test follows the setup page from an untrusted certificate to the paired panel. It browses every page in
both orientations, loads the weather, answers a Claude Code permission prompt while playing Claude Code's part,
changes the screens while the panel is open, then relaunches Safari. Gmail and Google Calendar come from
`scripts/fake-google.py` on 127.0.0.1: no test signs in to Google or reads your mail. Both UI tests use a throwaway agent config, so your real settings aren't touched. The Safari test
changes two things on the simulator and leaves them in place: it trusts the throwaway certificate authority, and it
gives Safari a simulated location.

## Layout

```
Package.swift                SwiftPM: PadDeckKit, PadDeckAgentCore, PadDeckEditor, paddeck-agent, tests
Sources/PadDeckKit/          shared protocol, models (screens too), TLS-PSK connection, pairing links
Sources/PadDeckAgentCore/    the agent: servers, pairing, stats, media, calendar, actions, Claude Code bridge
  Google/                    Gmail and Google Calendar: sign-in, reading, polling
  Web/                       HTTPS and WebSocket server, certificate authority
  Web/Static/                the web panel and setup page (HTML, CSS, JavaScript; no build step)
Sources/PadDeckEditor/       the menu-bar app's screen editor
Sources/paddeck-agent/       command-line agent
Apps/project.yml             XcodeGen project for the iPad app, its UI tests and the Mac menu-bar app
Apps/iPad/                   native iPad app
Apps/Mac/                    menu-bar app
scripts/                     simulator UI tests against a real agent
```
