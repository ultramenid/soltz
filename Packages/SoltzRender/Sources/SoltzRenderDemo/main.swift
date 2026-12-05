// SPDX-License-Identifier: AGPL-3.0-only
// The prototype renderer in a window of its own, with the user's shell in it:
//   SoltzRenderDemo                 the shell ($SHELL), on glass
//   SoltzRenderDemo --shot out.png  one frame of sample text as a picture, no window; with --font Menlo,
//                                   --line-height 1.4 and --preedit にほん for the picture to have them
//                                   --shine 0.5 shows the light of a copy half way across; --bytes file draws what a program wrote (recorded with `script`) instead
//   SoltzRenderDemo --bench         what putting a frame together costs
//   SoltzRenderDemo --behind        the shell's window shown without taking the keys: for a measurement
//   SoltzRenderDemo --for 10        quits after ten seconds and prints the frames it presented and skipped
//   SoltzRenderDemo --scroll        4000 lines of history, then two seconds of a trackpad scrolling up through them
//                                   and two back down, twice, each with what it cost; then quits
//   SoltzRenderDemo --glass 3       the terminal on a card of glass over the window's, with three clear glasses
//                                   under that (Settings' Blur at its most), as the app's window puts it on screen
import AppKit
import Darwin
import SoltzRender
import SoltzVT

/// A process on a pseudo-terminal.
// The other engine's demo has one of these too (Packages/SoltzTerminal, LocalPTY); the two demos go when the engines
// change places, so they share nothing meanwhile.
final class Shell: Sendable {
    let master: Int32
    let pid: pid_t

    init?(path: String) {
        var master: Int32 = -1, slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { return nil }
        defer { close(slave) }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // Opened after setsid, so it becomes the shell's controlling terminal.
        posix_spawn_file_actions_addopen(&actions, 0, String(cString: ptsname(master)), O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)
        posix_spawn_file_actions_addclose(&actions, master)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        let arguments = [strdup("-" + (path as NSString).lastPathComponent), nil]
        let variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + variables).forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, path, &actions, &attributes, arguments, variables) == 0 else { close(master); return nil }
        (self.master, self.pid) = (master, pid)
    }

    func read(_ output: @escaping @Sendable (Data) -> Void, end: @escaping @Sendable () -> Void) {
        Thread.detachNewThread { [master] in
            var buffer = [UInt8](repeating: 0, count: 65536)
            while case let count = Darwin.read(master, &buffer, buffer.count), count > 0 { output(Data(buffer[0 ..< count])) }
            end()
        }
    }

    func write(_ data: Data) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(master, bytes.baseAddress! + sent, bytes.count - sent)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { return }
                sent += count
            }
        }
    }

    func resize(columns: Int, rows: Int, width: Int, height: Int) {
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: columns),
                           ws_xpixel: UInt16(clamping: width), ws_ypixel: UInt16(clamping: height))
        _ = ioctl(master, TIOCSWINSZ, &size)
    }
}

/// What follows a flag on the command line.
func argument(_ flag: String) -> String? {
    CommandLine.arguments.firstIndex(of: flag).flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
}

let fontName = argument("--font")
let lineHeight = argument("--line-height").flatMap(Double.init) ?? 1

// With graphemes kept together (mode 2027), as the shipped engine has them: a flag is one cell's, not two letters.
let sample = "\u{1b}[?2027hdeploy@prod-web-01 $ \u{1b}[1muptime\u{1b}[0m\r\n10:44 up 41 days, load average: 0.42\r\n"
    + "\u{1b}[2mRead nginx.conf, 2 files\u{1b}[0m  \u{1b}[3mitalic fjord\u{1b}[0m|  \u{1b}[1;3mbold italic\u{1b}[0m  \u{1b}[9mstruck\u{1b}[0m  \u{1b}[53moverlined\u{1b}[0m  \u{1b}[7minverse\u{1b}[0m\r\n"
    + "\u{1b}[4munderlined\u{1b}[0m  \u{1b}[4:2mdouble\u{1b}[0m  \u{1b}[4:3;58;2;255;80;80mcurly, in red\u{1b}[0m  \u{1b}[4:4mdotted\u{1b}[0m  \u{1b}[4:5mdashed\u{1b}[0m  \u{1b}[4m日本\u{1b}[0m\r\n"
    + (0 ..< 16).map { "\u{1b}[48;5;\($0)m  " }.joined() + "\u{1b}[0m \u{1b}[44m日本語\u{1b}[0m \u{1b}[7m한국어\u{1b}[0m\r\n"
    + "\u{1b}[31mred \u{1b}[32mgreen \u{1b}[33myellow \u{1b}[34mblue \u{1b}[35mmagenta \u{1b}[36mcyan\u{1b}[0m \u{1b}[38;2;255;128;0mtruecolor\u{1b}[0m\r\n"
    + "┌──────┬──────┐ ┏━━━━━┳━━━━━┓ ╔═════╦═════╗ ╭──────────╮ ░▒▓█ ▁▂▃▄▅▆▇█ ▀▄▌▐\r\n"
    + "│ box  │ join │ ┃heavy┃     ┃ ║ two ║     ║ │ rounded  │ ▏▎▍▌▋▊▉█ ▖▗▘▙▚▛▜▝▞▟\r\n"
    + "├──────┼──────┤ ┣━━━━━╋━━━━━┫ ╠═════╬═════╣ │ ┄┄┄ ╌╌╌  │ ╱╲╳ ╒╤╕ ╓╥╖ ┍┯┑ ┎┰┒\r\n"
    + "└──────┴──────┘ ┗━━━━━┻━━━━━┛ ╚═════╩═════╝ ╰──────────╯ ┆ ┊ ╞╪╡ ╟╫╢ ┝┿┥ ┠╂┨\r\n"
    + "⏺ ▰▰▰▱▱▱ ■□▪▫ ● ◐ ◼◻ ✳ → λ é ñ 日本語 한국어 🙂 👍🏽 🇮🇩 \u{1b}[2m🙂 dimmed\u{1b}[0m\r\n"
    // The cursor, a block, back over the i.
    + "$ vim\u{1b}[2D"

if CommandLine.arguments.contains("--bench") {
    // What a launch pays once (`warm`), what each pane then pays for its renderer, and what `prepare` costs, which
    // is all of a frame that is the processor's: a line changed, then every line.
    func milliseconds(_ work: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
    print("shaders compiled:", milliseconds { TerminalRenderer.warm() }, "ms")
    var first: TerminalRenderer?
    print("the first renderer:", milliseconds { first = TerminalRenderer() }, "ms, a second:", milliseconds { _ = TerminalRenderer() }, "ms")
    guard let terminal = VTTerminal(columns: 120, rows: 40), let frame = VTFrame(), let renderer = first else {
        fatalError("no terminal or no renderer")
    }
    let line = (0 ..< 12).map { "\u{1b}[3\($0 % 8)mword\($0) \u{1b}[0m" }.joined()
    for _ in 0 ..< 40 { terminal.write(Data((line + "\r\n").utf8)) }
    func measure(_ name: String, _ output: (Int) -> String) {
        var spent: UInt64 = 0
        let rounds = 3000
        for round in 0 ..< rounds {
            terminal.write(Data(output(round).utf8))
            let dirty = frame.update(from: terminal)
            let start = DispatchTime.now().uptimeNanoseconds
            renderer.prepare(frame, dirty: dirty)
            spent += DispatchTime.now().uptimeNanoseconds - start
            frame.clean()
        }
        print(name, Double(spent) / Double(rounds) / 1000, "µs a frame")
    }
    measure("one line changed:", { "\r\u{1b}[2K\u{1b}[32mline \($0)\u{1b}[0m of output, as an agent prints" })
    measure("every line changed:", { "line \($0) " + line + "\r\n" })
    exit(0)
}

if let path = argument("--shot") {
    // What a real program wrote, recorded (`script -q bytes vim …`), in place of the sample: 80 by 24, as recorded.
    let recorded = argument("--bytes").flatMap { FileManager.default.contents(atPath: $0) }
    // --grid 98x29: the size it was recorded at (`stty size` there), for output laid out for it.
    let grid = argument("--grid")?.split(separator: "x").compactMap { Int($0) }
    let columns = grid?.first ?? 80
    let rows = grid?.last ?? (recorded == nil ? sample.split(separator: "\r\n").count : 24)
    guard let terminal = VTTerminal(columns: UInt16(columns), rows: UInt16(rows)), let frame = VTFrame(),
          let renderer = TerminalRenderer(fontName: fontName, lineHeight: lineHeight) else {
        fatalError("no terminal or no renderer")
    }
    // The cell's size in pixels, which images are laid out by.
    _ = terminal.resize(columns: UInt16(columns), rows: UInt16(rows), cellWidth: UInt32(renderer.cell.width), cellHeight: UInt32(renderer.cell.height))
    terminal.write(recorded ?? Data(sample.utf8))
    renderer.preedit = argument("--preedit") ?? ""
    // --shine 0.5: everything selected, and the light a copy sends across it half way over.
    if let shine = argument("--shine").flatMap(Float.init) {
        terminal.selectAll()
        renderer.selection = (VTColor(red: 10, green: 96, blue: 255), VTColor(red: 255, green: 255, blue: 255)) // as the app's, in dark
        renderer.shine = shine
    }
    let dirty = frame.update(from: terminal)
    for image in frame.images where renderer.needsPixels(image) {
        terminal.withImagePixels(id: image.id) { renderer.upload(image, width: $0, height: $1, rgba: $2) }
    }
    renderer.prepare(frame, dirty: dirty)
    // Over a dark grey, as a pane's glass is, so the picture can be read.
    guard let image = renderer.image(width: Int(renderer.cell.width) * columns, height: Int(renderer.cell.height) * rows,
                                     over: MTLClearColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 1)),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { fatalError("no picture") }
    try png.write(to: URL(fileURLWithPath: path))
    exit(0)
}

final class Quitting: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = Quitting()
    app.delegate = delegate
    // Behind, it may not be put in front at all: a regular app is when it starts, whatever it asks for.
    app.setActivationPolicy(CommandLine.arguments.contains("--behind") ? .prohibited : .regular)
    Thread.detachNewThread { TerminalRenderer.warm() } // the shaders, while the window is made
    guard let surface = TerminalSurface(), let shell = Shell(path: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") else {
        fatalError("no surface or no shell")
    }
    let scrolls = CommandLine.arguments.contains("--scroll")
    // Scrolled, the size of a pane in the app's window, whose every line is drawn again for each step.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: scrolls ? 1500 : 800, height: scrolls ? 950 : 500),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.title = "Soltz Render"
    window.isOpaque = false
    window.backgroundColor = .clear
    window.isReleasedWhenClosed = false
    let glass = NSGlassEffectView()
    let content = NSView()
    surface.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(surface)
    glass.contentView = content
    window.contentView = glass
    if let layers = argument("--glass").flatMap(Int.init) {
        // As the app's window is: Settings' Blur as that many clear glasses under the window's glass, and the pane a
        // card of glass on it, which the window server puts together again for each frame the terminal presents.
        let under = NSView(frame: window.contentLayoutRect)
        for view in (0 ..< layers).map({ _ in NSGlassEffectView() }) + [glass] {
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
        content.addSubview(card)
        surface.removeFromSuperview()
        inside.addSubview(surface)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            card.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            card.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            card.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            surface.topAnchor.constraint(equalTo: inside.topAnchor, constant: 6),
            surface.bottomAnchor.constraint(equalTo: inside.bottomAnchor, constant: -6),
            surface.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: 6),
            surface.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -6),
        ])
    }
    if surface.superview === content { NSLayoutConstraint.activate([
        surface.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
        surface.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        surface.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
        surface.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
    ]) }
    // Written from a queue of its own: an answer comes on the thread that reads the shell, and a shell that asks
    // and does not read would stop it there, and so itself.
    surface.withTerminal { $0.allowSharedMemoryImages() } // a shell on this Mac, as the app's local shells are
    let typed = DispatchQueue(label: "typed")
    surface.onInput = { bytes in typed.async { shell.write(bytes) } }
    surface.onResize = { shell.resize(columns: $0, rows: $1, width: $2, height: $3) }
    // Lines pasted into a program that takes each as typed are the user's to allow.
    surface.onUnsafePaste = { text, paste in
        let alert = NSAlert()
        alert.messageText = "Paste This Text?"
        alert.informativeText = text
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Paste")
        alert.beginSheetModal(for: window) { if $0 == .alertSecondButtonReturn { paste() } }
    }
    shell.read({ surface.feed($0) }, end: { DispatchQueue.main.async { NSApp.terminate(nil) } })
    window.center()
    if let seconds = argument("--for").flatMap(Double.init) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            print("frames presented \(surface.framesDrawn), skipped \(surface.framesSkipped), bands presented \(surface.bandsPresented) of \(surface.rows / 8 + 1) a frame")
            exit(0)
        }
    }
    if scrolls {
        // The history the app's measurement prints (`scrolls` in Snapshot.swift), once the shell's prompt is up.
        let text = (1 ... 4000).map {
            "\u{1b}[3\($0 % 7 + 1)m\(String(format: "%05d", $0))\u{1b}[0m deploy -> app-\($0) != healthy => "
                + "\u{1b}[2mretrying the upstream after its timeout, as the rest of a long line does\u{1b}[0m\r\n"
        }.joined()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { DispatchQueue.global().async { surface.feed(Data(text.utf8)) } }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            for round in 1 ... 2 {
                await scrolling("up \(round)", window, surface, step: 30)
                await scrolling("down \(round)", window, surface, step: -30)
            }
            exit(0)
        }
    }
    if CommandLine.arguments.contains("--behind") {
        window.orderFrontRegardless()
    } else {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(surface)
        app.activate()
    }
    withExtendedLifetime(delegate) { app.run() }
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

/// Two seconds of a trackpad's events at the display's rate, `step` points each, with their phases, made on a thread
/// of their own as the system's come whatever the app does, as the app's own measurement makes them (`scrolling` in
/// Snapshot.swift). Prints how late they came, the main thread's passes, the frames and bands, the CPU and the window
/// server's share meanwhile, and the CPU of the second after.
@MainActor
func scrolling(_ name: String, _ window: NSWindow, _ surface: TerminalSurface, step: Int32) async {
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
    surface.onShown = { times.append($0) }
    let (cpu, frames, bands, shown) = (spent(), surface.framesDrawn, surface.bandsPresented, surface.framesShown)
    async let server = windowServer(over: 2)
    Thread.detachNewThread {
        let start = Date()
        for index in 0 ..< count {
            let stamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            DispatchQueue.main.async {
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step, wheel2: 0, wheel3: 0) else { return }
                event.timestamp = stamp
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: index == 0 ? 1 : index == count - 1 ? 4 : 2)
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
    let used = spent() - cpu
    let (drawn, presented) = (surface.framesDrawn - frames, surface.bandsPresented - bands)
    let onScreen = surface.framesShown - shown
    surface.onShown = nil
    // How evenly the frames came to the display: the gaps between them, against the window server's 60th of a second.
    let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }
    let even = gaps.count { abs($0 - 1000 / 60) < 2 }, long = gaps.count { $0 > 1000 / 60 + 2 }
    let share = await server
    let resting = spent()
    try? await Task.sleep(for: .seconds(1))
    let sorted = late.sorted(), busy = passes.filter { $0 >= 1 }.sorted()
    func ms(_ value: Double?) -> String { String(format: "%.1f", value ?? 0) }
    print("scrolling \(name): \(late.count) of \(count) events came, late by \(ms(sorted.isEmpty ? nil : sorted[sorted.count / 2])) ms at the middle and "
        + "\(ms(sorted.last)) at the most; main thread passes over a frame (\(ms(frame)) ms) \(passes.count { $0 > frame }), at the middle "
        + "\(ms(busy.isEmpty ? nil : busy[busy.count / 2])), the longest \(ms(busy.last)); \(drawn) frames (\(onScreen) shown: \(even) of their gaps a 60th, \(long) longer, the longest \(ms(gaps.max()))), \(presented) bands; \(Int(used)) ms of CPU, "
        + "the window server at \(share.map { String(format: "%.0f", $0) } ?? "?")%; \(Int(spent() - resting)) ms of CPU in the second after")
}
