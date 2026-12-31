import SwiftUI

struct SamplePreviewView: View {
    @State var preview: SamplePreview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: FolioVisualStyle.Spacing.medium) {
                Text(preview.item.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("previewTitle")
                Spacer()
                Text("\(preview.index + 1) / \(preview.items.count)")
                    .monospacedDigit()
                    .accessibilityLabel("第 \(preview.index + 1) 项，共 \(preview.items.count) 项")
                    .foregroundStyle(.secondary)
                Button("上一项", systemImage: "chevron.left") { preview.move(by: -1) }
                    .disabled(preview.index == 0)
                Button("下一项", systemImage: "chevron.right") { preview.move(by: 1) }
                    .disabled(preview.index == preview.items.count - 1)
                Button("关闭预览", systemImage: "xmark") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("closePreview")
            }
            .labelStyle(.iconOnly)
            .padding(FolioVisualStyle.Spacing.large)
            Divider()
            SamplePreviewContent(item: preview.item).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 480, height: 320)
        #if os(macOS)
        .background(SheetKeyInput.preview { dismiss() })
        #endif
        .focusable()
        .focusEffectDisabled()
        .onKeyPress { press in
            switch press.key {
            case .space where press.phase == .down: dismiss()
            case .upArrow, .leftArrow: preview.move(by: -1)
            case .downArrow, .rightArrow: preview.move(by: 1)
            default: return .ignored
            }
            return .handled
        }
    }
}

struct SamplePreviewContent: View {
    let item: BrowserItem

    var body: some View {
        switch SamplePreview.content(for: item) {
        case .note(let title, let body):
            VStack(alignment: .leading, spacing: FolioVisualStyle.Spacing.large) {
                Text(title).font(.title.bold())
                Text(body).font(.title3).lineSpacing(6)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .landscape(let landscape):
            SampleLandscape(scene: landscape)
        case .unavailable:
            ContentUnavailableView("暂无预览", systemImage: item.kind.systemImage,
                                   description: Text("\(item.typeLabel) · \(item.sizeLabel)"))
        }
    }
}

private struct SampleLandscape: View {
    let scene: SamplePreview.Landscape

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let sky: [Color] = switch scene {
            case .sunrise: [.orange, .yellow]
            case .dusk: [.indigo, .pink]
            case .lake: [.blue, .mint]
            }
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(Gradient(colors: sky), startPoint: .zero,
                                               endPoint: CGPoint(x: 0, y: h * 0.74)))
            let x = w * (scene == .dusk ? 0.23 : 0.7)
            context.fill(Path(ellipseIn: CGRect(x: x, y: h * 0.18, width: 54, height: 54)),
                         with: .color(.white.opacity(0.86)))
            for (i, peaks) in [[0.5, 0.26, 0.56, 0.38, 0.64], [0.44, 0.63, 0.48, 0.68, 0.33]].enumerated() {
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: h * 0.74))
                for (j, height) in peaks.enumerated() {
                    ridge.addLine(to: CGPoint(x: w * CGFloat(j) / 4, y: h * height))
                }
                ridge.addLine(to: CGPoint(x: w, y: h * 0.74))
                context.fill(ridge, with: .color(.black.opacity(i == 0 ? 0.25 : 0.5)))
            }
            let shore = CGRect(x: 0, y: h * 0.74, width: w, height: h * 0.26)
            context.fill(Path(shore), with: .color(.blue.opacity(0.42)))
        }
        .accessibilityElement()
        .accessibilityLabel(scene == .sunrise ? "群山日出" : scene == .dusk ? "暮色山影" : "湖畔群山")
        .accessibilityIdentifier("previewLandscape")
    }
}
