import SwiftUI

/// Preview transforms never touch the original image or the edit session.
struct ImagePreviewTransform {
    private(set) var turns = 0
    private(set) var zoom: CGFloat = 1

    func scale(by factor: CGFloat) -> CGFloat { min(16, max(0.25, zoom * factor)) }
    mutating func magnify(by factor: CGFloat) { zoom = scale(by: factor) }
    mutating func fit() { zoom = 1 }

    mutating func rotate(degrees: Double) {
        let steps = Int((degrees / 90).rounded()) % 4
        turns = (turns + steps + 4) % 4
    }
}

struct ImagePreviewView<StatusBar: View>: View {
    let image: PreviewImage
    let localFiles: LocalDirectorySource
    let statusBar: StatusBar
    #if os(macOS)
    @Environment(\.editingImage) private var editingImage
    #endif
    @State private var transform = ImagePreviewTransform()
    @GestureState private var pinch: CGFloat = 1
    @State private var background = Backdrop.checkerboard
    @State private var showInfo = false
    @State private var picking = false
    private final class SamplingGeometry {
        var pointer: CGPoint?
        var frame = CGRect.zero
    }

    @Environment(\.displayScale) private var displayScale
    @State private var geometry = SamplingGeometry()
    @State private var sample: PreviewImageAnalysis.Sample?
    @State private var detailed: (edge: Int, bitmap: CGImage)?
    @State private var analysis: PreviewImageAnalysis?
    @State private var analysisFailed = false

    private enum AnalysisMode: Hashable { case idle, histogram, sampling }
    private struct AnalysisRequest: Hashable {
        let mode: AnalysisMode
        let bitmap: ObjectIdentifier
    }

    private var bitmap: CGImage { detailed?.bitmap ?? image.bitmap }
    private var analysisMode: AnalysisMode {
        if picking { return .sampling }
        return showInfo ? .histogram : .idle
    }

    private enum Backdrop: String, CaseIterable {
        case checkerboard = "棋盘格", white = "白色", black = "黑色"
    }

    var body: some View {
        GeometryReader { bounds in
            // A search sheet can leave less than 60 pt above the filmstrip.
            if bounds.size.height < 100 && bounds.size.width > 450 {
                HStack(spacing: 8) {
                    footer.frame(width: 190)
                    canvas
                    controls.frame(width: 190)
                }
            } else {
                VStack(spacing: 0) {
                    canvas.padding(.bottom, 4)
                    controls
                    footer
                }
            }
        }
        .task(id: AnalysisRequest(mode: analysisMode, bitmap: ObjectIdentifier(bitmap))) {
            analysisFailed = false
            if !picking {
                analysis?.discardPixels()
                sample = nil
                guard showInfo else { return }
            }
            do {
                var result = try await PreviewImageAnalysis.analyze(bitmap)
                try Task.checkCancellation()
                if !picking { result.discardPixels() }
                analysis = result
                updateSample()
            } catch {
                if !Task.isCancelled { analysisFailed = true }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if picking {
            HStack {
                if let color = sample {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255,
                                    blue: Double(color.blue) / 255))
                        .frame(width: 14, height: 14)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary))
                    let channels = "R \(color.red)  G \(color.green)  B \(color.blue)  A \(color.alpha)"
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: "sRGB  \(color.hex)  \(channels)")
                        Text(verbatim: channels)
                    }
                    .monospaced()
                    .accessibilityIdentifier("previewColorSample")
                } else if analysis?.canSample != true {
                    analysisStatus
                } else {
                    Text("移到预览图上取色 · sRGB").foregroundStyle(.secondary)
                        .accessibilityIdentifier("previewColorPrompt")
                }
            }
            .font(.caption)
            .frame(height: 26)
        } else {
            statusBar
        }
    }

    private var analysisStatus: some View {
        Text(analysisFailed ? "无法分析预览图" : "正在分析预览图…")
            .foregroundStyle(.secondary)
    }

    private var canvas: some View {
        GeometryReader { bounds in
            let width = CGFloat(bitmap.width)
            let height = CGFloat(bitmap.height)
            let swap = !transform.turns.isMultiple(of: 2)
            let scale = transform.scale(by: pinch) * min(bounds.size.width / (swap ? height : width),
                                   bounds.size.height / (swap ? width : height))
            let pixels = min(CGFloat(max(image.width, image.height)), max(width, height) * scale * displayScale)
            let edge = [512, 1024, 2048, 4096].first(where: { CGFloat($0) >= pixels }) ?? 4096
            ScrollView([.horizontal, .vertical]) {
                Image(bitmap, scale: 1, label: Text(verbatim: image.name))
                    .resizable()
                    .frame(width: width * scale, height: height * scale)
                    .rotationEffect(.degrees(Double(transform.turns) * 90))
                    .frame(width: (swap ? height : width) * scale, height: (swap ? width : height) * scale)
                    .background {
                        switch background {
                        case .checkerboard: imageCheckerboard
                        case .white: Color.white
                        case .black: Color.black
                        }
                    }
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .scrollView)
                    } action: {
                        geometry.frame = $0
                        updateSample()
                    }
                    .frame(minWidth: bounds.size.width, minHeight: bounds.size.height)
                    .accessibilityIdentifier("previewImage." + image.name)
            }
            .defaultScrollAnchor(.center)
            .simultaneousGesture(MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { transform.magnify(by: $0.magnification) })
            .simultaneousGesture(RotateGesture()
                .onEnded { transform.rotate(degrees: $0.rotation.degrees) })
            .onContinuousHover { phase in
                guard picking else { return }
                switch phase {
                case .active(let point): geometry.pointer = point
                case .ended: geometry.pointer = nil
                }
                updateSample()
            }
            .onChange(of: transform.turns) { updateSample() }
            .task(id: edge) {
                if edge <= max(image.bitmap.width, image.bitmap.height) || edge == 512 {
                    detailed = nil
                    return
                }
                guard detailed?.edge != edge, let item = image.item, let resource = item.resource,
                      let version = image.version else { return }
                do {
                    let result = try await localFiles.context.withLocalRead(for: resource.id) { read in
                        guard read.version == version else { throw DirectoryFailure(.stale) }
                        return try await PreviewImage.load(read, item: item, edge: edge)
                    }
                    if !Task.isCancelled { detailed = (edge, result.bitmap) }
                } catch {
                    // Keep the last decoded preview when the file changes or is unavailable.
                }
            }
        }
    }

    private func updateSample() {
        guard picking else { return }
        let next = geometry.pointer.flatMap { analysis?.sample(at: $0, in: geometry.frame, turns: transform.turns) }
        if sample != next { sample = next }
    }

    private var controls: some View {
        HStack(spacing: 7) {
            Button("缩小", systemImage: "minus.magnifyingglass") { transform.magnify(by: 0.5) }
                .disabled(transform.zoom <= 0.25)
                .help("缩小")
                .accessibilityIdentifier("previewZoomOut")
            Button("适应窗口", systemImage: "arrow.up.left.and.arrow.down.right") { transform.fit() }
                .help("适应窗口")
                .accessibilityIdentifier("previewZoomFit")
            Button("放大", systemImage: "plus.magnifyingglass") { transform.magnify(by: 2) }
                .disabled(transform.zoom >= 16)
                .help("放大")
                .accessibilityIdentifier("previewZoomIn")
            Button("向右旋转", systemImage: "rotate.right") { transform.rotate(degrees: 90) }
                .help("向右旋转 90°")
                .accessibilityIdentifier("previewRotate")
            Menu("透明区域背景", systemImage: "checkerboard.rectangle") {
                Picker("背景", selection: $background) {
                    ForEach(Backdrop.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.inline)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("透明区域背景")
            .accessibilityIdentifier("previewBackground")
            Button("取色", systemImage: "eyedropper") {
                geometry.pointer = nil
                sample = nil
                picking.toggle()
            }
            .foregroundStyle(picking ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .help(picking ? "结束取色" : "在预览图上取色（sRGB）")
            .accessibilityIdentifier("previewColorPicker")
            #if os(macOS)
            if image.supportsEditing, let item = image.item, FileEditSession.canEdit(item), let editingImage {
                Button("编辑图片", systemImage: "crop") { editingImage.wrappedValue = item }
                    .help("编辑图片（裁剪与旋转）")
                    .accessibilityIdentifier("editImage")
            }
            #endif
            Button("图片信息与直方图", systemImage: "info.circle") { showInfo.toggle() }
                .help("图片信息与直方图")
                .accessibilityIdentifier("previewImageInfo")
                .popover(isPresented: $showInfo) {
                    information
                }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .frame(height: 22)
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("图片信息").font(.headline)
            LabeledContent("原图像素", value: image.dimensions)
            if image.width != image.bitmap.width || image.height != image.bitmap.height {
                LabeledContent("预览像素", value: "\(image.bitmap.width) × \(image.bitmap.height)")
            }
            Divider()
            Text("预览直方图 · sRGB").font(.headline)
            Group {
                if let analysis {
                    ImageHistogram(analysis: analysis)
                } else {
                    analysisStatus
                }
            }
            .frame(height: 132)
            Divider()
            if image.camera.isEmpty {
                Text("无相机信息").foregroundStyle(.secondary)
            }
            ForEach(image.camera, id: \.label) { row in
                LabeledContent(row.label, value: row.value)
                    .lineLimit(2)
                    .help(row.value)
            }
        }
        .labelStyle(.titleOnly)
        .frame(width: 280)
        .padding()
    }
}

private struct ImageHistogram: View {
    let analysis: PreviewImageAnalysis

    var body: some View {
        let peak = max(analysis.red.max() ?? 0, analysis.green.max() ?? 0, analysis.blue.max() ?? 0)
        if peak == 0 {
            Text("无可见像素").foregroundStyle(.secondary)
        } else {
            VStack(spacing: 4) {
                channel("R", .red, analysis.red, peak: peak)
                channel("G", .green, analysis.green, peak: peak)
                channel("B", .blue, analysis.blue, peak: peak)
                HStack {
                    Text("0")
                    Spacer()
                    Text("255")
                }
                .padding(.leading, 24)
                .foregroundStyle(.secondary)
            }
            .font(.caption)
            .accessibilityIdentifier("previewHistogram")
        }
    }

    private func channel(_ name: String, _ color: Color, _ bins: [UInt], peak: UInt) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: name).frame(width: 16)
            Canvas { context, size in
                var bars = Path()
                let width = size.width / CGFloat(bins.count)
                for (index, count) in bins.enumerated() where count > 0 {
                    let height = max(1, size.height * CGFloat(count) / CGFloat(peak))
                    bars.addRect(CGRect(x: CGFloat(index) * width, y: size.height - height, width: width, height: height))
                }
                context.fill(bars, with: .color(color))
            }
            .frame(height: 34)
            .background(.quaternary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue("峰值色阶 \(bins.indices.max(by: { bins[$0] < bins[$1] }) ?? 0)")
    }
}

// Tile a single swatch so zooming doesn't construct a grid of views.
private let imageCheckerboard: Image? = {
    guard let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
    context.setFillColor(gray: 0.87, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    context.setFillColor(gray: 0.72, alpha: 1)
    context.fill([CGRect(x: 0, y: 0, width: 8, height: 8), CGRect(x: 8, y: 8, width: 8, height: 8)])
    guard let tile = context.makeImage() else { return nil }
    return Image(decorative: tile, scale: 1).resizable(resizingMode: .tile)
}()
