import AppKit
import BenchCore
import SwiftUI
import UniformTypeIdentifiers

struct ScopeView: View {
    @ObservedObject var c: ScopeController
    @EnvironmentObject var model: AppModel
    @State var showCalibration = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar
                Divider()
                Group {
                    if c.settings.xyMode {
                        XYCanvas(c: c)
                    } else {
                        ScopeCanvas(c: c)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if c.settings.showFFT {
                    Divider()
                    SpectrumCanvas(c: c).frame(height: S(220))
                }
                Divider()
                MeasurementBar(c: c)
            }
            Divider()
            ScrollView {
                ScopeSidebar(c: c, showCalibration: $showCalibration).padding(10)
            }
            .frame(width: S(300))
        }
        .sheet(isPresented: $showCalibration) { CalibrationSheet(c: c) }
        .alert(c.message ?? "", isPresented: Binding(get: { c.message != nil }, set: { if !$0 { c.message = nil } })) {
            Button("OK") { c.message = nil }
        }
    }

    private var statusColor: Color {
        switch c.status {
        case "Trig'd": return .green
        case "Auto", "Roll": return .yellow
        case "Stopped": return .red
        default: return .orange
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button { c.toggleRun() } label: {
                Label(c.running ? "Stop" : "Run", systemImage: c.running ? "stop.fill" : "play.fill")
                    .frame(width: S(60))
            }
            .keyboardShortcut(.space, modifiers: [])
            .tint(c.running ? .red : .green)
            .buttonStyle(.borderedProminent)
            Button("Single") { c.single() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Auto set") { c.autoset() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Divider().frame(height: 18)
            HStack(spacing: 6) {
                Circle().fill(c.running ? statusColor : .red).frame(width: S(9), height: S(9))
                Text(c.running ? c.status : "Stopped").font(.ui(12, weight: .medium)).frame(minWidth: S(110), alignment: .leading)
            }
            if let f = c.frame, f.clipped.contains(true) {
                Label("Input clipped: increase V/div", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.ui(12))
            }
            Spacer()
            Text(planDescription).font(.ui(11)).foregroundStyle(.secondary)
            ScaledMenu(title: "Export", systemImage: "square.and.arrow.up") {
                Button("Save waveform as CSV…") {
                    if let csv = c.exportCSV() {
                        AppModel.save(text: csv, suggestedName: "scope-\(AppModel.timestamp).csv", type: .commaSeparatedText)
                    }
                }
                Button("Save screenshot as PNG…") { saveScreenshot() }
                Button("Copy measurements") { copyMeasurements() }
            }
            if model.isDemo {
                Button("Close demo") { model.closeDemo() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var planDescription: String {
        let p = c.plan
        var s = "\(SI.format(p.effectiveRate, unit: "S/s")) · \(SI.format(Double(p.screenSamples), unit: "pts", digits: 3))"
        if p.oversample > 1 { s += " · \(p.oversample)× oversampled from \(SI.format(p.rawRate, unit: "S/s"))" }
        return s
    }

    private func saveScreenshot() {
        let view = ScopeCanvas(c: c, interactive: false)
            .frame(width: 1400, height: 900)
            .background(Palette.screen)
        let r = ImageRenderer(content: view)
        r.scale = 2
        if let img = r.nsImage { AppModel.save(image: img, suggestedName: "scope-\(AppModel.timestamp).png") }
    }

    private func copyMeasurements() {
        var lines: [String] = []
        for ch in 0..<2 {
            guard let m = c.measurements[ch] else { continue }
            lines.append("CH\(ch + 1): " + MeasurementBar.items(m).map { "\($0.name) \($0.value)" }.joined(separator: ", "))
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}

// MARK: - Waveform display

struct ScopeCanvas: View {
    @ObservedObject var c: ScopeController
    var interactive = true

    enum DragTarget: Equatable {
        case channel(Int), triggerLevel, triggerPosition, timeCursor(Int), voltCursor(Int)
    }
    @State var dragTarget: DragTarget?
    @State var dragStartValue: Double = 0
    @State var hover: CGPoint?

    var margin: CGFloat { S(18) }

    var body: some View {
        GeometryReader { geo in
            let plot = CGRect(x: margin, y: margin, width: max(10, geo.size.width - 2 * margin),
                              height: max(10, geo.size.height - 2 * margin))
            Canvas { ctx, size in
                draw(ctx: &ctx, plot: plot)
            }
            .background(Palette.screen)
            .contentShape(Rectangle())
            .gesture(dragGesture(plot: plot), including: interactive ? .all : .none)
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hover = p
                case .ended: hover = nil
                }
            }
        }
    }

    // MARK: Geometry helpers

    private func yFor(volts v: Double, channel ch: Int, plot: CGRect) -> CGFloat {
        let s = c.settings.channels[ch]
        let div = v / s.displayVoltsPerDiv + s.position
        return plot.midY - CGFloat(div) * plot.height / CGFloat(ScopeSpec.divisionsY)
    }

    private func yFor(div: Double, plot: CGRect) -> CGFloat {
        plot.midY - CGFloat(div) * plot.height / CGFloat(ScopeSpec.divisionsY)
    }

    private func divFor(y: CGFloat, plot: CGRect) -> Double {
        Double((plot.midY - y) / plot.height * CGFloat(ScopeSpec.divisionsY))
    }

    // MARK: Drawing

    private func draw(ctx: inout GraphicsContext, plot: CGRect) {
        drawGrid(ctx: &ctx, plot: plot)
        let settings = c.settings
        if let f = c.frame {
            if settings.persistence {
                for (k, old) in c.history.enumerated() {
                    let alpha = 0.08 + 0.25 * Double(k) / Double(max(1, c.history.count))
                    for ch in 0..<2 where settings.channels[ch].enabled && !old.samples[ch].isEmpty {
                        drawTrace(ctx: &ctx, samples: old.samples[ch], frame: old, plot: plot,
                                  color: Palette.ch[ch].opacity(alpha), y: { yFor(volts: $0, channel: ch, plot: plot) })
                    }
                }
            }
            let math = c.mathSamples(f)
            if !math.isEmpty {
                let vpd = c.mathVoltsPerDiv
                drawTrace(ctx: &ctx, samples: math, frame: f, plot: plot, color: Palette.math,
                          y: { v in yFor(div: v / vpd, plot: plot) })
            }
            for ch in [1, 0] where settings.channels[ch].enabled && !f.samples[ch].isEmpty {
                ctx.drawLayer { layer in
                    layer.clip(to: Path(plot.insetBy(dx: 0, dy: -2)))
                    drawTrace(ctx: &layer, samples: f.samples[ch], frame: f, plot: plot, color: Palette.ch[ch],
                              y: { yFor(volts: $0, channel: ch, plot: plot) })
                }
            }
        } else {
            ctx.draw(Text("Waiting for data…").foregroundColor(.gray), at: CGPoint(x: plot.midX, y: plot.midY))
        }
        drawMarkers(ctx: &ctx, plot: plot)
        drawCursors(ctx: &ctx, plot: plot)
        drawLabels(ctx: &ctx, plot: plot)
    }

    private func drawGrid(ctx: inout GraphicsContext, plot: CGRect) {
        var minor = Path()
        let nx = ScopeSpec.divisionsX, ny = ScopeSpec.divisionsY
        for i in 0...nx {
            let x = plot.minX + plot.width * CGFloat(i) / CGFloat(nx)
            minor.move(to: CGPoint(x: x, y: plot.minY)); minor.addLine(to: CGPoint(x: x, y: plot.maxY))
        }
        for j in 0...ny {
            let y = plot.minY + plot.height * CGFloat(j) / CGFloat(ny)
            minor.move(to: CGPoint(x: plot.minX, y: y)); minor.addLine(to: CGPoint(x: plot.maxX, y: y))
        }
        ctx.stroke(minor, with: .color(Palette.grid), style: StrokeStyle(lineWidth: 0.6, dash: [2, 3]))
        var axes = Path()
        axes.move(to: CGPoint(x: plot.midX, y: plot.minY)); axes.addLine(to: CGPoint(x: plot.midX, y: plot.maxY))
        axes.move(to: CGPoint(x: plot.minX, y: plot.midY)); axes.addLine(to: CGPoint(x: plot.maxX, y: plot.midY))
        // Small ticks every 1/5 division on the centre axes.
        for i in 0...(nx * 5) {
            let x = plot.minX + plot.width * CGFloat(i) / CGFloat(nx * 5)
            axes.move(to: CGPoint(x: x, y: plot.midY - 3)); axes.addLine(to: CGPoint(x: x, y: plot.midY + 3))
        }
        for j in 0...(ny * 5) {
            let y = plot.minY + plot.height * CGFloat(j) / CGFloat(ny * 5)
            axes.move(to: CGPoint(x: plot.midX - 3, y: y)); axes.addLine(to: CGPoint(x: plot.midX + 3, y: y))
        }
        ctx.stroke(axes, with: .color(Palette.gridStrong), lineWidth: 0.7)
        ctx.stroke(Path(plot), with: .color(Palette.gridStrong), lineWidth: 1)
    }

    /// Draws a trace: envelope when there are many samples per pixel, interpolated line when there are few.
    private func drawTrace(ctx: inout GraphicsContext, samples: [Float], frame f: ScopeFrame, plot: CGRect,
                           color: Color, y: (Double) -> CGFloat) {
        let screen = Double(f.screenSamples)
        guard screen > 0, !samples.isEmpty else { return }
        // Roll mode: newest sample at the right edge.
        let leftIndex: Double = f.roll ? Double(samples.count) - screen : f.xShift
        let pxPerSample = Double(plot.width) / screen
        let xOf: (Double) -> CGFloat = { k in plot.minX + CGFloat((k - leftIndex) * pxPerSample) }
        let samplesPerPixel = 1 / pxPerSample
        var path = Path()
        if samplesPerPixel > 2 {
            let cols = Int(plot.width)
            let env = Resample.minMax(samples, start: leftIndex, step: samplesPerPixel, columns: cols)
            var started = false
            for (i, mm) in env.enumerated() where !mm.0.isNaN {
                let x = plot.minX + CGFloat(i) + 0.5
                let y1 = y(Double(mm.0)), y2 = y(Double(mm.1))
                if !started { path.move(to: CGPoint(x: x, y: y1)); started = true } else { path.addLine(to: CGPoint(x: x, y: y1)) }
                path.addLine(to: CGPoint(x: x, y: y2))
            }
            ctx.stroke(path, with: .color(color), lineWidth: 1)
            return
        }
        let first = max(0, Int(leftIndex.rounded(.down)) - 1)
        let last = min(samples.count - 1, Int((leftIndex + screen).rounded(.up)) + 1)
        guard first < last else { return }
        let visible = Array(samples[first...last])
        if c.settings.dots {
            for (k, v) in visible.enumerated() {
                let p = CGPoint(x: xOf(Double(first + k)), y: y(Double(v)))
                ctx.fill(Path(CGRect(x: p.x - 1.2, y: p.y - 1.2, width: 2.4, height: 2.4)), with: .color(color))
            }
            return
        }
        var pts: [Float] = visible
        var step = 1.0
        if c.settings.interpolate && pxPerSample > 6 && visible.count > 3 {
            let factor = min(32, max(2, Int(pxPerSample / 2)))
            pts = Resample.sinc(visible, factor: factor)
            step = 1 / Double(factor)
        }
        for (k, v) in pts.enumerated() {
            let p = CGPoint(x: xOf(Double(first) + Double(k) * step), y: y(Double(v)))
            if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        ctx.stroke(path, with: .color(color), lineWidth: 1.3)
        if pxPerSample > 12 {
            for (k, v) in visible.enumerated() {
                let p = CGPoint(x: xOf(Double(first + k)), y: y(Double(v)))
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)), with: .color(color))
            }
        }
    }

    private func drawMarkers(ctx: inout GraphicsContext, plot: CGRect) {
        let s = c.settings
        // Channel zero markers on the left.
        for ch in 0..<2 where s.channels[ch].enabled {
            let y = min(plot.maxY, max(plot.minY, yFor(div: s.channels[ch].position, plot: plot)))
            var tri = Path()
            tri.move(to: CGPoint(x: 1, y: y - S(7))); tri.addLine(to: CGPoint(x: margin - 2, y: y))
            tri.addLine(to: CGPoint(x: 1, y: y + S(7))); tri.closeSubpath()
            ctx.fill(tri, with: .color(Palette.ch[ch]))
            ctx.draw(Text("\(ch + 1)").font(.ui(9, weight: .bold)).foregroundColor(.black),
                     at: CGPoint(x: S(6), y: y))
        }
        guard !s.xyMode else { return }
        let src = s.trigger.source
        if s.channels[src].enabled {
            let ty = yFor(volts: s.trigger.level, channel: src, plot: plot)
            let y = min(plot.maxY, max(plot.minY, ty))
            var tri = Path()
            tri.move(to: CGPoint(x: plot.maxX + margin - 1, y: y - S(7))); tri.addLine(to: CGPoint(x: plot.maxX + 2, y: y))
            tri.addLine(to: CGPoint(x: plot.maxX + margin - 1, y: y + S(7))); tri.closeSubpath()
            ctx.fill(tri, with: .color(Palette.ch[src]))
            if dragTarget == .triggerLevel {
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y)); line.addLine(to: CGPoint(x: plot.maxX, y: y))
                ctx.stroke(line, with: .color(Palette.ch[src].opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
        }
        // Trigger position marker at the top.
        if !(c.frame?.roll ?? false) {
            let tx = plot.minX + plot.width * CGFloat(s.trigger.position)
            var tri = Path()
            tri.move(to: CGPoint(x: tx - S(7), y: 1)); tri.addLine(to: CGPoint(x: tx, y: margin - 2))
            tri.addLine(to: CGPoint(x: tx + S(7), y: 1)); tri.closeSubpath()
            ctx.fill(tri, with: .color(.orange))
            ctx.draw(Text("T").font(.ui(9, weight: .bold)).foregroundColor(.black), at: CGPoint(x: tx, y: S(6)))
        }
    }

    private func drawCursors(ctx: inout GraphicsContext, plot: CGRect) {
        let s = c.settings
        if s.timeCursors {
            for (i, t) in s.cursorT.enumerated() {
                let x = plot.minX + plot.width * CGFloat(t)
                var p = Path(); p.move(to: CGPoint(x: x, y: plot.minY)); p.addLine(to: CGPoint(x: x, y: plot.maxY))
                ctx.stroke(p, with: .color(Palette.cursor), style: StrokeStyle(lineWidth: 1, dash: [6, 3]))
                ctx.draw(Text(i == 0 ? "A" : "B").font(.ui(10, weight: .bold)).foregroundColor(Palette.cursor),
                         at: CGPoint(x: x + S(7), y: plot.minY + S(8)))
            }
        }
        if s.voltCursors {
            for (i, d) in s.cursorV.enumerated() {
                let y = yFor(div: d, plot: plot)
                var p = Path(); p.move(to: CGPoint(x: plot.minX, y: y)); p.addLine(to: CGPoint(x: plot.maxX, y: y))
                ctx.stroke(p, with: .color(Palette.cursor), style: StrokeStyle(lineWidth: 1, dash: [6, 3]))
                ctx.draw(Text(i == 0 ? "A" : "B").font(.ui(10, weight: .bold)).foregroundColor(Palette.cursor),
                         at: CGPoint(x: plot.minX + S(8), y: y - S(8)))
            }
        }
    }

    private func drawLabels(ctx: inout GraphicsContext, plot: CGRect) {
        let s = c.settings
        var x = plot.minX + 6
        let y = plot.maxY - S(14)
        for ch in 0..<2 where s.channels[ch].enabled {
            let cs = s.channels[ch]
            let txt = "CH\(ch + 1) \(SI.format(cs.displayVoltsPerDiv, unit: "V"))/div \(cs.ac ? "AC" : "DC")\(cs.probe == 10 ? " ×10" : "")\(cs.inverted ? " INV" : "")"
            let label = ctx.resolve(Text(txt).font(.ui(11, design: .monospaced)).foregroundColor(Palette.ch[ch]))
            ctx.draw(label, at: CGPoint(x: x, y: y), anchor: .leading)
            x += max(S(210), label.measure(in: CGSize(width: 10_000, height: 100)).width + S(24))
        }
        if s.math != .off {
            ctx.draw(Text("M \(s.math.rawValue) \(SI.format(c.mathVoltsPerDiv, unit: s.math == .product ? "V²" : "V"))/div")
                .font(.ui(11, design: .monospaced)).foregroundColor(Palette.math),
                     at: CGPoint(x: x, y: y), anchor: .leading)
        }
        let tb = "\(SI.format(s.timebase, unit: "s"))/div"
        ctx.draw(Text(tb).font(.ui(11, design: .monospaced)).foregroundColor(.white),
                 at: CGPoint(x: plot.maxX - 6, y: y), anchor: .trailing)
        let trig = "Trig CH\(s.trigger.source + 1) \(s.trigger.slope == .rising ? "↑" : s.trigger.slope == .falling ? "↓" : "↕") \(SI.format(s.trigger.level, unit: "V"))"
        ctx.draw(Text(trig).font(.ui(11, design: .monospaced)).foregroundColor(.orange),
                 at: CGPoint(x: plot.maxX - 6, y: plot.minY + S(10)), anchor: .trailing)

        if let h = hover, plot.contains(h), let f = c.frame, interactive {
            let t = (Double(h.x - plot.minX) / Double(plot.width) - (f.roll ? 1 : s.trigger.position)) * f.timeSpan
            let div = divFor(y: h.y, plot: plot)
            var parts = ["t = \(SI.format(t, unit: "s"))"]
            for ch in 0..<2 where s.channels[ch].enabled {
                let v = (div - s.channels[ch].position) * s.channels[ch].displayVoltsPerDiv
                parts.append("CH\(ch + 1) \(SI.format(v, unit: "V"))")
            }
            ctx.draw(Text(parts.joined(separator: "   ")).font(.ui(10, design: .monospaced)).foregroundColor(.gray),
                     at: CGPoint(x: plot.minX + 6, y: plot.minY + S(10)), anchor: .leading)
        }
    }

    // MARK: Interaction

    private func dragGesture(plot: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                if dragTarget == nil { dragTarget = hitTest(g.startLocation, plot: plot) }
                guard let target = dragTarget else { return }
                let p = g.location
                var s = c.settings
                switch target {
                case .channel(let ch):
                    s.channels[ch].position = max(-4, min(4, (divFor(y: p.y, plot: plot) * 10).rounded() / 10))
                case .triggerLevel:
                    let ch = s.trigger.source
                    let div = divFor(y: p.y, plot: plot) - s.channels[ch].position
                    s.trigger.level = div * s.channels[ch].displayVoltsPerDiv
                case .triggerPosition:
                    s.trigger.position = max(0, min(1, Double((p.x - plot.minX) / plot.width)))
                case .timeCursor(let i):
                    s.cursorT[i] = max(0, min(1, Double((p.x - plot.minX) / plot.width)))
                case .voltCursor(let i):
                    s.cursorV[i] = max(-4, min(4, divFor(y: p.y, plot: plot)))
                }
                c.settings = s
            }
            .onEnded { _ in dragTarget = nil }
    }

    private func hitTest(_ p: CGPoint, plot: CGRect) -> DragTarget? {
        let s = c.settings
        if p.x < plot.minX + 4 {
            let best = (0..<2).filter { s.channels[$0].enabled }
                .min { abs(yFor(div: s.channels[$0].position, plot: plot) - p.y) < abs(yFor(div: s.channels[$1].position, plot: plot) - p.y) }
            return best.map { .channel($0) }
        }
        if p.x > plot.maxX - 4 { return .triggerLevel }
        if p.y < plot.minY + 4 { return .triggerPosition }
        if s.timeCursors {
            for (i, t) in s.cursorT.enumerated() where abs(plot.minX + plot.width * CGFloat(t) - p.x) < 8 { return .timeCursor(i) }
        }
        if s.voltCursors {
            for (i, d) in s.cursorV.enumerated() where abs(yFor(div: d, plot: plot) - p.y) < 8 { return .voltCursor(i) }
        }
        // Dragging inside the screen moves the trigger level, like the knob on a bench scope.
        return .triggerLevel
    }
}

// MARK: - XY mode

struct XYCanvas: View {
    @ObservedObject var c: ScopeController

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height) - 30
            let plot = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
            var grid = Path()
            for i in 0...8 {
                let t = CGFloat(i) / 8
                grid.move(to: CGPoint(x: plot.minX + plot.width * t, y: plot.minY))
                grid.addLine(to: CGPoint(x: plot.minX + plot.width * t, y: plot.maxY))
                grid.move(to: CGPoint(x: plot.minX, y: plot.minY + plot.height * t))
                grid.addLine(to: CGPoint(x: plot.maxX, y: plot.minY + plot.height * t))
            }
            ctx.stroke(grid, with: .color(Palette.grid), lineWidth: 0.6)
            ctx.stroke(Path(plot), with: .color(Palette.gridStrong), lineWidth: 1)
            guard let f = c.frame, !f.samples[0].isEmpty, !f.samples[1].isEmpty else {
                ctx.draw(Text("XY mode needs both channels").foregroundColor(.gray), at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let s = c.settings
            let n = min(f.samples[0].count, f.samples[1].count, f.screenSamples)
            let stride = max(1, n / 20_000)
            var path = Path()
            var k = 0
            while k < n {
                let xd = Double(f.samples[0][k]) / s.channels[0].displayVoltsPerDiv + s.channels[0].position
                let yd = Double(f.samples[1][k]) / s.channels[1].displayVoltsPerDiv + s.channels[1].position
                let p = CGPoint(x: plot.midX + CGFloat(xd) * plot.width / 8, y: plot.midY - CGFloat(yd) * plot.height / 8)
                if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
                k += stride
            }
            ctx.stroke(path, with: .color(Palette.fft), lineWidth: 1)
            ctx.draw(Text("X: CH1 \(SI.format(s.channels[0].displayVoltsPerDiv, unit: "V"))/div   Y: CH2 \(SI.format(s.channels[1].displayVoltsPerDiv, unit: "V"))/div")
                .font(.ui(11, design: .monospaced)).foregroundColor(.white),
                     at: CGPoint(x: plot.minX + 4, y: plot.maxY + 10), anchor: .leading)
        }
        .background(Palette.screen)
    }
}

// MARK: - Spectrum

struct SpectrumCanvas: View {
    @ObservedObject var c: ScopeController
    let top = 20.0, bottom = -100.0

    var body: some View {
        Canvas { ctx, size in
            let plot = CGRect(x: S(44), y: 8, width: size.width - S(56), height: size.height - S(28))
            var grid = Path()
            var db = bottom
            while db <= top {
                let y = yFor(db, plot)
                grid.move(to: CGPoint(x: plot.minX, y: y)); grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                ctx.draw(Text("\(Int(db))").font(.ui(9)).foregroundColor(.gray), at: CGPoint(x: plot.minX - 4, y: y), anchor: .trailing)
                db += 20
            }
            ctx.stroke(grid, with: .color(Palette.grid), lineWidth: 0.6)
            ctx.stroke(Path(plot), with: .color(Palette.gridStrong), lineWidth: 1)
            ctx.draw(Text("dBV").font(.ui(9)).foregroundColor(.gray), at: CGPoint(x: 4, y: plot.minY), anchor: .topLeading)
            guard let sp = c.spectrum, sp.magnitudes.count > 2 else {
                ctx.draw(Text(c.frame?.roll == true ? "FFT is not available in roll mode" : "Waiting for data…").foregroundColor(.gray),
                         at: CGPoint(x: plot.midX, y: plot.midY))
                return
            }
            let logX = c.settings.fftLogFrequency
            let fmax = sp.nyquist
            let fmin = max(sp.binWidth, fmax / 1e4)
            func xFor(_ f: Double) -> CGFloat {
                if logX {
                    let t = (log10(max(f, fmin)) - log10(fmin)) / (log10(fmax) - log10(fmin))
                    return plot.minX + plot.width * CGFloat(t)
                }
                return plot.minX + plot.width * CGFloat(f / fmax)
            }
            // Frequency axis labels.
            for k in 0...5 {
                let f = logX ? fmin * pow(fmax / fmin, Double(k) / 5) : fmax * Double(k) / 5
                ctx.draw(Text(SI.format(f, unit: "Hz", digits: 2)).font(.ui(9)).foregroundColor(.gray),
                         at: CGPoint(x: xFor(f), y: plot.maxY + S(9)))
            }
            // Peak-hold per pixel column.
            let cols = Int(plot.width)
            var colMax = [Double](repeating: -.infinity, count: cols)
            for i in 1..<sp.magnitudes.count {
                let x = Int(xFor(Double(i) * sp.binWidth) - plot.minX)
                if x >= 0 && x < cols { colMax[x] = max(colMax[x], sp.dBV(i)) }
            }
            var path = Path()
            var started = false
            var lastY = yFor(bottom, plot)
            for x in 0..<cols {
                let y: CGFloat
                if colMax[x].isFinite { y = yFor(colMax[x], plot); lastY = y } else { y = lastY }
                let pt = CGPoint(x: plot.minX + CGFloat(x), y: y)
                if !started { path.move(to: pt); started = true } else { path.addLine(to: pt) }
            }
            ctx.stroke(path, with: .color(Palette.fft), lineWidth: 1)
            for (i, p) in sp.peaks(count: 4).enumerated() {
                let x = xFor(p.frequency)
                let y = yFor(20 * log10(max(p.magnitude, 1e-9)), plot)
                ctx.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(.white))
                ctx.draw(Text("\(SI.format(p.frequency, unit: "Hz")) \(String(format: "%.1f", 20 * log10(max(p.magnitude, 1e-9)))) dBV")
                    .font(.ui(10, weight: i == 0 ? .bold : .regular)).foregroundColor(.white),
                         at: CGPoint(x: x + 5, y: y - S(8)), anchor: .leading)
            }
            var info = "CH\(c.settings.fftSource + 1) · \(c.settings.fftWindow.rawValue) · RBW \(SI.format(sp.binWidth, unit: "Hz"))"
            if let thd = sp.thd() { info += String(format: " · THD %.2f%%", thd * 100) }
            ctx.draw(Text(info).font(.ui(10, design: .monospaced)).foregroundColor(Palette.fft),
                     at: CGPoint(x: plot.maxX - 4, y: plot.minY + S(8)), anchor: .trailing)
        }
        .background(Palette.screen)
    }

    private func yFor(_ db: Double, _ plot: CGRect) -> CGFloat {
        let t = (min(top, max(bottom, db)) - bottom) / (top - bottom)
        return plot.maxY - plot.height * CGFloat(t)
    }
}

// MARK: - Measurements

struct MeasurementBar: View {
    @ObservedObject var c: ScopeController

    struct Item: Identifiable {
        let name: String
        let value: String
        var id: String { name }
    }

    static func items(_ m: WaveMeasurements) -> [Item] {
        let pairs: [(String, String)] = [
            ("Freq", m.frequency.map { SI.format($0, unit: "Hz", digits: 5) } ?? "--"),
            ("Period", m.period.map { SI.format($0, unit: "s", digits: 4) } ?? "--"),
            ("Vpp", SI.format(m.peakToPeak, unit: "V")),
            ("Max", SI.format(m.max, unit: "V")),
            ("Min", SI.format(m.min, unit: "V")),
            ("Mean", SI.format(m.mean, unit: "V")),
            ("RMS", SI.format(m.rms, unit: "V")),
            ("AC RMS", SI.format(m.acRMS, unit: "V")),
            ("Ampl", SI.format(m.amplitude, unit: "V")),
            ("Duty", m.dutyCycle.map { String(format: "%.1f %%", $0 * 100) } ?? "--"),
            ("Rise", m.riseTime.map { SI.format($0, unit: "s") } ?? "--"),
            ("Fall", m.fallTime.map { SI.format($0, unit: "s") } ?? "--"),
        ]
        return pairs.map { Item(name: $0.0, value: $0.1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<2, id: \.self) { ch in
                if c.settings.channels[ch].enabled, let m = c.measurements[ch] {
                    HStack(alignment: .top, spacing: 0) {
                        Text("CH\(ch + 1)").font(.ui(11, weight: .bold)).foregroundColor(Palette.ch[ch])
                            .frame(width: S(40), alignment: .leading)
                        // Wraps onto extra rows when the text is large or the window narrow.
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: S(78)), spacing: S(4), alignment: .leading)],
                                  alignment: .leading, spacing: S(3)) {
                            ForEach(Self.items(m)) { item in
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(item.name).font(.ui(9)).foregroundStyle(.secondary)
                                    Text(item.value).font(.ui(11, design: .monospaced)).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            if c.settings.timeCursors || c.settings.voltCursors {
                cursorReadout
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cursorReadout: some View {
        let s = c.settings
        var parts: [String] = []
        if s.timeCursors, let f = c.frame {
            let dt = (s.cursorT[1] - s.cursorT[0]) * f.timeSpan
            parts.append("ΔT \(SI.format(dt, unit: "s"))")
            if dt != 0 { parts.append("1/ΔT \(SI.format(1 / abs(dt), unit: "Hz"))") }
            // Values of each channel at the cursors.
            for ch in 0..<2 where s.channels[ch].enabled && !f.samples[ch].isEmpty {
                let vals = s.cursorT.map { t -> String in
                    let idx = Int((t * Double(f.screenSamples) + f.xShift).rounded())
                    let i = min(max(0, f.roll ? f.samples[ch].count - f.screenSamples + idx : idx), f.samples[ch].count - 1)
                    return SI.format(Double(f.samples[ch][max(0, i)]), unit: "V")
                }
                parts.append("CH\(ch + 1) A \(vals[0]) B \(vals[1])")
            }
        }
        if s.voltCursors {
            let ch = s.cursorChannel
            let vpd = s.channels[ch].displayVoltsPerDiv
            let va = (s.cursorV[0] - s.channels[ch].position) * vpd
            let vb = (s.cursorV[1] - s.channels[ch].position) * vpd
            parts.append("CH\(ch + 1) VA \(SI.format(va, unit: "V")) VB \(SI.format(vb, unit: "V")) ΔV \(SI.format(vb - va, unit: "V"))")
        }
        return Text(parts.joined(separator: "    "))
            .font(.ui(11, design: .monospaced))
            .foregroundColor(Palette.cursor)
    }
}
