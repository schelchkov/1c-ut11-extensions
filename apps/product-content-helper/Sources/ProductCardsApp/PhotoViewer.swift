import SwiftUI
import AppKit

struct PhotoViewer: View {
    let image: NSImage
    @Environment(\.dismiss) private var dismiss
    @State private var zoom = 1.0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("Просмотр фотографии").font(.headline)
                Spacer()
                Button { zoom = max(1, zoom - 0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                    .accessibilityLabel("Уменьшить").disabled(zoom <= 1)
                Slider(value: $zoom, in: 1...4).frame(width: 150).accessibilityLabel("Масштаб фото")
                Button { zoom = min(4, zoom + 0.5) } label: { Image(systemName: "plus.magnifyingglass") }
                    .accessibilityLabel("Увеличить").disabled(zoom >= 4)
                Button("Вписать") { zoom = 1 }.disabled(zoom == 1)
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            GeometryReader { geometry in
                let width = max(1, geometry.size.width - 32)
                let height = max(1, geometry.size.height - 32)
                let scale = min(width / max(1, image.size.width), height / max(1, image.size.height))
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image).resizable().interpolation(.high)
                        .frame(width: image.size.width * scale * zoom, height: image.size.height * scale * zoom)
                        .frame(minWidth: width, minHeight: height)
                        .padding(16)
                }
            }.background(Color(nsColor: .textBackgroundColor))
        }.frame(width: 860, height: 640)
    }
}
