# Coding standards

Judgement calls a reviewer checks in Oro. Mechanical checks are in `scripts/check.sh` (called by `build.sh` and `.github/workflows/test.yml`), and pull request checks are in `.github/workflows/pr.yml`.

- **Design values, not raw ones.** Views use names from `Design.swift` and `Brand.swift`. A new colour, opacity, size or timing is added there first, then shown in `Brand/design-system.html`.
- **Rose means listening.** Use rose for listening and the brand; windows follow the system accent. Status colours come from `Status`, one per state.
- **Focus belongs to the user.** Text goes to the text box focused when the take started, and only if that box still has focus. Nothing that takes focus (an alert, a window) may appear while Oro is listening or writing; wait until dictation is finished.
- **Never lose dictated text.** It goes into history, and stays on the clipboard whenever Oro can't be sure the paste landed. Restore the user's clipboard only after the cursor shows the paste landed, and never overwrite something the user copied since. Restore all of it (every item and type) or its plain text, never part of an item, and never read what is marked concealed or auto-generated.
- **Each take carries its own state.** A take's target and text travel with it, never through a shared property a later take can overwrite. Pastes run one at a time through the queue, and every exit from a paste starts the next.
- **Accessibility stays off the main thread.** Accessibility calls wait on another app, so they go through `Focus.read`, with a short messaging timeout. The clipboard, key events and the pill stay on the main thread. A read that must not wait behind an earlier paste (where a take starts) skips the queue.
- **Don't claim what wasn't checked.** "Pasted" means the cursor landed after the text; a field that can't report a cursor gets "Sent". When a check can't be made, say so and keep the text.
- **A key keeps its usual job.** The hotkey counts only after the hold delay (in toggle mode, a lone modifier counts on a clean release), and is dropped when it turns out to be part of a shortcut. Audio is heard from key-down so the first word isn't clipped, but kept only if the press counts; the microphone is never open while idle.
- **Ask before anything disruptive.** Installing an update restarts Oro, so it waits for the user's click. Failures are shown, never only stored.
- **Respect accessibility settings.** With Reduce Motion, fade instead of moving and stop pulsing. Prefer system materials, so Reduce Transparency works for free.
- **Plain words in the interface.** Messages say what happened and what to do next, for example "No text field · text is on the clipboard".
