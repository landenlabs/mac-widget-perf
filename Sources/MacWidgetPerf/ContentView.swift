// Copyright (c) 2026 LanDen Labs - Dennis Lang
import SwiftUI
import AppKit

struct ContentView: View {
    @ObservedObject var monitor:     PerfMonitor
    @ObservedObject var appSettings: AppSettings
    let configId: String
    /// Title-bar drag (ended?) → distance moved; a short "drag" is a click (collapse/expand).
    var onTitleDrag: (Bool) -> CGFloat = { _ in 0 }

    /// The two side level bars; each can be hovered (temporary) or clicked (pinned) to
    /// show its percent over the chart.
    enum LevelBar: Hashable { case disk, memory }
    @State private var hoveredBar: LevelBar?
    @State private var pinnedBars: Set<LevelBar> = []

    private var config: WidgetConfig {
        appSettings.configs.first(where: { $0.id == configId }) ?? WidgetConfig()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if config.isTitleVisible {
                titleHeader
            }

            if !config.collapsed {
                expandedBody
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.black.opacity(config.backgroundOpacity))
        )
        .frame(width: config.windowSize.width, height: config.windowSize.height,
               alignment: .top)
    }

    @ViewBuilder
    private var expandedBody: some View {
        HStack(spacing: 4) {
            if config.showDiskSpaceBar {
                levelBar(.disk)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.black.opacity(0.25))
                    .frame(height: config.graphHeight)

                StripChartView(series: activeSeries, showGrid: config.showGrid)
                    .frame(height: config.graphHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .overlay(alignment: .topLeading) {
                if config.showDiskSpaceBar && isShowing(.disk) { readout(.disk) }
            }
            .overlay(alignment: .topTrailing) {
                if config.showMemoryBar && isShowing(.memory) { readout(.memory) }
            }

            if config.showMemoryBar {
                levelBar(.memory)
            }
        }

        if config.showLegend {
            legendRow
        }
    }

    private static let levelBarWidth: CGFloat = 8

    // MARK: - Level bars

    private func isShowing(_ bar: LevelBar) -> Bool {
        hoveredBar == bar || pinnedBars.contains(bar)
    }

    private func levelBar(_ bar: LevelBar) -> some View {
        let percent = bar == .disk ? monitor.diskSpacePercent : monitor.memPercent
        let color   = bar == .disk ? config.diskColor.color   : config.memoryColor.color
        return LevelBarView(percent: percent, color: color)
            .frame(width: Self.levelBarWidth, height: config.graphHeight)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(Color.white.opacity(isShowing(bar) ? 0.6 : 0), lineWidth: 1)
            )
            // Wider hit/hover zone than the 8 pt bar itself.
            .padding(.horizontal, 2)
            .background(HoverTracker { inside in
                if inside { hoveredBar = bar } else if hoveredBar == bar { hoveredBar = nil }
            })
            .contentShape(Rectangle())
            .onTapGesture {
                if pinnedBars.contains(bar) { pinnedBars.remove(bar) } else { pinnedBars.insert(bar) }
            }
            .padding(.horizontal, -2)
    }

    /// Percent + used/total label drawn over the chart corner next to its bar.
    private func readout(_ bar: LevelBar) -> some View {
        let isDisk  = bar == .disk
        let percent = isDisk ? monitor.diskSpacePercent : monitor.memPercent
        let used    = isDisk ? monitor.diskUsedBytes    : monitor.memUsedBytes
        let total   = isDisk ? monitor.diskTotalBytes   : monitor.memTotalBytes
        let color   = isDisk ? config.diskColor.color   : config.memoryColor.color
        return VStack(alignment: isDisk ? .leading : .trailing, spacing: 0) {
            Text(String(format: "%@ %.0f%%", isDisk ? "Disk" : "Mem", percent))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
            Text("\(formatGB(used)) / \(formatGB(total))")
                .font(.system(size: 8, design: .monospaced))
                .opacity(0.8)
        }
        .foregroundColor(color)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.65)))
        .padding(3)
        .allowsHitTesting(false)
    }

    // MARK: - Title

    private var titleHeader: some View {
        HStack(spacing: 4) {
            Image(systemName: config.collapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 7, weight: .bold))
                .foregroundColor(.white.opacity(0.45))
                .frame(width: 8)
            if config.showTopProcess, let name = monitor.topProcessName {
                Text("🔥")
                    .font(.system(size: 9))
                Text(name)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(config.cpuColor.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(String(format: "%.0f%%", min(999, monitor.topProcessPercent)))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(config.cpuColor.color.opacity(0.7))
            } else {
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white.opacity(0.5))
                Text("Performance")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.6))
            }
            Spacer()
            Text(formatDuration(config.historySeconds))
                .font(.system(size: 8))
                .foregroundColor(.white.opacity(0.35))
        }
        .frame(height: WidgetConfig.headerHeight)
        .contentShape(Rectangle())
        // Click toggles collapse; dragging moves the widget.
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { _ in _ = onTitleDrag(false) }
            .onEnded { _ in
                if onTitleDrag(true) < 3 { appSettings.toggleCollapsed(id: configId) }
            })
    }

    // MARK: - Legend

    private var legendRow: some View {
        HStack(spacing: 8) {
            if config.showCpu {
                legendItem(
                    icon: "cpu",
                    label: String(format: "CPU %.0f%%", monitor.currentCpu),
                    color: config.cpuColor.color
                )
            }
            if config.showDisk {
                legendItem(
                    icon: "internaldrive",
                    label: "Disk \(formatBytes(monitor.currentDisk))",
                    color: config.diskColor.color
                )
            }
            if config.showNetwork {
                legendItem(
                    icon: "arrow.down",
                    label: "Net \(formatBytes(monitor.currentNetDown))",
                    color: config.networkColor.color
                )
            }
            Spacer()
        }
        .frame(height: WidgetConfig.legendHeight)
    }

    private func legendItem(icon: String, label: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(color)
        }
    }

    // MARK: - Series

    private var activeSeries: [ChartSeries] {
        var result: [ChartSeries] = []
        if config.showDisk    { result.append(ChartSeries(samples: monitor.diskSamples,    color: config.diskColor.color)) }
        if config.showNetwork { result.append(ChartSeries(samples: monitor.netDownSamples, color: config.networkColor.color)) }
        if config.showCpu     { result.append(ChartSeries(samples: monitor.cpuSamples,     color: config.cpuColor.color)) }
        return result
    }

    // MARK: - Formatting

    private func formatBytes(_ bytesPerSec: Double) -> String {
        switch bytesPerSec {
        case 1_000_000_000...: return String(format: "%.1fGB/s", bytesPerSec / 1_000_000_000)
        case 1_000_000...:     return String(format: "%.1fMB/s", bytesPerSec / 1_000_000)
        case 1_000...:         return String(format: "%.0fKB/s", bytesPerSec / 1_000)
        default:               return String(format: "%.0fB/s",  bytesPerSec)
        }
    }

    private func formatGB(_ bytes: Double) -> String {
        String(format: "%.1f GB", bytes / 1_000_000_000)
    }

    private func formatDuration(_ s: Double) -> String {
        Int(s) < 60 ? "\(Int(s))s" : "\(Int(s) / 60)m"
    }
}

// MARK: - LevelBarView

/// Narrow vertical gauge that fills from the bottom: 0 % empty, 100 % full height.
struct LevelBarView: View {
    let percent: Double   // 0..100
    let color:   Color

    var body: some View {
        GeometryReader { geo in
            let fraction = CGFloat(min(1, max(0, percent / 100)))
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.black.opacity(0.25))
                Rectangle()
                    .fill(color)
                    .frame(height: geo.size.height * fraction)
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
    }
}

// MARK: - HoverTracker

/// Reports mouse enter/exit even though the widget's app is never active (SwiftUI's
/// `.onHover` only fires for the active app's windows). Passes clicks through.
struct HoverTracker: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView()
        v.onChange = onChange
        return v
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {
        nsView.onChange = onChange
    }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?
        private var area: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero,
                                   options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }

        override func mouseEntered(with event: NSEvent) { onChange?(true) }
        override func mouseExited(with event: NSEvent)  { onChange?(false) }
    }
}
