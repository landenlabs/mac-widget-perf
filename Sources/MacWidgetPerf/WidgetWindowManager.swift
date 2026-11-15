// Copyright (c) 2026 LanDen Labs - Dennis Lang
import AppKit
import SwiftUI
import Combine

// Manages one borderless desktop widget window + its PerfMonitor.
final class WidgetWindowManager: NSObject {
    let configId: String

    private var window:      NSWindow?
    private var dragOverlay: DragOverlayView?
    private let appSettings: AppSettings
    private let monitor:     PerfMonitor
    private var cancellables = Set<AnyCancellable>()

    private(set) var isDragging = false

    // Desktop level: just above the wallpaper, below normal windows
    private let desktopLevel = NSWindow.Level(
        rawValue: Int(CGWindowLevelForKey(CGWindowLevelKey(rawValue: 2)!)) + 1
    )

    private var config: WidgetConfig {
        appSettings.configs.first(where: { $0.id == configId }) ?? WidgetConfig()
    }

    init(configId: String, appSettings: AppSettings) {
        self.configId    = configId
        self.appSettings = appSettings
        self.monitor     = PerfMonitor()
    }

    // MARK: - Setup

    func setup() {
        let cfg  = config
        monitor.configure(sampleInterval: cfg.sampleInterval, maxSamples: cfg.maxSamples,
                          historySeconds: cfg.historySeconds)
        monitor.start()

        let size = cfg.windowSize
        let win = WidgetWindow(
            contentRect: NSRect(x: cfg.effectiveX, y: cfg.effectiveY,
                                width: size.width, height: size.height),
            styleMask:   .borderless,
            backing:     .buffered,
            defer:       false
        )
        win.level                = desktopLevel
        win.backgroundColor      = .clear
        win.isOpaque             = false
        win.hasShadow            = false
        win.ignoresMouseEvents   = true
        win.isReleasedWhenClosed = false
        win.collectionBehavior   = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        win.delegate             = self

        rebuildContent(win: win)
        win.orderFront(nil)
        self.window = win

        // Move to the position remembered for the new display arrangement when
        // screens are added/removed (also fires as externals attach after login/wake).
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePosition() }
            .store(in: &cancellables)

        // Resize when graph dimensions change
        appSettings.$configs
            .compactMap { [weak self] cfgs in cfgs.first(where: { $0.id == self?.configId }) }
            .map { ($0.windowSize.width, $0.windowSize.height) }
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (w, h) in
                self?.window?.setContentSize(NSSize(width: w, height: h))
            }
            .store(in: &cancellables)

        // Reconfigure monitor when sampling params change
        appSettings.$configs
            .compactMap { [weak self] cfgs in cfgs.first(where: { $0.id == self?.configId }) }
            .map { ($0.sampleInterval, $0.maxSamples, $0.historySeconds) }
            .removeDuplicates { $0 == $1 }
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (interval, samples, history) in
                self?.monitor.configure(sampleInterval: interval, maxSamples: samples,
                                        historySeconds: history)
            }
            .store(in: &cancellables)
    }

    func teardown() {
        disableDragMode()
        monitor.stop()
        window?.close()
        window = nil
        cancellables.removeAll()
    }

    private func rebuildContent(win: NSWindow) {
        let root = ContentView(monitor: monitor, appSettings: appSettings, configId: configId)
        let host = NSHostingController(rootView: root)
        // Window size is driven explicitly (initial rect, settings sink, edge-drag resize);
        // don't let SwiftUI's fixed frame pin the window's min/max size mid-drag.
        host.sizingOptions = []
        win.contentViewController = host
        win.setContentSize(config.windowSize)
    }

    func updatePosition() {
        guard let win = window, !isDragging else { return }
        let cfg = config
        win.setFrameOrigin(NSPoint(x: cfg.effectiveX, y: cfg.effectiveY))
    }

    // MARK: - Drag Mode

    func toggleDragMode() {
        isDragging ? disableDragMode() : enableDragMode()
    }

    private func enableDragMode() {
        guard let win = window, let contentView = win.contentView else { return }
        isDragging = true
        win.level              = .floating
        NSApp.activate(ignoringOtherApps: true)
        win.orderFrontRegardless()
        win.makeKey()
        win.ignoresMouseEvents = false

        let overlay = DragOverlayView(frame: contentView.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.onMove = { [weak self] origin in
            guard let self else { return }
            appSettings.updatePosition(id: configId, x: origin.x, y: origin.y)
        }
        contentView.addSubview(overlay, positioned: .above, relativeTo: nil)
        dragOverlay = overlay
        (win as? WidgetWindow)?.onDragMove = overlay.onMove
        (win as? WidgetWindow)?.onResize = { [weak self] proposed in
            self?.applyResize(proposed) ?? proposed
        }
    }

    /// Converts a proposed window size to graph dimensions, clamps them to the slider ranges,
    /// stores them in settings, and returns the resulting window size.
    private func applyResize(_ proposed: NSSize) -> NSSize {
        var cfg = config
        let wr = WidgetConfig.graphWidthRange, hr = WidgetConfig.graphHeightRange
        let gw = min(max(Double(proposed.width).rounded(), wr.lowerBound), wr.upperBound)
        let gh = min(max((Double(proposed.height) - cfg.chromeHeight).rounded(), hr.lowerBound), hr.upperBound)
        if gw != cfg.graphWidth || gh != cfg.graphHeight {
            cfg.graphWidth  = gw
            cfg.graphHeight = gh
            appSettings.update(cfg)
        }
        return cfg.windowSize
    }

    private func disableDragMode() {
        guard let win = window else { return }
        isDragging = false
        dragOverlay?.removeFromSuperview()
        dragOverlay = nil
        (win as? WidgetWindow)?.onDragMove = nil
        (win as? WidgetWindow)?.onResize   = nil
        win.level              = desktopLevel
        win.ignoresMouseEvents = true
        if let origin = win.screen != nil ? Optional(win.frame.origin) : nil {
            appSettings.updatePosition(id: configId, x: origin.x, y: origin.y)
        }
    }
}

// MARK: - NSWindowDelegate

extension WidgetWindowManager: NSWindowDelegate {
    func windowDidMove(_ notification: Notification) {
        guard isDragging, let win = window else { return }
        appSettings.updatePosition(id: configId, x: win.frame.origin.x, y: win.frame.origin.y)
    }
}

/// Borderless window that can take key status and handles drag-mode mouse events itself.
final class WidgetWindow: NSWindow {
    override var canBecomeKey:  Bool { true }
    override var canBecomeMain: Bool { false }

    /// Set while in drag mode; handles the drag before any view (incl. SwiftUI's) sees the event.
    var onDragMove: ((NSPoint) -> Void)?
    /// Set while in drag mode; takes a proposed window size and returns the size actually applied
    /// (clamped to the allowed graph range). Grabbing an edge/corner resizes instead of moving.
    var onResize: ((NSSize) -> NSSize)?

    private var dragStart:   NSPoint = .zero
    private var startFrame:  NSRect  = .zero
    private var resizeEdges: ResizeEdges = []

    override func sendEvent(_ event: NSEvent) {
        guard onDragMove != nil else { return super.sendEvent(event) }
        switch event.type {
        case .leftMouseDown:
            dragStart   = NSEvent.mouseLocation
            startFrame  = frame
            resizeEdges = onResize == nil ? [] : ResizeEdges.hit(event.locationInWindow, in: frame.size)
            if resizeEdges.isEmpty { NSCursor.closedHand.set() }
        case .leftMouseDragged:
            let loc = NSEvent.mouseLocation
            let dx = loc.x - dragStart.x, dy = loc.y - dragStart.y
            if resizeEdges.isEmpty {
                let origin = NSPoint(x: startFrame.origin.x + dx, y: startFrame.origin.y + dy)
                setFrameOrigin(origin)
                onDragMove?(origin)
            } else {
                resize(dx: dx, dy: dy)
            }
        case .leftMouseUp:
            if resizeEdges.isEmpty { NSCursor.openHand.set() }
            resizeEdges = []
            onDragMove?(frame.origin)
        default:
            super.sendEvent(event)
        }
    }

    /// Resize from `startFrame`, keeping the edges opposite the grabbed ones fixed.
    private func resize(dx: CGFloat, dy: CGFloat) {
        guard let onResize else { return }
        var w = startFrame.width, h = startFrame.height
        if resizeEdges.contains(.right)  { w += dx }
        if resizeEdges.contains(.left)   { w -= dx }
        if resizeEdges.contains(.top)    { h += dy }
        if resizeEdges.contains(.bottom) { h -= dy }

        let size = onResize(NSSize(width: w, height: h))
        var origin = startFrame.origin
        if resizeEdges.contains(.left)   { origin.x = startFrame.maxX - size.width }
        if resizeEdges.contains(.bottom) { origin.y = startFrame.maxY - size.height }
        setFrame(NSRect(origin: origin, size: size), display: true)
        onDragMove?(origin)
    }
}
