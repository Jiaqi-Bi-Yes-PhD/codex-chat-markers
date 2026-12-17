# Mark Chats in Codex

Give project chats a marker that stays beside the title in its folder. Use the standalone **Marker Settings** window to choose a shape, size and color. Hovering over a chat reveals its outline. A marked chat keeps a filled icon. The background and cutouts pass clicks through to Codex.

Mark Chats in Codex is an independent macOS menu-bar app. It uses the Accessibility API to locate rows and places small, nonactivating buttons over the sidebar. Marking a chat keeps it in its project folder. Codex continues to manage its own chat titles, order and pins.

![Marker Settings showing a rose heart at 16 points](docs/marker-settings.png)

## Install version 1.0.7

Use macOS 13 or later with Xcode Command Line Tools and a Swift compiler. Run these commands in Terminal to build the tagged release and install it in your user Applications folder.

```sh
git clone --branch v1.0.7 https://github.com/Jiaqi-Bi-Yes-PhD/codex-chat-markers.git
cd codex-chat-markers
./build.sh "$HOME/Applications"
open "$HOME/Applications/Mark Chats in Codex.app"
```

If you downloaded the [v1.0.7 source archive](https://github.com/Jiaqi-Bi-Yes-PhD/codex-chat-markers/archive/refs/tags/v1.0.7.zip), open Terminal in the extracted folder and run the last two commands.

## Try it locally

1. Open **Mark Chats in Codex.app**, or choose **Marker Settings…** from its menu-bar star.
2. Under **Apply to**, choose **Default appearance** or an individual chat. Choose a star, heart, crescent moon, diamond, circle or bookmark, then select 10, 12, 16 or 20 pt. Choose a preset color or click the **Custom** color well. The preview updates at the actual marker size, and changes save automatically.
3. Choose **Enable Live Markers…** to use markers in Codex. Allow **Mark Chats in Codex** in **System Settings → Privacy & Security → Accessibility**, then bring Codex forward and expand a project.
4. Click a marker in the sidebar and choose **Use app color** to follow the default color, or pick a color for that chat. **Apply to** in the companion lists marked chats and the most recently visible project chats. Select a chat and choose **Add marker** to apply the defaults, or edit a field to mark and customize it. Each field can independently follow its default. **Remove marker** clears the chat’s marker and overrides.

The menu-bar star also opens an interactive sample project and lets you show marker locations, turn live markers off, or quit. The settings window and its preview work with live markers off. Start with the app in its final location. macOS can require a fresh Accessibility grant after a locally signed rebuild.

## Build and test

For development, clone the repository's main branch or fork it. The build uses AppKit, ApplicationServices, CryptoKit, and SQLite from the macOS SDK.

```sh
./test.sh
./build.sh
open ".build/Mark Chats in Codex.app"
```

The build targets the current Mac’s architecture and signs the bundle locally. The tests exercise the standalone controls, saved settings, upgrades, menu actions, chat identification and marker hit areas. Pass `--preview-png path.png` to render an example of Marker Settings. Use `--require-exposed-fixture` on an unlocked desktop to check native click routing for every shape and size. All test selections use isolated preferences.

## Compatibility

Version 1.0.0 was tested on macOS 26.6.2 with Codex desktop 26.1120.50957. Drawing, window transparency and click validation share the selected marker’s scaled silhouette. A marker fits inside the available indentation and row height. The crescent opening, heart cleft and bookmark notch pass clicks through to Codex. The initial default is a 12-point gold star.

Version 1.0.1 supports both Electron and Chromium accessibility requests and reconnects when Codex starts a new desktop process. The compatibility fix was verified with Codex desktop 26.1123.92249. Version numbers are informational. The companion relies on the project sidebar that Codex exposes to macOS Accessibility, so changes to that structure can require a fix.

Version 1.0.3 fits markers to the space beside each title in a compact sidebar and follows the updated scroll viewport. It uses visible row bounds to place markers when Chromium reports the same expansion state for open and collapsed lists.

Version 1.0.4 moves visible markers with each precise trackpad event and checks their positions against the sidebar in the background. When macOS only identifies the surrounding window, two successive scans of the same chat at the same position restore its marker. A different chat at that position blocks the marker. Clicks resume after scrolling stops.

Version 1.0.5 scrolls the markers together in a single transparent column. It prepares saved markers on nearby rows so they can appear as their titles enter view. When macOS permits it, the companion listens for scroll events delivered to the foreground Codex process. The standard AppKit monitor handles scrolling on other setups. During steady trackpad motion, the companion estimates up to half a display frame of movement, capped at five points. It drops that adjustment on a pause or reversal. Codex and the companion present their frames independently, so brief differences can still occur.

Version 1.0.6 keeps the saved marker and hover control on a project chat when attached chats inherit its title. Where the local catalog identifies attached chats, the companion excludes them from title matching. Existing markers keep their original IDs and appearance.

Version 1.0.7 handles a transparent floating window seen in Codex desktop 26.1212.42035. When this window spans a display, the companion checks whether macOS would route clicks through it to the chat window at the marker and title. These checks send no input. Other windows and interactive panels still block markers where they cover the sidebar.

The initial target is the English project sidebar in the macOS desktop app with bundle identifier `com.openai.codex`. A project must be expanded and its chat row visible. The companion recognizes project lists named **Chats in …**. For a row with a chat URL or UUID, it uses that ID directly. For a button, it matches the accessible title to local chat metadata for that project. Two button-only chats with the same title in the same project are skipped when their IDs are ambiguous. A cloud-only button whose title is absent from the local catalog is also skipped. App updates and other UI languages can require a matching change.

For a count-only compatibility check, keep Codex in the foreground with a project expanded. Run the following from another terminal or with a short delay that lets you return to Codex. Use the path to the exact companion build you authorized.

```sh
report="$(mktemp -t codex-chat-markers)"
sleep 4
open -n -g -W --stdout "$report" -a "$HOME/Applications/Mark Chats in Codex.app" --args --check-sidebar
cat "$report"
```

`accessibility` and `codexInFront` should be true. `codexVersion` reports the detected desktop version. `visibleProjectChats` counts eligible rows. `validatedTargets` counts rows that still match their chat, project and position on a second scan. `isolatedPickerRoundTrip` checks selecting Blue, restoring it, and removing it for one recognized row using temporary preferences. The report contains counts and structural role names. It omits titles, chat identifiers, project paths, and message text.

To test scroll recovery on the current rows, append `--after-scroll` to `--check-sidebar`. With the sidebar still, `trackedRows` and `restoredTargets` should match `validatedTargets`. This checks the live controls and leaves the scroll position in place.

To locate one local chat, launch the authorized companion normally. Run its executable directly with `--locate-chat` and the chat UUID. If starting in Terminal, return to Codex during the short delay.

```sh
sleep 4
"$HOME/Applications/Mark Chats in Codex.app/Contents/MacOS/MarkChatsInCodex" --locate-chat "<chat-UUID>"
```

The running menu-bar app shows the chat's marker for one minute. A successful report requires at least five fresh scans of that chat and five seconds of continuous visibility. It confirms the intended row at the marker's position and checks where macOS routes clicks inside and outside the selected shape, including its cutouts and the chat title. The report includes the shape, actual size, display name and icon bounds. With Codex in front, `scrollSource` identifies which scroll event monitor is active.

## Storage and adaptation

Preferences under `org.codexprojectstars.companion` store the default style and each marker’s overrides under a one-way hash of its chat identity. Custom colors are opaque sRGB. The app retains the bundle identifier used by its earlier **Codex Project Stars** builds, so existing markers and preferences carry forward. The app has no network client. The source uses the public macOS SDK and includes no Codex application assets.

Button matching reads chat IDs, titles, project assignments and working directories from the local Codex catalog. It opens the state database read-only and consults the desktop project metadata and title index under `CODEX_HOME` (by default `~/.codex`). The companion keeps those names in memory, and writes its selections to its own preferences.

- `Sources/MarkerSettings.swift` contains the standalone appearance editor and preview.
- `Sources/Markers.swift` defines shape paths, sizes, colors, defaults and per-chat storage.
- `Sources/Stars.swift` draws the adaptive marker and handles its clicks and sidebar menu.
- `Sources/Sidebar.swift` matches visible project rows and checks the target again at click time.
- `Sources/WindowStack.swift` checks which window is visible at the star and the chat row.
- `Sources/Catalog.swift` resolves project-row buttons against local chat metadata.
- `Sources/App.swift` manages the marker column, scroll events, connection and menu-bar item.
- `Sources/Locator.swift` reveals a particular chat's star and checks its on-screen visibility.
- `Sources/Preview.swift` supplies the interactive sample.

The source is available under the [MIT license](LICENSE).
