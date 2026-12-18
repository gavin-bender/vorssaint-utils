# Beacon

Beacon combines this fork’s Command Bar and Dynamic Island in a single local build. Its app identity, preferences and Application Support directory are separate from the regular installation. The default shortcut is **Option–Space**. In OmniWM Dev, open **Vorssaint settings** from the OmniWM menu or the bottom of its Settings sidebar. The hosted launcher shares OmniWM’s menu icon. Standalone builds keep the magnifying glass for search and settings.

The display under the pointer when search opens stays selected for the session. On the built-in PROLED XDR display, a dark Liquid Glass capsule surrounds the camera and places the editable field directly below it. This is an AppKit overlay. An opaque black band covers the camera and island widgets while search is open and fades into glass below. Beacon leaves menu-bar auto-hide unchanged. Native Live Activities can appear above the glass. Displays without a cutout use a translucent field near the top center. The glass and its rim round back into a capsule when the field clears. Reduce Motion skips the corner, opening and closing animations.

“Search or Ask” uses the Command Bar’s local answers. Type an app name and press Return to open it. Use Down in an empty field for suggestions and categories, Command–K for actions, and Escape to back out. Try `100 km to mi` or `2+2*3`. In Command Bar settings, select file search folders, add links or scripts, or change the shortcut. Switch off **Spotlight appearance and island animation** to restore the original Command Bar presentation. Compact mode controls whether an empty search opens with suggestions.

**Enter** opens or activates the selected app normally, even if that takes you to another workspace. **Shift–Enter** requests a new window on the search display’s current workspace, even when the app already has a window there. Clicking an app opens it normally. Selecting a specific window still goes to that window.

With local IPC enabled, OmniWM handles **File → New Window** and can move a newly created window back to the workspace where you pressed Shift–Enter. Without IPC, Beacon can still request a new window directly, but the app controls placement. Zed and VS Code also have command-line support. Safari, Chrome, Finder, Terminal and TextEdit can use macOS Automation, which may prompt on first use. Apps that are closed or have no supported new-window action open normally.

When hosted, Beacon follows OmniWM’s active palette automatically, including live theme changes. Search and the Dynamic Island use its dark colors to keep the camera band black; **Vorssaint settings** uses the matching light or dark accent. Standalone Beacon keeps its original appearance.

Clipboard capture and automatic snippet expansion start off. When bundled, Beacon starts with OmniWM Dev and uses its Accessibility grant. A standalone build needs its own grant for window and menu searches. Avoid running both at once.

## Dynamic Island

Hover over the camera or click the island to open its controls. The Command Bar tile and Option–Space open search. Search temporarily hides the island and its display mirrors. Closing search brings the island back with current activity. The narrow PROLED XDR camera gets a floating capsule with a black camera band. A wide notch keeps the attached outline. The display setting also supports the pointer display and mirrored islands. When macOS reports a privacy/status indicator beside the narrow camera, Beacon leaves it room: the compact activity becomes a circular badge beside the camera (or below the menu bar if there isn’t room). The badge uses one icon, album cover or timer reading, and returns to the full activity strip when the indicator clears. Open panels move below the indicator. Beacon uses window bounds only and does not request screen recording access for this behavior.

In **Vorssaint settings**, select **Dynamic Island** to configure the pages, controls, gestures, activities and companion. Controls, music, mixer, clipboard, captures, files, system, tools, camera, scratchpad, downloads, timer, watch, calendar, notifications and agent usage are available. Calendar, notification reading, download tracking, accessory monitoring, agent history, live audio analysis and lock-screen display stay opt-in. Some features need additional macOS permissions. The Now Playing adapter is included. The privileged fan helper remains outside this build.

## Development

On the build host, run `./build.sh --beacon` in the checkout. It stages `build/stage.noindex/Beacon.app` without installing the app or creating a signing identity. To run the focused tests, use `./build.sh --test-suite=command-bar --test-suite=notch --test-suite=features --test-suite=agents --test-suite=emoji --test-suite=pointer-input --test-suite=preferences`. The notch suite includes the music tests. Pass `--trace-layout` to Beacon to print window and camera geometry to stdout for display diagnostics. Search terms are excluded.
