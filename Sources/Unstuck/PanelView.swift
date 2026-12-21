import SwiftUI

extension Monitor.Mood {
    var color: Color {
        switch self {
        case .calm: return Color(red: 0.20, green: 0.70, blue: 0.52)
        case .busy: return Color(red: 0.95, green: 0.64, blue: 0.20)
        case .needsYou: return Color(red: 0.93, green: 0.34, blue: 0.29)
        }
    }
}

private let settle = Animation.spring(response: 0.45, dampingFraction: 0.86)

struct PanelView: View {
    let monitor: Monitor
    // The menu bar keeps this view alive while the panel is closed, so anything that loops
    // must be gated on the panel actually being open or it burns CPU all day.
    @State private var open = false
    @State private var opens = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if monitor.issues.isEmpty && monitor.notes.isEmpty {
                CalmState(minutes: monitor.stuckMinutes, trigger: opens)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
            if !monitor.issues.isEmpty {
                PanelSection(title: "Needs you") {
                    ForEach(monitor.issues) { issue in
                        IssueCard(issue: issue, monitor: monitor)
                            .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                    removal: .opacity.combined(with: .scale(scale: 0.94))))
                    }
                }
                .transition(.opacity)
            }
            if !monitor.notes.isEmpty {
                PanelSection(title: "Happening now") {
                    ForEach(monitor.notes) { note in
                        NoteRow(note: note)
                            .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .transition(.opacity)
            }
            if !monitor.handled.isEmpty {
                PanelSection(title: "Handled") {
                    ForEach(monitor.handled.prefix(4)) { entry in
                        HandledRow(entry: entry, isNewest: entry.id == monitor.handled.first?.id)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
            if !monitor.notificationsAllowed {
                NotificationsOff()
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            footer
        }
        .padding(18)
        .frame(width: 356)
        .animation(settle, value: monitor.issues)
        .animation(settle, value: monitor.notes)
        .animation(settle, value: monitor.handled)
        .animation(settle, value: monitor.notificationsAllowed)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            open = true
            opens += 1
            Notifier.refreshStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            open = false
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            MoodOrb(mood: monitor.mood, animating: open)
            VStack(alignment: .leading, spacing: 2) {
                Text(monitor.statusTitle)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .contentTransition(.interpolate)
                Text(monitor.statusSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 8)
            StatPill(label: "CPU", value: "\(monitor.cpuPercent)%", number: monitor.cpuPercent)
            // macOS's free figure looks fine while swap fills up, so when memory is tight, swap is what's shown.
            StatPill(label: monitor.memoryTight ? "Swap" : "Free",
                     value: monitor.memoryTight ? "\(monitor.swapGB) GB" : "\(monitor.memoryFree)%",
                     number: monitor.memoryTight ? monitor.swapGB : monitor.memoryFree,
                     warning: monitor.memoryTight)
        }
        .animation(settle, value: monitor.statusTitle)
        .animation(settle, value: monitor.statusSubtitle)
    }

    private var footer: some View {
        HStack {
            Text("Checks every \(Int(monitor.interval)) s · Unstuck itself uses \(String(format: "%.1f", monitor.ownCPU * 100))% CPU")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            content
        }
    }
}

struct MoodOrb: View {
    let mood: Monitor.Mood
    let animating: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(mood.color.opacity(0.16))
                .frame(width: 30, height: 30)
            Image(systemName: "circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(mood.color.gradient)
                .shadow(color: mood.color.opacity(0.55), radius: 4)
                .symbolEffect(.pulse, options: .repeating, isActive: animating && mood == .needsYou)
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.75), value: mood)
    }
}

struct StatPill: View {
    let label: String
    let value: String
    let number: Int
    var warning = false

    var body: some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(warning ? Monitor.Mood.busy.color : Color.primary)
                .contentTransition(.numericText(value: Double(number)))
                .animation(.snappy(duration: 0.45), value: number)
            Text(label.uppercased())
                .font(.system(size: 8.5, weight: .semibold))
                .tracking(0.7)
                .foregroundStyle(.secondary)
                .contentTransition(.interpolate)
        }
        .frame(minWidth: 46)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(warning ? Monitor.Mood.busy.color.opacity(0.12) : Color.primary.opacity(0.05)))
        .animation(.easeOut(duration: 0.25), value: warning)
    }
}

struct IssueCard: View {
    let issue: Monitor.Issue
    let monitor: Monitor
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AppBadge(icon: issue.icon, symbol: issue.kind.symbol)
            VStack(alignment: .leading, spacing: 6) {
                Text(issue.title)
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(issue.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(issue.actionLabel) { monitor.act(on: issue) }
                        .buttonStyle(PillButtonStyle(prominent: true))
                    Button("Leave it") { monitor.leave(issue) }
                        .buttonStyle(PillButtonStyle())
                }
                .padding(.top, 3)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(hovering ? 0.075 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.15)) { hovering = inside }
        }
    }
}

struct PillButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, prominent: prominent)
    }

    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(prominent ? Color.white : Color.primary.opacity(0.85))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(prominent
                    ? AnyShapeStyle(Monitor.Mood.needsYou.color.gradient)
                    : AnyShapeStyle(Color.primary.opacity(hovering ? 0.13 : 0.08))))
                .brightness(prominent && hovering ? 0.06 : 0)
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: hovering)
        }
    }
}

struct AppBadge: View {
    let icon: NSImage?
    let symbol: String

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Monitor.Mood.needsYou.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Monitor.Mood.needsYou.color.opacity(0.12)))
            }
        }
        .frame(width: 32, height: 32)
    }
}

struct NotificationsOff: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bell.slash.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Monitor.Mood.busy.color)
            Text("Notifications are off, so I can only tell you here.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Turn on") { NSWorkspace.shared.open(Notifier.settingsURL) }
                .buttonStyle(PillButtonStyle())
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Monitor.Mood.busy.color.opacity(0.10)))
    }
}

struct NoteRow: View {
    let note: Monitor.Note

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: note.symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(note.warning ? Monitor.Mood.busy.color : Color.secondary)
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(note.title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(note.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct HandledRow: View {
    let entry: Monitor.Handled
    let isNewest: Bool
    @State private var celebrate = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Monitor.Mood.calm.color)
                .symbolEffect(.bounce, value: celebrate)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                    .font(.system(size: 12, weight: .medium))
                Text(entry.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            Text(entry.date, format: .relative(presentation: .named))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .onAppear {
            if isNewest && Date().timeIntervalSince(entry.date) < 120 { celebrate = true }
        }
    }
}

struct CalmState: View {
    let minutes: Int
    /// Changes each time the panel opens; the leaf sways once per open instead of looping.
    let trigger: Int
    @State private var gusts = 0

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: "leaf.fill")
                .font(.system(size: 26))
                .foregroundStyle(Monitor.Mood.calm.color.gradient)
                .phaseAnimator([false, true], trigger: trigger) { leaf, drift in
                    leaf
                        .rotationEffect(.degrees(drift ? 10 : 0))
                        .offset(y: drift ? -4 : 0)
                } animation: { _ in
                    .easeInOut(duration: 0.9)
                }
                .rotationEffect(.degrees(Double(gusts) * 360))
                .animation(.spring(response: 0.9, dampingFraction: 0.62), value: gusts)
                .onTapGesture { gusts += 1 }
            Text("Nothing's stuck")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
            Text("When something stays stuck for \(minutes) minutes, I fix the harmless cases myself and ask you about the rest. Dev tools never get quit.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
    }
}
