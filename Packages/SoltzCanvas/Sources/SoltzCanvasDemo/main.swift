// SPDX-License-Identifier: AGPL-3.0-only
// A canvas list in a window of its own, scrolled, for measuring how the canvas paces its frames:
//   SoltzCanvasDemo --scroll          5000 rows, then two seconds of a trackpad scrolling down through them and two
//                                     back up, twice, each with what it cost and how evenly its frames were shown
//   SoltzCanvasDemo --glass 3         the list on a card of glass over the window's, with three clear glasses under
//                                     that (Settings' Blur at its most), as the app's window puts it on screen
//   SoltzCanvasDemo --table           the same rows in an AppKit table on the same glass instead, to read the window
//                                     server's share for a layer-backed list beside the canvas's (`--unphased`: events
//                                     without a trackpad's phases, which an AppKit scroll view takes on the main thread)
//   SoltzCanvasDemo --overscan 300    the list painted 300 points above and below its view, a scroll moving the picture
//                                     drawn and a new one drawn only once it has moved 150 (`ListElement.overscan`)
//   SoltzCanvasDemo --film <folder>   the window as the window server has it after each step of a scroll down, a lift, a
//                                     fling's momentum and a pull past the top springing back: PNGs and a log, to read
//                                     that a moved picture and a new one meet with no seam, jump or blank band
//   SoltzCanvasDemo --scroller        the list's scroller shown as it scrolls
//   SoltzCanvasDemo --beside 120      another display link in the window asking 120 a second meanwhile, as AppKit's
//                                     own scrolling and SwiftUI's animations do in the app's window
import AppKit
import SoltzCanvas

func argument(_ flag: String) -> String? {
    CommandLine.arguments.firstIndex(of: flag).flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
}

/// How late each scroll event came to the app, in ms, while `scrolling` measures.
nonisolated(unsafe) var late: [Double] = []

/// The CPU this process has used, in ms.
func spent() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000 + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
}

/// The window server's share of a core over `seconds`.
func windowServer(over seconds: Int) async -> Double? {
    await Task.detached {
        let top = Process(), out = Pipe()
        top.executableURL = URL(filePath: "/usr/bin/top")
        top.arguments = ["-l", "2", "-s", "\(seconds)", "-stats", "command,cpu"] // the first sample is since boot
        top.standardOutput = out
        guard (try? top.run()) != nil else { return nil }
        let lines = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        return lines.last { $0.hasPrefix("WindowServer") }?.split(separator: " ").last.flatMap { Double($0) }
    }.value
}

/// Two seconds of a trackpad's events at the display's rate, `step` points each, made on a thread of their own as the
/// system's come whatever the app does, as the app's own measurement makes them for a list (`scrolling` in
/// Snapshot.swift, without phases). Prints how late they came, the main thread's passes, the frames drawn and shown and
/// how evenly they were shown, the CPU and the window server's share meanwhile, and the CPU of the second after.
@MainActor
func scrolling(_ name: String, _ window: NSWindow, _ canvas: CanvasView, step: Int32) async {
    let rate = window.screen?.maximumFramesPerSecond ?? 60
    let count = rate * 2, frame = 1000 / Double(rate)
    guard let content = window.contentView, window.occlusionState.contains(.visible) else { return print("scrolling \(name): the window is not on screen") }
    let inWindow = CGPoint(x: content.bounds.midX, y: content.bounds.midY)
    typealias Place = @convention(c) (CGEvent, CGPoint) -> Void
    let place = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: Place.self) }
    let number = Int64(window.windowNumber)
    late = []
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
        late.append((ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000)
        return event
    }
    nonisolated(unsafe) var began = CFAbsoluteTimeGetCurrent(), passes: [Double] = []
    let stages = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, stages, true, 0) { _, stage in
        if stage == .afterWaiting { began = CFAbsoluteTimeGetCurrent() } else { passes.append((CFAbsoluteTimeGetCurrent() - began) * 1000) }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    var times: [CFTimeInterval] = []
    canvas.onShown = { times.append($0) }
    let (cpu, frames, moved) = (spent(), canvas.framesDrawn, canvas.picturesMoved)
    async let server = windowServer(over: 2)
    Thread.detachNewThread {
        let start = Date()
        for index in 0 ..< count {
            let stamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            DispatchQueue.main.async {
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step, wheel2: 0, wheel3: 0) else { return }
                event.timestamp = stamp
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                // A trackpad's phases: the fingers come down, move, and lift (what drives the canvas at the display's rate).
                if !CommandLine.arguments.contains("--unphased") {
                    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: index == 0 ? 1 : index == count - 1 ? 4 : 2)
                }
                if let field = CGEventField(rawValue: 51) { event.setIntegerValueField(field, value: number) }
                place?(event, inWindow)
                NSEvent(cgEvent: event).map { NSApp.postEvent($0, atStart: false) }
            }
            Thread.sleep(until: start.addingTimeInterval(Double(index + 1) / Double(rate))) // by the clock: a sleep of a frame each is longer
        }
    }
    try? await Task.sleep(for: .milliseconds(2300))
    CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
    monitor.map(NSEvent.removeMonitor)
    canvas.onShown = nil
    let used = spent() - cpu
    let drawn = canvas.framesDrawn - frames, moves = canvas.picturesMoved - moved
    let share = await server
    let resting = spent()
    try? await Task.sleep(for: .seconds(1))
    let sorted = late.sorted(), busy = passes.filter { $0 >= 1 }.sorted()
    // How evenly the frames came to the display: the gaps between them, in refreshes of the display (8.3 ms at 120).
    let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }
    let even = gaps.count { abs($0 - 1000 / 60) < 2 }, long = gaps.count { $0 > 1000 / 60 + 2 }
    var refreshes: [Int: Int] = [:]
    for gap in gaps { refreshes[max(1, Int((gap / frame).rounded())), default: 0] += 1 }
    let histogram = refreshes.keys.sorted().map { "\($0)×\(String(format: "%.1f", frame)): \(refreshes[$0]!)" }.joined(separator: ", ")
    func ms(_ value: Double?) -> String { String(format: "%.1f", value ?? 0) }
    print("scrolling \(name): \(late.count) of \(count) events came, late by \(ms(sorted.isEmpty ? nil : sorted[sorted.count / 2])) ms at the middle and "
        + "\(ms(sorted.last)) at the most; main thread passes over a frame (\(ms(frame)) ms) \(passes.count { $0 > frame }), at the middle "
        + "\(ms(busy.isEmpty ? nil : busy[busy.count / 2])), the longest \(ms(busy.last)); \(moves) moves; \(drawn) frames (\(times.count) shown, "
        + "\(times.count / 2) a second, gaps in refreshes [\(histogram)]: \(even) of their gaps "
        + "a 60th, \(long) longer, the longest \(ms(gaps.max()))); \(Int(used)) ms of CPU, the window server at "
        + "\(share.map { String(format: "%.0f", $0) } ?? "?")%; \(Int(spent() - resting)) ms of CPU in the second after")
}

/// A display link that does nothing but tick (`--beside`).
final class Ticking: NSObject {
    nonisolated(unsafe) static let shared = Ticking()
    @objc func tick(_: CADisplayLink) {}
}

/// The demo's rows in an AppKit table (`--table`).
final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in _: NSTableView) -> Int { 5000 }
    func tableView(_ table: NSTableView, viewFor _: NSTableColumn?, row index: Int) -> NSView? {
        let cell = NSView(), icon = NSImageView(), name = NSTextField(labelWithString: "file-\(index)-of-a-long-list.swift")
        let size = NSTextField(labelWithString: "\(index * 37 % 9000) KB")
        icon.image = NSImage(systemSymbolName: index % 5 == 0 ? "folder" : "doc.text", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        size.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        size.textColor = .secondaryLabelColor
        for view in [icon, name, size] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 11), icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 34), name.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            size.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12), size.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

/// The window as the window server composites it now (an app may picture its own windows; the call is obsoleted in
/// the SDK, so it is looked up at run time, as Snapshot.swift does).
@MainActor
func shot(_ window: NSWindow) -> CGImage? {
    typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
    let ids = [UnsafeRawPointer(bitPattern: UInt(window.windowNumber))]
    guard let array = ids.withUnsafeBufferPointer({ CFArrayCreate(nil, UnsafeMutablePointer(mutating: $0.baseAddress), $0.count, nil) }) else { return nil }
    return unsafeBitCast(symbol, to: Capture.self)(.null, array, 1 << 0 | 1 << 3)?.takeRetainedValue()
}

/// `--film`: steps of a scroll posted one at a time, the window pictured after each has been drawn.
@MainActor
func film(_ window: NSWindow, _ canvas: CanvasView, _ list: ListElement, into folder: String) async {
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    guard let content = window.contentView else { return }
    typealias Place = @convention(c) (CGEvent, CGPoint) -> Void
    let place = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: Place.self) }
    var log = "frame step offset drawn moved\n", index = 0
    func post(_ dy: Int32, phase: Int64 = 2, momentum: Int64 = 0) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        if let field = CGEventField(rawValue: 51) { event.setIntegerValueField(field, value: Int64(window.windowNumber)) }
        place?(event, CGPoint(x: content.bounds.midX, y: content.bounds.midY))
        NSEvent(cgEvent: event).map { NSApp.postEvent($0, atStart: false) }
    }
    func capture(_ step: String) async {
        try? await Task.sleep(for: .milliseconds(40)) // drawn, and on the window server's glass
        guard let image = shot(window), let destination = CGImageDestinationCreateWithURL(
            URL(filePath: folder).appending(path: String(format: "film-%03d.png", index)) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        log += "\(index) \(step) \(list.offset) \(canvas.framesDrawn) \(canvas.picturesMoved)\n"
        index += 1
    }
    await capture("rest")
    post(-12, phase: 1)
    await capture("down")
    for _ in 0 ..< 40 { post(-12); await capture("down") }
    post(0, phase: 4)
    await capture("lift")
    for (step, delta) in [30, 26, 22, 18, 15, 12, 9, 7, 5, 3, 2, 1].enumerated() { // a fling's momentum
        post(Int32(-delta), phase: 0, momentum: step == 0 ? 1 : 2)
        await capture("momentum")
    }
    post(0, phase: 0, momentum: 3)
    await capture("momentum end")
    try? await Task.sleep(for: .milliseconds(300))
    await capture("settled")
    list.scroll(to: 0)
    await capture("top")
    post(0, phase: 1)
    for _ in 0 ..< 8 { post(15); await capture("pull") } // past the top
    post(0, phase: 4)
    for _ in 0 ..< 12 { await capture("spring") }
    try? await Task.sleep(for: .milliseconds(300))
    await capture("settled")
    try? log.write(toFile: folder + "/film.txt", atomically: true, encoding: .utf8)
    print("filmed \(index) frames into \(folder)")
}

final class Quitting: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = Quitting()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    guard let canvas = CanvasView() else { fatalError("no Metal") }
    // Rows as a files list has them: a symbol and a name, and a size at the right.
    let list = ListElement()
    list.rowCount = 5000
    list.rowHeight = 24
    let font = NSFont.systemFont(ofSize: 13), small = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    list.paintRow = { index, rect, _, scene, context in
        scene.symbol(index % 5 == 0 ? "folder" : "doc.text", center: CGPoint(x: rect.minX + 18, y: rect.midY), size: 14, color: context.color(.secondaryLabelColor), cache: context.cache, scale: context.scale)
        let name = TextLayout("file-\(index)-of-a-long-list.swift", font: font)
        scene.text(name, at: CGPoint(x: rect.minX + 34, y: rect.midY - name.size.height / 2), cache: context.cache, scale: context.scale)
        let size = TextLayout("\(index * 37 % 9000) KB", font: small, color: .secondaryLabelColor)
        scene.text(size, at: CGPoint(x: rect.maxX - 12 - size.size.width, y: rect.midY - size.size.height / 2), cache: context.cache, scale: context.scale)
    }
    canvas.root = list
    list.showsScroller = CommandLine.arguments.contains("--scroller") // a knob at the right while it scrolls
    list.overscan = argument("--overscan").flatMap(Double.init).map { CGFloat($0) } ?? 0
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 950),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.title = "Soltz Canvas"
    window.isOpaque = false
    window.backgroundColor = .clear
    window.isReleasedWhenClosed = false
    // As the app's window is: Settings' Blur as clear glasses under the window's glass, and the list a card of glass on it.
    let under = NSView(frame: window.contentLayoutRect), glass = NSGlassEffectView(), content = NSView()
    glass.contentView = content
    for view in (0 ..< (argument("--glass").flatMap(Int.init) ?? 0)).map({ _ in NSGlassEffectView() }) + [glass] {
        view.style = view === glass ? .regular : .clear
        view.frame = under.bounds
        view.autoresizingMask = [.width, .height]
        under.addSubview(view)
    }
    window.contentView = under
    let card = NSGlassEffectView(), inside = NSView()
    card.cornerRadius = 16
    card.contentView = inside
    card.translatesAutoresizingMaskIntoConstraints = false
    canvas.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(card)
    let rows = Rows()
    let shown: NSView
    if CommandLine.arguments.contains("--table") {
        let table = NSTableView(), scroll = NSScrollView()
        table.addTableColumn(NSTableColumn(identifier: .init("row")))
        table.headerView = nil
        table.rowHeight = 24
        table.style = .plain
        table.backgroundColor = .clear
        (table.dataSource, table.delegate) = (rows, rows)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        shown = scroll
    } else {
        shown = canvas
    }
    inside.addSubview(shown)
    NSLayoutConstraint.activate([
        card.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
        card.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        card.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
        card.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
        shown.topAnchor.constraint(equalTo: inside.topAnchor, constant: 6),
        shown.bottomAnchor.constraint(equalTo: inside.bottomAnchor, constant: -6),
        shown.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: 6),
        shown.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -6),
    ])
    window.center()
    window.makeKeyAndOrderFront(nil)
    let beside = argument("--beside").flatMap(Float.init).map { most in
        let link = under.displayLink(target: Ticking.shared, selector: #selector(Ticking.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: most, maximum: most, preferred: most)
        link.add(to: .main, forMode: .common)
        return link
    }
    app.activate()
    if let folder = argument("--film") {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            await film(window, canvas, list, into: folder)
            exit(0)
        }
    }
    if CommandLine.arguments.contains("--scroll") {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            for round in 1 ... 2 {
                await scrolling("down \(round)", window, canvas, step: -30)
                await scrolling("up \(round)", window, canvas, step: 30)
            }
            exit(0)
        }
    }
    withExtendedLifetime((delegate, beside, rows)) { app.run() }
}
