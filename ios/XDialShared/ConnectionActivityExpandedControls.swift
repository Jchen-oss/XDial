import AppIntents
import SwiftUI

@available(iOS 18.0, *)
struct XDialActivityExpandedControls: View {
    let state: XDialConnectionAttributes.ContentState
    let tint: Color
    let disconnectTitle: String

    var body: some View {
        if state.hasSpeed {
            ViewThatFits(in: .horizontal) {
                inlineControls(compact: false)
                inlineControls(compact: true)
                VStack(spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        speedPair(compact: true)
                        speedPair(compact: true, vertical: true)
                    }
                    disconnectButton(fillsWidth: true)
                }
            }
        } else {
            disconnectButton(fillsWidth: true)
        }
    }

    private func inlineControls(compact: Bool) -> some View {
        HStack(spacing: 0) {
            speedPair(compact: compact)
            Spacer(minLength: 8)
            disconnectButton(fillsWidth: false)
        }
    }

    private func speedPair(compact: Bool, vertical: Bool = false) -> some View {
        XDialSpeedPair(
            download: state.downloadBytesPerSecond,
            upload: state.uploadBytesPerSecond,
            tint: tint,
            compact: compact,
            vertical: vertical
        )
        .foregroundStyle(.white.opacity(0.82))
    }

    private func disconnectButton(fillsWidth: Bool) -> some View {
        let intent = SetXDialConnectionIntent()
        intent.value = false
        return Button(intent: intent) {
            Label(disconnectTitle, systemImage: "power")
                .font(.caption.weight(.semibold))
                .lineLimit(fillsWidth ? nil : 1)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint(.white)
        .fixedSize(horizontal: !fillsWidth, vertical: false)
    }
}
