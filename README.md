# Oro

Oro is offline dictation for the macOS menu bar. Press a hotkey, speak, and the words are pasted at your cursor.

[TinyASR](https://github.com/dkaraush/tinyasr) (English, ~39 MB, built in) turns speech into text on your Mac right out of the box. For more languages or higher accuracy, [FluidAudio](https://github.com/FluidInference/FluidAudio) models are optional downloads in **Settings → Model & Engine**: Parakeet v3 (25 languages), Parakeet v2 (English) or Cohere Transcribe 2.0 Nano (14 languages). There is no account or cloud; the network is used only to download optional models and check for and download updates.

## Install

Oro needs an Apple Silicon Mac running macOS 14 or later.

1. Download `Oro-<version>.dmg` from [GitHub Releases](https://github.com/quantipixels/oro/releases).
2. Open it and drag Oro to Applications.
3. Open Oro and start dictating right away with the built-in TinyASR model.
4. Optionally, open **Settings → Model & Engine** to download Parakeet v2/v3 or Cohere Transcribe 2.0 Nano.

## Permissions

Oro needs two:

- **Microphone**, to hear you while you dictate. Oro asks for it on first launch.
- **Accessibility**, to see the hotkey and paste into the app you're using. Turn it on with **Fix…** in Settings → Permissions. On macOS 27 it is under Privacy & Security → Device Control and Data Access.

Releases are signed with a Developer ID and notarized by Apple, so Gatekeeper opens them.

macOS ties Accessibility to the app's code signature. If you re-sign Oro with another certificate, the switch can look on while the hotkey does nothing: remove Oro from the list, add it again and reopen it. An ad hoc signature changes on every build, so build with the same certificate each time.

## Use it

Hold the hotkey, speak and let go. The hotkey is fn on a new install. A pill at the bottom of the screen shows when Oro is listening. Press Esc while the pill says Writing… to cancel.

In Settings → General you can:

- choose **Hold to talk** or **Press to start and stop**;
- change the hotkey to any key, and set how long to hold it before Oro listens;
- turn the pill off, or have Oro open at login.

The menu-bar icon opens a panel with recent dictations (Copy, Paste Again), microphone and model pickers, Settings, and More (Edit words…, What's New, updates, Quit). **Show All** opens History to search, copy, paste again or delete.

### Word list

To fix words Oro gets wrong, edit `~/.config/oro/words.txt`, one entry per line:

```
# What Oro hears -> what you want
teh -> the
postgres -> PostgreSQL

# A word or name on its own, for Oro to listen for
Kubernetes

# An empty right side deletes the word
um ->
```

Fixes match whole words and ignore case. TinyASR also uses your word list for context biasing with no extra download. On Parakeet models, turn on **Listen for my words** in **Settings → Model & Engine** for acoustic word spotting (downloads a 100 MB helper model).

## Troubleshooting

- **No text field.** If none was focused, Oro shows "Click a text field to paste". Click one within 15 seconds, or press Esc. The text is also in History. Turn this off in Settings → General.
- **Password fields and terminals.** Oro never pastes into a password field. While Secure Input is on (a password prompt, or a terminal's secure keyboard entry), macOS hides typing from other apps, so the hotkey may not respond. Leave the field or turn the option off.
- **Microphones.** Pick one in the panel or in Settings → Microphone & Audio. If it is unplugged or won't start, Oro uses your Mac's input.
- **Logs.** To see what Oro did in the last hour:

  ```sh
  log show --predicate 'eventMessage CONTAINS "Oro:"' --last 1h
  ```

  Logs never include what you dictated or copied.

## Build from source

```sh
./build.sh
```

Building needs the **macOS SDK 26 or later** (Xcode or its command-line tools). The script builds `Oro.app`, signs it, installs it in `/Applications` and restarts Oro if it was running.

It signs with `ORO_SIGN_IDENTITY` if set, else your Apple Development certificate, else ad hoc. Set `ORO_INSTALL=0` to build without installing.

- `Oro.app/Contents/MacOS/Oro --transcribe clip.wav` checks a model without a microphone.
- `Oro.app/Contents/MacOS/Oro --bench folder` measures speed and accuracy on recordings, each with its expected text beside it (`01.wav`, `01.txt`).

## Non-goals

- No cloud or account: speech is turned into text on your Mac.
- macOS only.
- Not an editor, notes app or meeting recorder: Oro writes into whatever app you're using.
- No plugins or scripting.

## Design and code

- [DESIGN.md](DESIGN.md): how Oro looks and why, and where its values live.
- [CODING_STANDARDS.md](CODING_STANDARDS.md): what a reviewer checks.
- To replace the drawn app icon, put a 1024×1024 `AppIcon.png` in `Brand/`.

## License

[MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
