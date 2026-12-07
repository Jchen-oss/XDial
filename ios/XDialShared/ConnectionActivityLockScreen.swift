import SwiftUI

/// Lock-screen Live Activity banner. Shared with the app so tests can render it
/// at real banner widths, in both languages and at large text sizes.
///
/// Compact layout: row 1 pairs connection state with elapsed time; an optional
/// attention line shows self-check failures; the bottom row pairs the selected
/// scenario (a choice, not a verified exit region) with live speeds when fresh.
/// A speed value and its unit never wrap apart; long text truncates on its own
/// slot instead of squeezing or wrapping speeds.
struct XDialActivityLockScreenView: View {
    let state: XDialConnectionAttributes.ContentState
    let tint: Color

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            DialGlyph(filled: state.phase != .working, color: tint)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(state.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 8)
                    // WidgetKit's ticking text needs a finite width in the archived
                    // Lock Screen layout. Measuring the timer itself with fixedSize
                    // can push the banner's contents outside the card.
                    Text(verbatim: state.connectedAt == nil ? "…" : "88:88:88")
                        .hidden()
                        .overlay(alignment: .trailing) {
                            XDialElapsedText(connectedAt: state.connectedAt)
                                .foregroundStyle(tint)
                        }
                        .font(.system(.subheadline, design: .rounded).weight(.medium).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if let detail = state.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                secondaryRow
            }
        }
        // Past this size the banner stops gaining legibility and starts dropping lines.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var secondaryRow: some View {
        if !state.scenarioName.isEmpty, state.hasSpeed {
            // Keep scenario and speeds on one line: prefer full units, fall back to
            // compact units before truncating a long scenario, and never wrap speeds.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    scenarioText.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 10)
                    speedPair(compact: false)
                }
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    scenarioText.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 10)
                    speedPair(compact: true)
                }
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    scenarioText
                    Spacer(minLength: 10)
                    speedPair(compact: true)
                        .layoutPriority(1)
                }
            }
        } else if !state.scenarioName.isEmpty {
            scenarioText
        } else if state.hasSpeed {
            ViewThatFits(in: .horizontal) {
                speedPair(compact: false)
                speedPair(compact: true)
            }
        } else if state.connectedAt != nil {
            speedPair(compact: true).hidden()
        }
    }

    private var scenarioText: some View {
        Text(state.scenarioName)
            .font(.caption)
            .foregroundStyle(.white.opacity(0.7))
            .lineLimit(1)
    }

    private func speedPair(compact: Bool) -> some View {
        XDialSpeedPair(
            download: state.downloadBytesPerSecond,
            upload: state.uploadBytesPerSecond,
            tint: tint,
            compact: compact
        )
        .foregroundStyle(.white.opacity(0.78))
    }
}

/// Elapsed time since connecting; the system refreshes it every second.
struct XDialElapsedText: View {
    let connectedAt: Date?

    var body: some View {
        if let connectedAt {
            Text(timerInterval: connectedAt...Date.distantFuture, countsDown: false)
                .multilineTextAlignment(.trailing)
        } else {
            Text("…")
        }
    }
}

/// Download and upload speeds side by side without wrapping apart.
struct XDialSpeedPair: View {
    let download: Double?
    let upload: Double?
    var tint: Color?
    var compact = false
    var vertical = false

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: compact ? 8 : 10))
        layout {
            XDialSpeedLabel(symbol: "arrow.down", value: download, tint: tint, compact: compact)
            XDialSpeedLabel(symbol: "arrow.up", value: upload, tint: tint, compact: compact)
        }
    }
}

/// One direction of throughput. The arrow, number and unit stay on one line.
struct XDialSpeedLabel: View {
    let symbol: String
    let value: Double?
    var tint: Color?
    var compact = false

    var body: some View {
        HStack(spacing: 3) {
            if let tint {
                arrow.foregroundStyle(tint)
            } else {
                arrow
            }
            Text(compact ? XDialSpeedFormat.short(value) : XDialSpeedFormat.full(value))
                .font(.system(.caption, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .contentTransition(.identity)
        }
        .fixedSize()
    }

    private var arrow: some View {
        Image(systemName: symbol)
            .font(.caption2.weight(.bold))
    }
}
