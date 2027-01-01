# Coding standards

Mechanical invariants (`no_raw_color`, `no_raw_cfequal`) are enforced by `.swiftlint.yml`. For structure and idioms, follow the existing code.

- **Focus belongs to the user.** Paste only to the text box focused when the take started, and never steal focus (alerts, windows) while listening or writing.
- **Never lose dictated text.** Record every take in History, keep it on the clipboard unless the cursor confirms the paste landed, and never overwrite user copies or read concealed clipboard items.
- **Isolate takes and Accessibility.** Each take owns its state; pastes serialize through the queue; Accessibility reads stay off the main thread via `Focus.read`.
- **Be honest about outcomes and hardware.** Report `"Pasted"` only when cursor advancement confirms it (`"Sent"` otherwise), never leave the microphone open while idle, and respect Reduce Motion and Reduce Transparency.
