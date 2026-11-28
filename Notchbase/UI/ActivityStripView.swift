import SwiftUI

struct ActivityStripView: View {
    var model: NotchViewModel
    var alignment: Alignment

    var body: some View {
        Group {
            switch model.activity {
            case .attention: attention
            case .agents: agents
            case .clock: clock
            case .media: media
            case nil: Color.clear
            }
        }
        .id(model.activity)
        .transition(.asymmetric(insertion: .island.animation(Motion.morph.delay(0.10)),
                                removal: .island.animation(Motion.morph)))
        .animation(Motion.morph, value: model.activity)
    }

    // MARK: - Agents

    @ViewBuilder
    private var agents: some View {
        if let completion = model.agents.announcement {
            if alignment == .leading {
                BrandGlyph(tool: completion.tool, size: 17)
                    .foregroundStyle(Theme.primaryText)
                    .padding(.leading, 8)
                    .help(completion.title)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(red: 0.36, green: 0.86, blue: 0.52))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 9)
                    .help(completion.title)
            }
        }
    }

    @ViewBuilder
    private var attention: some View {
        if let alert = model.agents.currentAttention {
            if alignment == .leading {
                BrandGlyph(tool: alert.tool, size: 17)
                    .foregroundStyle(Theme.warm)
                    .padding(.leading, 8)
                    .help(alert.title)
            } else {
                AttentionBadge(kind: alert.kind)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 9)
                    .help(alert.title)
            }
        }
    }

    // MARK: - Clock

    @ViewBuilder
    private var clock: some View {
        let store = model.clock
        let finished = store.alerting
        let tint = finished || store.timerActive ? Theme.warm : Theme.accent
        if alignment == .leading {
            Image(systemName: finished ? "bell.fill"
                  : store.timerActive ? (store.timerRunning ? "timer" : "pause.fill")
                  : (store.stopwatchRunning ? "stopwatch" : "pause.fill"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.bounce, value: store.timerFinishedAt)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10)
        } else {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                Text(finished ? "0:00"
                     : store.timerActive ? ClockFormat.countdown(store.timerRemaining(at: context.date))
                     : ClockFormat.elapsed(store.stopwatchElapsed(at: context.date), hundredths: false))
                    .font(Typo.digits(13, .semibold))
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 11)
        }
    }

    // MARK: - Media

    @ViewBuilder
    private var media: some View {
        if let playing = model.media.current {
            if alignment == .leading {
                Color.clear
                    .frame(width: 22, height: 22)
                    .artworkSlot()
                    .padding(.leading, 8)
                    .help(playing.title)
            } else {
                AudioBarsView(isAnimating: playing.isPlaying, tint: model.media.artworkAccent)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 9)
                    .help("\(playing.title) — \(playing.artist)")
            }
        }
    }
}

struct AttentionBadge: View {
    var kind: AgentMonitor.Attention.Kind
    var size: CGFloat = 13

    var body: some View {
        Image(systemName: kind == .question ? "questionmark.bubble.fill" : "hand.raised.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(Theme.warm)
            .symbolEffect(.pulse, options: .repeating)
    }
}

struct Meter: View {
    var value: Double
    var tint: Color = Theme.accent
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(tint)
                    .frame(width: max(0, min(1, value)) * proxy.size.width)
            }
        }
        .frame(height: height)
    }
}

struct AudioBarsView: View {
    var isAnimating: Bool
    var tint: Color?

    private struct Bar {
        var base: CGFloat
        var span: CGFloat
        var rate: Double
        var offset: Double
    }

    private let bars = [
        Bar(base: 4.0, span: 5.0, rate: 4.1, offset: 0),
        Bar(base: 2.8, span: 6.4, rate: 5.6, offset: 1.9),
        Bar(base: 3.6, span: 5.4, rate: 4.8, offset: 3.5),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isAnimating)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 1.8) {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                    let wave = (sin(time * bar.rate + bar.offset) + 1) / 2
                    Capsule()
                        .fill(tint ?? Theme.accent)
                        .frame(width: 2, height: isAnimating ? bar.base + bar.span * wave * wave : 2.5)
                }
            }
        }
        .frame(height: 10)
        .animation(.easeOut(duration: 0.22), value: isAnimating)
    }
}

struct ArtworkView: View {
    var image: NSImage?
    var size: CGFloat
    var ring: Color = .clear

    private var identity: ObjectIdentifier? { image.map(ObjectIdentifier.init) }

    var body: some View {
        let shape = ArtworkShape()
        ZStack {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle()
                        .fill(Theme.card)
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.system(size: size * 0.38, weight: .medium))
                                .foregroundStyle(Theme.tertiaryText)
                        }
                }
            }
            .id(identity)
            .transition(.asymmetric(insertion: .scale(scale: 1.18).combined(with: .opacity),
                                    removal: .scale(scale: 0.84).combined(with: .opacity)))
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5) }
        .overlay { shape.strokeBorder(ring, lineWidth: 1) }
        .animation(Motion.morph, value: identity)
        .frame(width: size, height: size)
    }
}

nonisolated struct ArtworkSlotKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

extension View {
    func artworkSlot() -> some View {
        anchorPreference(key: ArtworkSlotKey.self, value: .bounds) { $0 }
    }
}

nonisolated struct ArtworkShape: InsettableShape {
    var ratio: CGFloat = 0.22
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset)
        return RoundedRectangle(cornerRadius: min(rect.width, rect.height) * ratio, style: .continuous)
            .path(in: rect)
    }

    func inset(by amount: CGFloat) -> ArtworkShape {
        var copy = self
        copy.inset += amount
        return copy
    }
}

struct PlaceholderView: View {
    var symbol: String
    var title: String
    var detail: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .light))
                .foregroundStyle(Theme.tertiaryText)
            Text(title)
                .font(Typo.rounded(11.5, .semibold))
                .foregroundStyle(Theme.secondaryText)
            if let detail {
                Text(detail)
                    .font(Typo.rounded(10))
                    .foregroundStyle(Theme.tertiaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(Typo.rounded(11.5, .semibold))
                        .foregroundStyle(Theme.primaryText)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background { Capsule().fill(Theme.cardHover) }
                        .overlay { Capsule().strokeBorder(Theme.stroke, lineWidth: 0.5) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum Format {
    static func time(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }

    static func tokens(_ value: Int) -> String {
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.0fk", Double(value) / 1_000) }
        return "\(value)"
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func relative(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86_400))d"
    }
}
