import AVFoundation
import SwiftUI

/// Mirror tab: the front camera, flipped like a mirror, filling the island
/// up behind the notch, seen through a glass edge that bends and splits the
/// picture at its rim. A soft black falloff around the camera housing melts
/// the hardware notch into the picture.
struct MirrorTabView: View {
    @ObservedObject var service: MirrorService
    @ObservedObject var controller: IslandController
    let layout: IslandLayout

    var body: some View {
        Group {
            switch service.access {
            case .denied:
                VStack(spacing: 10) {
                    EmptyStateView(symbol: "video.slash", title: "Camera Off",
                                   subtitle: "Allow Dynamic Lake in Privacy & Security › Camera.")
                        .frame(maxHeight: 80)
                    Button("Open Settings") { service.openPrivacySettings() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background { GlassCapsule(tint: .white.opacity(0.08), rim: 0.3) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, layout.notch.height)
            case .noCamera:
                EmptyStateView(symbol: "video.slash", title: "No Camera",
                               subtitle: "Connect a camera to use the mirror.")
                    .padding(.top, layout.notch.height)
            case .unknown, .granted:
                preview
            }
        }
        .onAppear { if controller.state == .expanded { service.start() } }
        .onDisappear { service.stop() }
        .onChange(of: controller.state) { _, s in s == .expanded ? service.start() : service.stop() }
    }

    private var preview: some View {
        let top = controller.layout.expandedMirror.topRadius
        let radius = controller.layout.expandedMirror.bottomRadius
        // Fills the island edge to edge: flush at the top (it runs up behind
        // the notch), rounded with the island at the bottom.
        let picture = UnevenRoundedRectangle(bottomLeadingRadius: radius,
                                             bottomTrailingRadius: radius, style: .continuous)
        return ZStack(alignment: .top) {
            Color(white: 0.06)
            Image(systemName: "web.camera")
                .font(.system(size: 24))
                .foregroundStyle(.white.opacity(0.22))
                .frame(maxHeight: .infinity)
            // Out of the tree before the island closes: an AppKit view
            // inside the closing blur renders as a grey slab. The frozen
            // last frame stands in, so the picture shrinks into the notch.
            if !controller.surfaceGlass, let still = service.still {
                Image(decorative: still, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            if controller.surfaceGlass {
                LensCameraView(frames: service.frames, topRadius: top, bottomRadius: radius)
                    .opacity(service.running ? 1 : 0)
                    .animation(.easeOut(duration: 0.3), value: service.running)
            }
            NotchFade(notch: layout.notch)
            RestartButton { service.restart() }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                // Tucked in near-concentric with the rounded corner, clear
                // of the glass edge.
                .padding(.bottom, max(10, (radius - 13) * 0.8))
                .padding(.trailing, max(12, radius - 8))
        }
        .clipShape(picture)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Camera mirror")
    }
}

/// Small glass button in the corner of the mirror that restarts the camera
/// when the picture doesn't come up.
private struct RestartButton: View {
    let action: () -> Void
    private let spins = State(initialValue: 0)

    var body: some View {
        Button {
            spins.wrappedValue += 1
            Haptics.tap()
            action()
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.rotate, value: spins.wrappedValue)
                .frame(width: 26, height: 26)
                .background { GlassCapsule(tint: .white.opacity(0.08), rim: 0.3) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Restart Camera")
        .accessibilityLabel("Restart camera")
    }
}

/// Darkness pooling around the camera housing: a light veil along the top
/// edge, and a deeper blurred halo hugging the notch, so the picture fades
/// into the hardware instead of being cut by it.
private struct NotchFade: View {
    let notch: CGSize

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(stops: [
                .init(color: .black.opacity(0.75), location: 0),
                .init(color: .black.opacity(0.3), location: 0.5),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .frame(height: notch.height * 1.8)

            // Halo: the notch outline, widened and blurred.
            UnevenRoundedRectangle(bottomLeadingRadius: notch.height * 0.45,
                                   bottomTrailingRadius: notch.height * 0.45, style: .continuous)
                .fill(.black)
                .frame(width: notch.width + 24, height: notch.height + 10)
                .blur(radius: 14)
            UnevenRoundedRectangle(bottomLeadingRadius: notch.height * 0.35,
                                   bottomTrailingRadius: notch.height * 0.35, style: .continuous)
                .fill(.black)
                .frame(width: notch.width + 4, height: notch.height + 2)
                .blur(radius: 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }
}
