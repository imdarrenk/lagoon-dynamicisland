import SwiftUI

/// Island Height and Mirror Size, fitted on the real notch: the island
/// shows the shape being fitted and its bottom edge follows the pointer.
/// This card floats just below with the value, Reset and Done.
struct HeightTunerCard: View {
    @ObservedObject var controller: IslandController

    static let width: CGFloat = 244
    static let height: CGFloat = 92
    static let gap: CGFloat = 12

    var body: some View {
        VStack(spacing: 0) {
            // Grabber: brightens while held.
            Capsule()
                .fill(Color.white.opacity(controller.tuneDragging ? 0.85 : 0.35))
                .frame(width: controller.tuneDragging ? 44 : 36, height: 5)
                .padding(.top, 8)
                .animation(Motion.small, value: controller.tuneDragging)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(controller.tuneTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                    Text(controller.tuneLabel(controller.tuneValue))
                        .font(.system(size: 17, weight: .semibold).monospacedDigit())
                        .tracking(-0.2)
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(value: Double(controller.tuneValue)))
                        .animation(Motion.small, value: controller.tuneValue)
                }
                Spacer(minLength: 0)
                TunerButton(title: "Reset", prominent: false) { controller.resetTune() }
                    .opacity(controller.tuneAtHome ? 0.35 : 1)
                    .disabled(controller.tuneAtHome)
                    .animation(Motion.small, value: controller.tuneAtHome)
                TunerButton(title: "Done", prominent: true) { controller.endTuning() }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            Text(controller.tuneHint)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.top, 6)
                .padding(.bottom, 10)
        }
        .frame(width: Self.width, height: Self.height)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.black)
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        )
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        // The card is a handle too: drag anywhere on it but the buttons.
        .gesture(tunerDrag(controller, minimumDistance: 2))
    }
}

/// Clear surface over the island and the gap below it, so grabbing the
/// island itself (or just under its edge) drags the edge.
struct HeightTunerDragArea: View {
    @ObservedObject var controller: IslandController

    var body: some View {
        Color.clear
            .frame(width: max(controller.shape.outerWidth, HeightTunerCard.width) + 40,
                   height: controller.shape.height + HeightTunerCard.gap)
            .contentShape(Rectangle())
            .gesture(tunerDrag(controller, minimumDistance: 0))
    }
}

@MainActor
private func tunerDrag(_ controller: IslandController, minimumDistance: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
        .onChanged { controller.tuneDragChanged($0.translation.height) }
        .onEnded { _ in controller.tuneDragEnded() }
}

/// Pill button on the black card: press shrinks it instantly.
private struct TunerButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(prominent ? Color.black : Color.white)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(prominent ? Color.white : Color.white.opacity(0.14)))
        }
        .buttonStyle(PressScale())
    }
}

private struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
