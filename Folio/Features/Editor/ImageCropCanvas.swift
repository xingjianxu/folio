import SwiftUI

struct ImageCropCanvas: View {
    let image: CGImage
    @Binding var crop: ImageCrop
    let preview: Bool
    @State private var initial: ImageCrop?

    var body: some View {
        GeometryReader { bounds in
            let full = CGRect(origin: .zero, size: crop.size)
            let visible = preview ? crop.rect : full
            let scale = min(bounds.size.width / visible.width, bounds.size.height / visible.height)
            let swapped = !crop.turns.isMultiple(of: 2)
            Image(image, scale: 1, label: Text(preview ? "裁剪预览" : "裁剪原图"))
                .resizable()
                .frame(width: (swapped ? full.height : full.width) * scale,
                       height: (swapped ? full.width : full.height) * scale)
                .rotationEffect(.degrees(Double(crop.turns) * 90))
                .frame(width: full.width * scale, height: full.height * scale)
                .offset(x: -visible.minX * scale, y: -visible.minY * scale)
                .frame(width: visible.width * scale, height: visible.height * scale, alignment: .topLeading)
                .clipped()
                .overlay {
                    if !preview {
                        selection(scale: scale)
                            .contentShape(Rectangle())
                            .gesture(drag(scale: scale))
                    }
                }
                .position(x: bounds.size.width / 2, y: bounds.size.height / 2)
                .accessibilityIdentifier("imageEditCanvas")
        }
    }

    private func selection(scale: CGFloat) -> some View {
        let box = crop.rect.applying(CGAffineTransform(scaleX: scale, y: scale))
        return Canvas { context, size in
            var mask = Path(CGRect(origin: .zero, size: size))
            mask.addRect(box)
            context.fill(mask, with: .color(.black.opacity(0.58)), style: FillStyle(eoFill: true))
            context.stroke(Path(box), with: .color(.black.opacity(0.6)), lineWidth: 3)
            context.stroke(Path(box), with: .color(.white), lineWidth: 1)
            for x in [box.minX, box.maxX] {
                for y in [box.minY, box.maxY] {
                    let handle = Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10))
                    context.fill(handle, with: .color(.white))
                    context.stroke(handle, with: .color(.black.opacity(0.6)))
                }
            }
        }
    }

    private func drag(scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if initial == nil { initial = crop }
                guard var next = initial, scale > 0 else { return }
                let box = next.rect
                let start = CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale)
                let end = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                let left = start.x < box.midX
                let top = start.y < box.midY
                if abs(start.x - (left ? box.minX : box.maxX)) * scale < 12,
                   abs(start.y - (top ? box.minY : box.maxY)) * scale < 12 {
                    next.select(from: CGPoint(x: left ? box.maxX : box.minX, y: top ? box.maxY : box.minY), to: end)
                } else if box.size != next.size, box.contains(start) {
                    next.move(by: CGSize(width: end.x - start.x, height: end.y - start.y))
                } else {
                    next.select(from: start, to: end)
                }
                crop = next
            }
            .onEnded { _ in initial = nil }
    }
}
