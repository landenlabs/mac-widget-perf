// Copyright (c) 2026 LanDen Labs - Dennis Lang
import AppKit
import SwiftUI
import Combine

// Manages one borderless desktop widget window + its PerfMonitor.
//
// The window is a non-activating panel just above the desktop icons (still below every
// app window) that takes mouse events, so the title bar can be clicked to collapse/expand
// or dragged to move, and the level bars can be hovered/clicked for their percent.
// Clicking it never steals focus from the frontmost app.
final class WidgetWindowManager: NSObject {
    let configId: String

    private var window:      NSWindow?
    private var dragOverlay: DragOverlayView?
    private let appSettings: AppSettings
    private let monitor:     PerfMonitor
    private var cancellables = Set<AnyCancellable>()

    private(set) var isDragging = false

    /// Title-bar drag in progress: mouse and window origin when it began.
    private var moveStart: (mouse: NSPoint, origin: NSPoint)?

    // Just above the desktop icons (so clicks reach the widget rather than Finder's
    // desktop), below normal windows.
    private let desktopLevel = NSWindow.Level(
        rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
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
            styleMask:   [.borderless, .nonactivatingPanel],
            backing:     .buffered,
            defer:       false
        )
        win.level                  = desktopLevel
        win.backgroundColor        = .clear
        win.isOpaque               = false
        win.hasShadow              = false
        win.isReleasedWhenClosed   = false
        win.hidesOnDeactivate      = false
        win.becomesKeyOnlyIfNeeded = true
        win.collectionBehavior     = [.canJoinAllSpaces, .stationary, .ignoresCycle]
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

        // Resize when graph dimensions / collapsed state change
        appSettings.$configs
            .compactMap { [weak self] cfgs in cfgs.first(where: { $0.id == self?.configId }) }
            .map { ($0.windowSize.width, $0.windowSize.height) }
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (w, h) in
                self?.resizeKeepingTopLeft(NSSize(width: w, height: h))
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
        let root = ContentView(
            monitor: monitor, appSettings: appSettings, configId: configId,
            onTitleDrag: { [weak self] ended in self?.moveDrag(ended: ended) ?? 0 }
        )
        let host = WidgetHostingView(rootView: root)
        // Window size is driven explicitly (initial rect, settings sink, edge-drag resize);
        // don't let SwiftUI's fixed frame pin the window's min/max size mid-drag.
        host.sizingOptions = []
        win.contentView = host
        win.setContentSize(config.windowSize)
    }

    /// Applies a new window size while keeping the top-left corner fixed, so collapsing
    /// folds the widget up into its title bar instead of dropping the title downward.
    private func resizeKeepingTopLeft(_ size: NSSize) {
        guard let win = window else { return }
        let old = win.frame
        let new = NSRect(x: old.minX, y: old.maxY - size.height, width: size.width, height: size.height)
        guard new != old else { return }
        win.setFrame(new, display: true)
        appSettings.updatePosition(id: configId, x: new.origin.x, y: new.origin.y)
    }

    // MARK: - Title-bar drag

    /// Moves the window with the mouse. Returns how far (points) the mouse has moved since
    /// the drag began, so the caller can tell a click (collapse) from a drag.
    @discardableResult
    func moveDrag(ended: Bool) -> CGFloat {
        guard let win = window, !isDragging else { return 0 }
        let mouse = NSEvent.mouseLocation
        if moveStart == nil { moveStart = (mouse, win.frame.origin) }
        guard let start = moveStart else { return 0 }
        let dx = mouse.x - start.mouse.x, dy = mouse.y - start.mouse.y
        let distance = hypot(dx, dy)
        if distance >= 2 {
            win.setFrameOrigin(NSPoint(x: start.origin.x + dx, y: start.origin.y + dy))
        }
        if ended {
            moveStart = nil
            if distance >= 2 {
                appSettings.updatePosition(id: configId, x: win.frame.origin.x, y: win.frame.origin.y)
            }
        }
        return distance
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
        // Collapsed widgets are just the title bar: only the width can change.
        let gh = cfg.collapsed ? cfg.graphHeight
            : min(max((Double(proposed.height) - cfg.chromeHeight).rounded(), hr.lowerBound), hr.upperBound)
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

/// Borderless non-activating panel that can take key status and handles drag-mode mouse
/// events itself.
final class WidgetWindow: NSPanel {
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

// MARK: - Hosting view

/// Hosting view that takes the first click — the widget's app is never active, so without
/// this the first click would only activate the window instead of reaching SwiftUI.
final class WidgetHostingView: NSHostingView<ContentView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
