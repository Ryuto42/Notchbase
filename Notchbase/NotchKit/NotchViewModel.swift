import AppKit
import Observation

@Observable
final class NotchViewModel {
    var state: NotchState = .closed
    var metrics: NotchMetrics
    var tab: NotchTab {
        get { Preferences.shared.isVisible(storedTab) ? storedTab : (Preferences.shared.visibleTabs.first ?? .media) }
        set { storedTab = newValue }
    }

    private var storedTab: NotchTab = Preferences.shared.defaultTab
    var isDropTargeted = false
    var isVisible = false

    @ObservationIgnored let tray = TrayStore()
    @ObservationIgnored let thumbnails = TrayThumbnailer()
    @ObservationIgnored let clipboard = ClipboardStore()
    @ObservationIgnored let media = MediaCoordinator()
    @ObservationIgnored let lyrics = LyricsController()
    @ObservationIgnored let battery = BatteryMonitor()
    @ObservationIgnored let agents = AgentMonitor()
    @ObservationIgnored let calendar = CalendarStore()
    @ObservationIgnored let clock = ClockStore()

    var tabFrames: [NotchTab: CGRect] = [:]
    var hoveredTab: NotchTab?

    var onOpenSettings: (() -> Void)?
    var onOpenProject: ((AgentSession) -> Void)?
    var onClose: (() -> Void)?

    init(metrics: NotchMetrics) {
        self.metrics = metrics
    }

    var bodySize: CGSize {
        Layout.bodySize(for: state, metrics: metrics, tab: tab, activityWidth: activityWidth)
    }

    var activityWidth: CGFloat {
        guard activity == .clock else { return Layout.activityExtraWidth }
        return Layout.clockActivityExtraWidth(hourDigits: clock.hourDigits)
    }

    func sideWidth(for size: CGSize) -> CGFloat {
        max(0, (size.width - metrics.notchSize.width) / 2)
    }

    // MARK: - Activity

    enum Activity: Equatable, Hashable {
        case attention, agents, clock, media
    }

    var activity: Activity? {
        guard Preferences.shared.showActivityStrip else { return nil }
        if agents.currentAttention != nil { return .attention }
        let announced = agents.announcement != nil
        let playing = media.current?.isPlaying == true
        let timing = clock.timerActive || clock.stopwatchActive || clock.alerting

        switch Preferences.shared.activityPriority {
        case .agents:
            if announced { return .agents }
            if timing { return .clock }
            return playing ? .media : nil
        case .media:
            if playing { return .media }
            if timing { return .clock }
            return announced ? .agents : nil
        }
    }
}
