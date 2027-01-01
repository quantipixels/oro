# Design

How Oro looks and moves, and why. The values live in `Sources/Oro/Design.swift` (layout, status, motion) and `Sources/Oro/Brand.swift` (name, colours, icon, sounds). `Brand/design-system.html` shows every value and when to use it; open it in a browser. `build.sh` fails if any other file sets a colour or opacity directly.

## Colour

- **Rose `#F06C9B`** is the brand. It means listening. On the pill it is deeper on light glass (`#D3266A`) and lighter on dark (`#FF7DAA`), and shows only while Oro hears you.
- **Windows take no rose.** History and Settings use your Mac's own accent. In light mode a status dot on a window gets a darker outline of its own colour (rose's is `#B0124A`) so each reaches 3:1.
- **The app icon** is a blush wave and cursor (`#FFD3E1`) with round ends and joins on a tile running from `#753064` to plum `#43163B` (solid from 0.7 to 1.0), with a light inner rim (1.2 wide; white at 0.5, 0.06 and 0.22), on Apple's icon grid. The icon is also the logo.
- **On the pill**, the shape says the state. Text, the writing lines and the tick are the main text colour (black .86 or white .9), the text cursor is your system accent, and the exclamation mark is warn (`#B25000` light, `#FFB04A` dark).
- **Status** has one colour per state, shown as a dot on Settings’ Model & Engine page:

| State | Colour | Pulses |
|---|---|---|
| Listening | rose | no |
| Writing | white | yes |
| Downloading | system cyan | yes |
| Needs attention | system orange | no |
| Failed | system red | no |
| Done | system green | no |

- The menu-bar icon is the wave-and-cursor mark (19 × 16) at full height (step 8) while ready, in the menu bar's own black or white, and the same mark in rose while listening. While listening it steps through 9 cached frames (0–8), moving one step every 0.04 s toward the voice level; with Reduce Motion it stays at step 8 and changes only colour. Other states have their own symbols.

## Materials

- **Windows.** History and Settings are solid, `#F5F5F7` light or `#1F1F23` dark, with a clear title bar. In Settings the sidebar and each group are a sheet of white over that; the selected page, switches, ticks and Fix… follow your system accent. Buttons are 24-point capsules (white, or a faint white in dark, with a fine edge; Fix… filled with the accent). Pop-ups and the hotkey field are grey, as wide as their words need. Switches are the small size, and sidebar rows are 34 points high.
- **The controls are macOS 26's** only when the binary says it was built with that SDK or later. `Package.swift` stamps it and `build.sh` checks it.
- **The pill** is light or dark glass, following the Mac: Liquid Glass on macOS 26 and later, the popover material before that, under a fill of (250, 250, 252) at .82 or (26, 26, 31) at .76. It has a half-point outline, a rim that catches the light and a soft shadow, which turns into a rose glow while listening. With Reduce Transparency the fill is solid.
- **The menu-bar panel** is the same glass under a fill of (247, 247, 250) at .80 or (36, 36, 42) at .83, with the pill's rim, a half-point edge and a deeper shadow.
- System materials turn solid by themselves with Reduce Transparency.

## Layout

- Spacing is on a 4-point grid: 2, 4, 8, 12, 16 and 24. The closer two things are related, the smaller the gap. The pill sits 28 points above the Dock.
- Settings is one 706 × 528 window: a 204-point sidebar with General, Microphone & Audio, Model & Engine, Permissions and About, and the chosen page beside it. Each thing has one place. Permissions carries a count while something is missing, and the window then opens on it.

## The History window

560 points wide and resizable. The title and a compact toolbar (Copy, Delete, More, then Search) sit over one list of dictations under day headings: Today, Yesterday, then the day and date. Each row shows the whole text, with the time on the right; the selected one fills with your accent, deepened only as far as white on it needs. More holds Paste Again and Clear All…. A right-click holds Copy, Delete and Paste Again, and ⌘C, Delete, ⌘F, ⌘Z and the arrows work. Delete asks nothing: ⌘Z brings it back until the window closes. Paste Again closes the window and pastes into the app you were in. The toolbar and search field are macOS's own.

## The menu-bar panel

Clicking the icon opens a 328-point panel under it, without taking the front app's place. Top to bottom: the name and the hotkey (the model's status until it is ready, or what is missing and Fix…), the last dictation with Copy and Paste Again, up to four earlier ones and Show All, Microphone and Model (each opens in place), then Settings… and More (Edit words…, What's New, updates, version, Quit). It closes on a click outside, Esc, a second click on the icon or the hotkey. Arrows or Tab move, Return picks.

## The pill's states

| State | Strokes | Words | Right |
|---|---|---|---|
| Listening | wave of 24 bars, following your voice | none | your hotkey, pressed |
| Another microphone, at the start or mid-dictation | shorter wave | Now using <name> | none |
| Writing, loading, downloading | six short lines, lit in turn | the message | none |
| Done | tick | the message | none |
| Click to paste | text cursor | Click a text field to paste | esc, and an accent rim that runs down over 15 s |
| New hotkey | exclamation mark | Press the new hotkey | esc |
| Needs attention, failed | exclamation mark | the message | none |

Settings → General → Show floating overlay turns the pill off, except while you record a new hotkey. A problem, or the request to click a text field, then shows on the menu-bar icon for as long as the pill would have.

## Motion

- The pill rises 8 points into place and sinks back the same way, in 0.22 s with no bounce. A new message during the sink brings it straight back.
- Strokes move from one shape to the next in 0.25 s with no bounce, and follow speech in 0.08 s. The menu-bar wave steps between 9 cached frames (0–8) at one step every 0.04 s while listening and resets to step 8 when listening stops. Messages stay up for 1.5 s, and "Pasted" for 1 s.
- Nothing is redrawn while the pill is still or hidden.
- With Reduce Motion, the pill fades instead of moving, shapes swap at once (the wave still follows your voice), the menu-bar icon stays at step 8 and changes only colour, and dots stop pulsing.
