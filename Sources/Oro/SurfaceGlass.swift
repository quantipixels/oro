import AppKit
import SwiftUI

/// Glass for a floating surface: Liquid Glass on macOS 26, the system's blur before it, and a solid
/// fill with Reduce Transparency. `fill` tints the glass so what is on it stays readable.
struct SurfaceGlass<Outline: Shape>: View {
    let shape: Outline
    let fill: Color
    let opaque: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.offscreen) private var offscreen

    var body: some View {
        if reduceTransparency {
            shape.fill(opaque)
        } else if offscreen {
            shape.fill(fill)  // a picture has no desktop behind it to blur
        } else if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: shape).overlay(shape.fill(fill))
        } else {
            Blur().clipShape(shape).overlay(shape.fill(fill))
        }
    }

    private struct Blur: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .popover
            view.blendingMode = .behindWindow
            view.state = .active
            return view
        }
        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

extension EnvironmentValues {
    /// Set while a view is drawn into a picture.
    @Entry var offscreen = false
}
