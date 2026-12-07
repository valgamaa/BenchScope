import AppKit
import BenchCore
import SwiftUI
import UniformTypeIdentifiers

struct LogicView: View {
    @ObservedObject var c: LogicController
    @EnvironmentObject var model: AppModel
    @State var editing: DecoderEntry?
    @State var selectedDecoder: UUID?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar
                Divider()
                LogicCanvas(c: c)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                LogicFooter(c: c)
            }
            Divider()
            LogicSidebar(c: c, editing: $editing, selectedDecoder: $selectedDecoder)
                .frame(width: 310)
        }
        .sheet(item: $editing) { entry in
            DecoderEditor(c: c, entry: entry) { result in
                if let result {
                    if let i = c.settings.decoders.firstIndex(where: { $0.id == result.id }) {
                        c.settings.decoders[i] = result
                    } else {
                        c.settings.decoders.append(result)
                        selectedDecoder = result.id
                    }
                }
                editing = nil
            }
        }
        .alert(c.message ?? "", isPresented: Binding(get: { c.message != nil }, set: { if !$0 { c.message = nil } })) {
            Button("OK") { c.message = nil }
        }
    }

    private var stateText: String {
        switch c.state {
        case .idle: return c.capture.map { "\(SI.format(Double($0.count), unit: "samples")) at \(SI.format($0.sampleRate, unit: "S/s"))" } ?? "Ready"
        case .waitingForTrigger: return "Waiting for trigger…"
        case .capturing(let p): return String(format: "Capturing %.0f %%", p * 100)
        case .processing: return "Processing…"
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if c.isBusy {
                Button { c.stop() } label: { Label("Stop", systemImage: "stop.fill").frame(width: 70) }
                    .tint(.red).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.space, modifiers: [])
            } else {
                Button { c.run() } label: { Label("Capture", systemImage: "play.fill").frame(width: 70) }
                    .tint(.green).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.space, modifiers: [])
            }
            Toggle("Repeat", isOn: $c.settings.repeatCapture).toggleStyle(.checkbox)
            Divider().frame(height: 18)
            Picker("", selection: $c.settings.sixteenChannels) {
                Text("8 ch").tag(false)
                Text("16 ch").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 110)
            .disabled(c.isBusy)
            .onChange(of: c.settings.sixteenChannels) { _ in
                let maxRate = LogicSpec.maxRate(channels: c.settings.channelCount)
                if c.settings.sampleRate > maxRate { c.settings.sampleRate = maxRate }
            }
            Picker("", selection: $c.settings.sampleRate) {
                ForEach(LogicSpec.sampleRates.filter { $0 <= LogicSpec.maxRate(channels: c.settings.channelCount) }, id: \.self) {
                    Text(SI.format($0, unit: "S/s")).tag($0)
                }
            }
            .labelsHidden().frame(width: 100).disabled(c.isBusy)
            Picker("", selection: $c.settings.captureLength) {
                ForEach(LogicSpec.captureLengths, id: \.self) { n in
                    Text("\(SI.format(Double(n), unit: "", digits: 3))samples").tag(n)
                }
            }
            .labelsHidden().frame(width: 120).disabled(c.isBusy)
            Text("= \(SI.format(Double(c.settings.captureLength) / c.settings.sampleRate, unit: "s"))")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Divider().frame(height: 18)
            if case .capturing(let p) = c.state {
                ProgressView(value: p).frame(width: 80)
            } else if c.state == .waitingForTrigger || c.state == .processing {
                ProgressView().controlSize(.small)
            }
            Text(stateText).font(.system(size: 12)).lineLimit(1)
            Spacer()
            HStack(spacing: 2) {
                Button { c.zoom(by: 0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                Button { c.zoom(by: 2) } label: { Image(systemName: "plus.magnifyingglass") }
                Button { c.zoomToFit() } label: { Image(systemName: "arrow.left.and.right.square") }
                    .help("Zoom to fit")
            }
            .disabled(c.capture == nil)
            Menu {
                Button("Save capture as VCD…") {
                    if let s = c.exportVCD() {
                        AppModel.save(text: s, suggestedName: "logic-\(AppModel.timestamp).vcd", type: UTType(filenameExtension: "vcd") ?? .plainText)
                    }
                }
                Button("Save decoded data as CSV…") {
                    if let s = c.exportDecodedCSV() {
                        AppModel.save(text: s, suggestedName: "decoded-\(AppModel.timestamp).csv", type: .commaSeparatedText)
                    }
                }
                .disabled(c.settings.decoders.isEmpty)
            } label: { Label("Export", systemImage: "square.and.arrow.up") }
            .frame(width: 100)
            .disabled(c.capture == nil)
            if model.isDemo { Button("Close demo") { model.closeDemo() } }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - Waveform canvas

@MainActor
final class ScrollZoomMonitor: ObservableObject {
    private var monitor: Any?
    var hoverX: CGFloat?
    var plotMinX: CGFloat = 0
    var plotWidth: CGFloat = 1
    weak var controller: LogicController?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] e in
            guard let self, let x = self.hoverX, let c = self.controller, c.capture != nil else { return e }
            // Hold Option to scroll the channel list instead of zooming.
            if e.modifierFlags.contains(.option) { return e }
            let anchor = c.viewStart + Double((x - self.plotMinX) / self.plotWidth) * c.viewSpan
            if e.type == .magnify {
                c.zoom(by: 1 + Double(e.magnification) * 2, around: anchor)
                return nil
            }
            let dx = Double(e.scrollingDeltaX), dy = Double(e.scrollingDeltaY)
            if abs(dx) > abs(dy) || e.modifierFlags.contains(.shift) {
                let d = abs(dx) > abs(dy) ? dx : dy
                c.pan(bySamples: -d / Double(self.plotWidth) * c.viewSpan * (e.hasPreciseScrollingDeltas ? 1 : 10))
            } else if dy != 0 {
                let k = e.hasPreciseScrollingDeltas ? 0.01 : 0.1
                c.zoom(by: exp(dy * k), around: anchor)
            }
            return nil
        }
    }

    func remove() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
}

struct LogicLayout {
    static let gutter: CGFloat = 92
    static let ruler: CGFloat = 24
    static let channelHeight: CGFloat = 26
    static let decoderHeight: CGFloat = 24
}

struct LogicCanvas: View {
    @ObservedObject var c: LogicController
    @StateObject var scroll = ScrollZoomMonitor()
    @State var dragStartView: Double?
    @State var hover: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let plotWidth = max(10, geo.size.width - LogicLayout.gutter - 8)
            ScrollView(.vertical) {
                Canvas { ctx, size in
                    draw(ctx: &ctx, size: size, plotWidth: plotWidth)
                }
                .frame(height: contentHeight)
                .contentShape(Rectangle())
                .gesture(drag(plotWidth: plotWidth))
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        hover = p
                        scroll.hoverX = p.x >= LogicLayout.gutter ? p.x : nil
                    case .ended:
                        hover = nil
                        scroll.hoverX = nil
                    }
                }
            }
            .background(Palette.screen)
            .onAppear {
                scroll.controller = c
                scroll.plotMinX = LogicLayout.gutter
                scroll.plotWidth = plotWidth
                scroll.install()
            }
            .onChange(of: plotWidth) { w in scroll.plotWidth = w }
            .onDisappear { scroll.remove() }
        }
    }

    private var visibleChannels: [Int] {
        (0..<c.settings.channelCount).filter { !c.settings.hidden[$0] }
    }

    private var decoderRows: [(entry: DecoderEntry, row: Int, name: String)] {
        var out: [(entry: DecoderEntry, row: Int, name: String)] = []
        for e in c.settings.decoders {
            for (i, name) in e.config.rowNames.enumerated() { out.append((entry: e, row: i, name: name)) }
        }
        return out
    }

    private var contentHeight: CGFloat {
        LogicLayout.ruler + CGFloat(visibleChannels.count) * LogicLayout.channelHeight
            + CGFloat(decoderRows.count) * LogicLayout.decoderHeight + 12
    }

    private func xFor(_ sample: Double, plotWidth: CGFloat) -> CGFloat {
        LogicLayout.gutter + CGFloat((sample - c.viewStart) / c.viewSpan) * plotWidth
    }

    private func sampleFor(x: CGFloat, plotWidth: CGFloat) -> Double {
        c.viewStart + Double((x - LogicLayout.gutter) / plotWidth) * c.viewSpan
    }

    // MARK: Drawing

    private func draw(ctx: inout GraphicsContext, size: CGSize, plotWidth: CGFloat) {
        guard let cap = c.capture else {
            ctx.draw(Text(c.isBusy ? "Capturing…" : "Press Capture (space) to record").foregroundColor(.gray),
                     at: CGPoint(x: size.width / 2, y: 80))
            drawGutter(ctx: &ctx)
            return
        }
        drawRuler(ctx: &ctx, cap: cap, plotWidth: plotWidth)
        var y = LogicLayout.ruler
        for ch in visibleChannels {
            drawChannel(ctx: &ctx, cap: cap, ch: ch, top: y, plotWidth: plotWidth)
            y += LogicLayout.channelHeight
        }
        for row in decoderRows {
            drawDecoderRow(ctx: &ctx, cap: cap, entry: row.entry, row: row.row, top: y, plotWidth: plotWidth)
            y += LogicLayout.decoderHeight
        }
        drawGutter(ctx: &ctx)
        // Trigger marker and cursors.
        let bottom = y
        if let t = cap.triggerIndex {
            let x = xFor(Double(t), plotWidth: plotWidth)
            if x >= LogicLayout.gutter {
                var p = Path(); p.move(to: CGPoint(x: x, y: LogicLayout.ruler)); p.addLine(to: CGPoint(x: x, y: bottom))
                ctx.stroke(p, with: .color(.orange.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                ctx.draw(Text("T").font(.system(size: 10, weight: .bold)).foregroundColor(.orange), at: CGPoint(x: x + 6, y: LogicLayout.ruler - 7))
            }
        }
        for (i, cur) in [c.cursorA, c.cursorB].enumerated() {
            guard let s = cur else { continue }
            let x = xFor(s, plotWidth: plotWidth)
            guard x >= LogicLayout.gutter else { continue }
            var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: bottom))
            ctx.stroke(p, with: .color(Palette.cursor), lineWidth: 1)
            ctx.draw(Text(i == 0 ? "A" : "B").font(.system(size: 10, weight: .bold)).foregroundColor(Palette.cursor),
                     at: CGPoint(x: x + 6, y: 8))
        }
        if let h = hover, h.x > LogicLayout.gutter {
            var p = Path(); p.move(to: CGPoint(x: h.x, y: LogicLayout.ruler)); p.addLine(to: CGPoint(x: h.x, y: bottom))
            ctx.stroke(p, with: .color(.white.opacity(0.15)), lineWidth: 1)
        }
    }

    private func drawGutter(ctx: inout GraphicsContext) {
        var y = LogicLayout.ruler
        for ch in visibleChannels {
            let rect = CGRect(x: 0, y: y, width: LogicLayout.gutter - 4, height: LogicLayout.channelHeight)
            ctx.fill(Path(rect), with: .color(Palette.screen))
            ctx.fill(Path(roundedRect: CGRect(x: 4, y: y + 5, width: 6, height: LogicLayout.channelHeight - 10), cornerRadius: 2),
                     with: .color(channelColor(ch)))
            ctx.draw(Text(c.settings.names[ch]).font(.system(size: 11, weight: .medium)).foregroundColor(.white),
                     at: CGPoint(x: 16, y: y + LogicLayout.channelHeight / 2), anchor: .leading)
            let cond = c.settings.trigger.conditions[ch]
            if cond != .dontCare {
                ctx.draw(Text(cond.rawValue).font(.system(size: 11, weight: .bold)).foregroundColor(.orange),
                         at: CGPoint(x: LogicLayout.gutter - 10, y: y + LogicLayout.channelHeight / 2), anchor: .trailing)
            }
            y += LogicLayout.channelHeight
        }
        for row in decoderRows {
            ctx.draw(Text(row.name).font(.system(size: 10, weight: .semibold)).foregroundColor(.gray),
                     at: CGPoint(x: 16, y: y + LogicLayout.decoderHeight / 2), anchor: .leading)
            y += LogicLayout.decoderHeight
        }
    }

    private func channelColor(_ ch: Int) -> Color {
        let hues: [Double] = [0.0, 0.08, 0.15, 0.33, 0.55, 0.62, 0.75, 0.85]
        return Color(hue: hues[ch % 8], saturation: ch < 8 ? 0.65 : 0.4, brightness: 0.95)
    }

    private func drawRuler(ctx: inout GraphicsContext, cap: LogicCapture, plotWidth: CGFloat) {
        let secondsSpan = c.viewSpan / cap.sampleRate
        // Pick a 1-2-5 tick spacing giving ~8-12 ticks.
        let raw = secondsSpan / 10
        let p10 = pow(10, floor(log10(raw)))
        let step = [1.0, 2.0, 5.0, 10.0].map { $0 * p10 }.first { $0 >= raw } ?? raw
        let t0 = c.viewStart / cap.sampleRate
        var t = (t0 / step).rounded(.up) * step
        var grid = Path()
        while t < t0 + secondsSpan {
            let x = xFor(t * cap.sampleRate, plotWidth: plotWidth)
            grid.move(to: CGPoint(x: x, y: LogicLayout.ruler - 6)); grid.addLine(to: CGPoint(x: x, y: 10_000))
            let rel = cap.triggerIndex.map { t - Double($0) / cap.sampleRate } ?? t
            ctx.draw(Text(SI.format(rel, unit: "s")).font(.system(size: 9)).foregroundColor(.gray),
                     at: CGPoint(x: x + 3, y: 8), anchor: .leading)
            t += step
        }
        ctx.stroke(grid, with: .color(Palette.grid), lineWidth: 0.6)
    }

    private func drawChannel(ctx: inout GraphicsContext, cap: LogicCapture, ch: Int, top: CGFloat, plotWidth: CGFloat) {
        let hiY = top + 5, loY = top + LogicLayout.channelHeight - 5
        let color = channelColor(ch)
        let s0 = max(0, Int(c.viewStart.rounded(.down)))
        let s1 = min(cap.count, Int((c.viewStart + c.viewSpan).rounded(.up)) + 1)
        guard s0 < s1 else { return }
        let ts = cap.transitions(ch, in: (s0 + 1)..<s1)
        let cols = Int(plotWidth)
        var line = Path()
        var busy = Path()
        if ts.count > cols * 2 {
            // Dense: decide per pixel column.
            var lastLevel: Bool? = nil
            let all = cap.transitions[ch]
            var idx = ts.startIndex  // first transition after s0 (ts is a slice of `all`)
            for col in 0..<cols {
                let a = max(s0, Int(sampleFor(x: LogicLayout.gutter + CGFloat(col), plotWidth: plotWidth)))
                let b = min(s1, Int(sampleFor(x: LogicLayout.gutter + CGFloat(col + 1), plotWidth: plotWidth)))
                guard a < cap.count, a < b else { continue }
                while idx < all.endIndex && all[idx] <= a { idx += 1 }
                let x = LogicLayout.gutter + CGFloat(col)
                if idx < all.endIndex && all[idx] < b {
                    busy.addRect(CGRect(x: x, y: hiY, width: 1, height: loY - hiY))
                    lastLevel = nil
                } else {
                    let level = cap.bit(ch, a)
                    let y = level ? hiY : loY
                    if lastLevel == nil { line.move(to: CGPoint(x: x, y: y)) } else if lastLevel != level {
                        line.addLine(to: CGPoint(x: x, y: lastLevel! ? hiY : loY)); line.addLine(to: CGPoint(x: x, y: y))
                    }
                    line.addLine(to: CGPoint(x: x + 1, y: y))
                    lastLevel = level
                }
            }
        } else {
            var level = cap.bit(ch, s0)
            var x = max(LogicLayout.gutter, xFor(Double(s0), plotWidth: plotWidth))
            line.move(to: CGPoint(x: x, y: level ? hiY : loY))
            for t in ts {
                let nx = xFor(Double(t), plotWidth: plotWidth)
                line.addLine(to: CGPoint(x: nx, y: level ? hiY : loY))
                level.toggle()
                line.addLine(to: CGPoint(x: nx, y: level ? hiY : loY))
                x = nx
            }
            let endX = min(LogicLayout.gutter + plotWidth, xFor(Double(s1), plotWidth: plotWidth))
            line.addLine(to: CGPoint(x: endX, y: level ? hiY : loY))
            // Light fill under high levels makes busy buses readable.
        }
        ctx.fill(busy, with: .color(color.opacity(0.55)))
        ctx.stroke(line, with: .color(color), lineWidth: 1.2)
        var sep = Path()
        sep.move(to: CGPoint(x: LogicLayout.gutter, y: top + LogicLayout.channelHeight))
        sep.addLine(to: CGPoint(x: LogicLayout.gutter + plotWidth, y: top + LogicLayout.channelHeight))
        ctx.stroke(sep, with: .color(Palette.grid), lineWidth: 0.5)
    }

    private func drawDecoderRow(ctx: inout GraphicsContext, cap: LogicCapture, entry: DecoderEntry, row: Int,
                                top: CGFloat, plotWidth: CGFloat) {
        guard let items = c.decoded[entry.id] else { return }
        let s0 = c.viewStart, s1 = c.viewStart + c.viewSpan
        // Items are sorted by start; find the first that might be visible.
        var lo = 0, hi = items.count
        while lo < hi { let m = (lo + hi) / 2; if Double(items[m].end) < s0 { lo = m + 1 } else { hi = m } }
        var lastRight: CGFloat = -1
        var i = max(0, lo - 64)
        var drawn = 0
        while i < items.count && Double(items[i].start) <= s1 {
            defer { i += 1 }
            let it = items[i]
            guard it.row == row, Double(it.end) >= s0 else { continue }
            let x0 = max(LogicLayout.gutter, xFor(Double(it.start), plotWidth: plotWidth))
            let x1 = min(LogicLayout.gutter + plotWidth, max(x0 + 2, xFor(Double(it.end), plotWidth: plotWidth)))
            if x1 <= lastRight + 0.5 { continue }  // too dense to draw separately
            lastRight = x1
            drawn += 1
            let rect = CGRect(x: x0, y: top + 3, width: x1 - x0, height: LogicLayout.decoderHeight - 6)
            let color = Palette.decoderColors[it.kind] ?? .gray
            if rect.width < 3 {
                ctx.fill(Path(rect), with: .color(color))
                continue
            }
            ctx.fill(Path(roundedRect: rect, cornerRadius: min(6, rect.height / 2)), with: .color(color.opacity(0.75)))
            let text = Text(it.text).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundColor(.white)
            let resolved = ctx.resolve(text)
            let ts = resolved.measure(in: CGSize(width: 1000, height: 20))
            if ts.width + 6 < rect.width {
                ctx.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY))
            }
        }
        _ = drawn
    }

    // MARK: Interaction

    private func drag(plotWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                guard c.capture != nil, g.startLocation.x > LogicLayout.gutter else { return }
                if abs(g.translation.width) > 3 {
                    if dragStartView == nil { dragStartView = c.viewStart }
                    c.viewStart = dragStartView! - Double(g.translation.width / plotWidth) * c.viewSpan
                    c.clampView()
                }
            }
            .onEnded { g in
                defer { dragStartView = nil }
                guard c.capture != nil, g.startLocation.x > LogicLayout.gutter else { return }
                if abs(g.translation.width) <= 3 && abs(g.translation.height) <= 3 {
                    let s = sampleFor(x: g.location.x, plotWidth: plotWidth)
                    if NSEvent.modifierFlags.contains(.shift) {
                        c.cursorB = s
                    } else {
                        c.cursorA = s
                    }
                }
            }
    }
}

struct LogicFooter: View {
    @ObservedObject var c: LogicController

    var body: some View {
        HStack(spacing: 18) {
            if let cap = c.capture {
                let rate = cap.sampleRate
                let ref = Double(cap.triggerIndex ?? 0)
                if let a = c.cursorA { Text("A \(SI.format((a - ref) / rate, unit: "s"))") }
                if let b = c.cursorB { Text("B \(SI.format((b - ref) / rate, unit: "s"))") }
                if let a = c.cursorA, let b = c.cursorB, a != b {
                    Text("ΔT \(SI.format(abs(b - a) / rate, unit: "s"))")
                    Text("1/ΔT \(SI.format(rate / abs(b - a), unit: "Hz"))")
                }
                Text("View \(SI.format(c.viewSpan / rate, unit: "s"))").foregroundStyle(.secondary)
                Spacer()
                Text("Click: cursor A · ⇧-click: cursor B · drag: pan · scroll/pinch: zoom · ⌥-scroll: scroll rows")
                    .foregroundStyle(.secondary)
            } else {
                Text("No capture yet").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundColor(Palette.cursor)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
