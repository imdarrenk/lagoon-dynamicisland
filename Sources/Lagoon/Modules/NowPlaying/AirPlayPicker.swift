import AVKit
import SwiftUI

/// The system AirPlay / audio output picker (same menu as Control Centre).
struct AirPlayPicker: NSViewRepresentable {
    var tint: NSColor = .white

    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        apply(to: v)
        return v
    }

    func updateNSView(_ v: AVRoutePickerView, context: Context) { apply(to: v) }

    private func apply(to v: AVRoutePickerView) {
        v.setRoutePickerButtonColor(tint.withAlphaComponent(0.6), for: .normal)
        v.setRoutePickerButtonColor(tint, for: .normalHighlighted)
        v.setRoutePickerButtonColor(tint, for: .active)
        v.setRoutePickerButtonColor(tint, for: .activeHighlighted)
    }
}
