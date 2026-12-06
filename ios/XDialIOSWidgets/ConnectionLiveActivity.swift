import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// 连接状态的实时活动：锁屏横幅 + 灵动岛。
struct ConnectionLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: XDialConnectionAttributes.self) { context in
            let state = context.state.displayed(isStale: context.isStale)
            XDialActivityLockScreenView(state: state, tint: Self.tint(for: state.phase))
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state.displayed(isStale: context.isStale)
            let tint = Self.tint(for: state.phase)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    DialGlyph(filled: state.phase != .working, color: tint)
                        .frame(width: 30, height: 30)
                        .padding(.leading, 2)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if let detail = state.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(tint)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        if !state.scenarioName.isEmpty {
                            Text(state.scenarioName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    XDialElapsedText(connectedAt: state.connectedAt)
                        .font(.system(.subheadline, design: .rounded).weight(.medium).monospacedDigit())
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxHeight: .infinity)
                        .padding(.trailing, 2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if state.hasSpeed {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 0) {
                                XDialSpeedPair(
                                    download: state.downloadBytesPerSecond,
                                    upload: state.uploadBytesPerSecond,
                                    tint: tint,
                                    compact: false
                                )
                                .foregroundStyle(.white.opacity(0.82))
                                Spacer(minLength: 8)
                                DisconnectButton(title: context.attributes.disconnectTitle, fillsWidth: false)
                            }
                            HStack(spacing: 0) {
                                XDialSpeedPair(
                                    download: state.downloadBytesPerSecond,
                                    upload: state.uploadBytesPerSecond,
                                    tint: tint,
                                    compact: true
                                )
                                .foregroundStyle(.white.opacity(0.82))
                                Spacer(minLength: 8)
                                DisconnectButton(title: context.attributes.disconnectTitle, fillsWidth: false)
                            }
                        }
                    } else {
                        DisconnectButton(title: context.attributes.disconnectTitle, fillsWidth: true)
                    }
                }
            } compactLeading: {
                // 收起时只放网速：左边下载，右边上传，各看各的。哪一侧没有速度可显示就空着不占地方，
                // 两侧都没有时灵动岛就是原样。
                if let speed = state.compactDownloadSpeed {
                    CompactSpeed(symbol: "arrow.down", value: speed, tint: tint)
                }
            } compactTrailing: {
                if let speed = state.compactUploadSpeed {
                    CompactSpeed(symbol: "arrow.up", value: speed, tint: tint)
                }
            } minimal: {
                DialGlyph(filled: state.phase != .working, color: tint)
                    .frame(width: 20, height: 20)
            }
            .keylineTint(tint)
        }
    }

    static func tint(for phase: XDialConnectionAttributes.Phase) -> Color {
        switch phase {
        case .working: return Color(red: 0.64, green: 0.70, blue: 0.74)
        case .connected: return Color(red: 0.44, green: 0.80, blue: 0.61)
        case .attention: return Color(red: 0.88, green: 0.70, blue: 0.40)
        }
    }
}

private struct DisconnectButton: View {
    let title: String
    var fillsWidth = true

    var body: some View {
        Button(intent: Self.intent) {
            Label(title, systemImage: "power")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint(.white)
        .fixedSize(horizontal: !fillsWidth, vertical: false)
    }

    private static var intent: SetXDialConnectionIntent {
        let intent = SetXDialConnectionIntent()
        intent.value = false
        return intent
    }
}

/// 灵动岛收起时的一侧网速。
/// 灵动岛会按这里内容的宽度伸缩，所以这里既要放得下，也不能比以前更占地方，箭头也一直留着：
/// - 横着的灵动岛：箭头在左、数字在右，宽度跟着数字走；`short` 最多四个字符，最宽也比以前窄。
/// - 竖着的灵动岛（iPhone Duo 等）每侧只有一枚胶囊宽，箭头放旁边连「12K」都放不下，
///   会被截成「…」；这时把小一号的箭头紧贴在数字上面，每侧高 20pt，只比一行字高 5pt。
/// 排法拿最宽的写法去试，只取决于灵动岛的形状，不会因为网速变化而换排法或字号。
private struct CompactSpeed: View {
    let symbol: String
    let value: Double
    let tint: Color

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                arrow(size: 9)
                number(size: 12)
            }
            // 竖着时用小一号的箭头紧贴在数字上面，每侧只比一行字高几个点。
            VStack(spacing: -2) {
                arrow(size: 6, weight: .heavy)
                number(size: 11)
            }
            VStack(spacing: -2) {
                arrow(size: 6, weight: .heavy)
                number(size: 10)
            }
        }
        .foregroundStyle(tint)
    }

    private func arrow(size: CGFloat, weight: Font.Weight = .bold) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: weight))
    }

    private func number(size: CGFloat) -> some View {
        let font = Font.system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
        return WidestDecidesFit {
            Text(XDialSpeedFormat.widestShort).font(font).hidden()
            Text(XDialSpeedFormat.short(value))
                .font(font)
                .contentTransition(.identity)
        }
        .lineLimit(1)
    }
}

/// 第一个子视图是最宽写法的占位，第二个是实际内容。
/// 判断放不放得下（理想宽度）时按占位算，真正排版时按实际内容的大小来，
/// 这样排法稳定，占的地方又不会比实际内容大。
private struct WidestDecidesFit: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let content = subviews[1].sizeThatFits(proposal)
        guard proposal.width == nil else { return content }
        let widest = subviews[0].sizeThatFits(.unspecified)
        return CGSize(width: max(widest.width, content.width), height: content.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let origin = CGPoint(x: bounds.minX, y: bounds.midY)
        for subview in subviews {
            subview.place(at: origin, anchor: .leading, proposal: ProposedViewSize(bounds.size))
        }
    }
}


