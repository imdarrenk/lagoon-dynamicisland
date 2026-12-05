import SwiftUI

/// Wings: the camera or microphone glyph in its menu bar colour, and its name.
struct PrivacyCompactView: View {
    @ObservedObject var service: PrivacyService
    let layout: IslandLayout

    var body: some View {
        let camera = service.kind == .camera
        let tint: Color = camera ? .green : .orange
        WingsView(layout: layout, wide: true) {
            Image(systemName: camera ? "video.fill" : "mic.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.bounce, value: service.eventSerial)
        } trailing: {
            Text(camera ? "Camera" : "Microphone")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(camera ? "Camera in use" : "Microphone in use")
    }
}
