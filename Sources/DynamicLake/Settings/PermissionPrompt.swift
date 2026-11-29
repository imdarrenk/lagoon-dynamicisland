import AppKit
import SwiftUI

/// A small, friendly window that explains why a permission is needed before
/// macOS shows its own dialog. (Phase 6 folds this into onboarding.)
enum PromptWindow {
    @MainActor
    static func make<V: View>(view: V, title: String) -> NSWindow {
        let host = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: host)
        w.title = title
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.center()
        return w
    }
}

struct AccessibilityPromptView: View {
    let grant: () -> Void
    let keepSystem: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black)
                    .frame(width: 120, height: 34)
                HStack(spacing: 8) {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Capsule().fill(.white.opacity(0.25))
                        .frame(width: 60, height: 5)
                        .overlay(alignment: .leading) {
                            Capsule().fill(.white).frame(width: 38, height: 5)
                        }
                }
                .foregroundStyle(.white)
            }
            .padding(.top, 18)

            Text("Show volume and brightness in the notch")
                .font(.system(size: 15, weight: .semibold))
                .multilineTextAlignment(.center)

            Text("To replace the system overlay, Dynamic Lake needs to detect the volume, brightness and keyboard brightness keys. macOS calls this **Accessibility** access. Dynamic Lake only detects these keys, never what you type.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text("In System Settings, turn on **Dynamic Lake** under Privacy & Security › Accessibility.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button("Keep System Overlay", action: keepSystem)
                Button("Open System Settings", action: grant)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
            .padding(.bottom, 18)
        }
        .padding(.horizontal, 26)
        .frame(width: 380)
    }
}
