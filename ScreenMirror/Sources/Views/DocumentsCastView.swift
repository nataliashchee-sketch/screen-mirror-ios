import PDFKit
import PencilKit
import SwiftUI

/// Pick a document, then present it page by page on the TV.
struct DocumentsCastView: View {
    @Environment(CastManager.self) private var cast
    @State private var document: PDFDocument?
    @State private var title = ""
    @State private var showImporter = false
    @State private var isLoading = false
    @State private var errorText: String?

    var body: some View {
        Group {
            if let document {
                PresenterView(document: document, title: title)
            } else {
                ContentUnavailableView {
                    Label("Documents and presentations", systemImage: "doc.richtext")
                } description: {
                    Text("Show PDF, PowerPoint, Word, Excel files and pictures on the TV, page by page. Draw on slides and use a laser pointer.")
                } actions: {
                    Button("Choose File") { showImporter = true }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("button.chooseDocument")
                    if let errorText {
                        Text(errorText).font(.footnote).foregroundStyle(.red)
                    }
                }
                .overlay { if isLoading { ProgressView("Opening…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
            }
        }
        .navigationTitle(document == nil ? String(localized: "Documents") : title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if document != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: { Image(systemName: "folder") }
                        .accessibilityLabel(Text("Choose File"))
                }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: DocumentLoader.supportedTypes) { result in
            guard case .success(let url) = result else { return }
            Task {
                isLoading = true
                errorText = nil
                defer { isLoading = false }
                do {
                    document = try await DocumentLoader.load(url)
                    title = url.deletingPathExtension().lastPathComponent
                    AppAnalytics.log("document_opened", ["type": url.pathExtension.lowercased()])
                } catch {
                    errorText = String(localized: "This file could not be opened.")
                }
            }
        }
    }
}

/// Presenter mode: current slide with drawing and laser pointer, next slide preview, timer.
struct PresenterView: View {
    @Environment(CastManager.self) private var cast
    @Environment(AppSettings.self) private var settings
    let document: PDFDocument
    let title: String

    enum Tool: String, CaseIterable { case none, zoom, pen, highlighter, laser }

    @State private var index = 0
    @State private var tool: Tool = .none
    @State private var drawings: [Int: PKDrawing] = [:]
    @State private var laserPoint: CGPoint?
    @State private var canvasSize: CGSize = .zero
    @State private var startDate = Date()
    @State private var sendTask: Task<Void, Never>?
    @State private var showDevices = false
    @State private var penColor: Color = .red
    /// Magnifier: how much the slide is enlarged, and the visible part (0…1).
    @State private var zoom: CGFloat = 1
    @State private var zoomOrigin: CGPoint = .zero
    @State private var gestureZoom: CGFloat?
    @State private var gestureOrigin: CGPoint?

    private var page: PDFPage? { document.page(at: index) }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label {
                    Text(startDate, style: .timer).monospacedDigit()
                } icon: { Image(systemName: "timer") }
                Spacer()
                Text("\(index + 1) / \(document.pageCount)").monospacedDigit()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal)

            slide
                .padding(.horizontal)

            toolBar

            HStack(spacing: 16) {
                Button { go(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 56, height: 52)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                }
                .disabled(index == 0)
                Button { go(1) } label: {
                    Label("Next", systemImage: "chevron.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                .disabled(index >= document.pageCount - 1)
            }
            .font(.title3.weight(.semibold))
            .padding(.horizontal)

            thumbnails
        }
        .padding(.vertical)
        .background(Color(.systemGroupedBackground))
        .onAppear {
            startDate = Date()
            send()
        }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }

    private var slide: some View {
        let bounds = page?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 16, height: 9)
        return GeometryReader { outer in
        ZStack {
            if let page {
                Image(uiImage: DocumentLoader.image(of: page, width: zoom > 1.5 ? 2400 : 1200))
                    .resizable()
                    .scaledToFit()
            }
            GeometryReader { proxy in
                ZStack {
                    DrawingCanvas(
                        drawing: Binding(get: { drawings[index] ?? PKDrawing() }, set: { drawings[index] = $0; scheduleSend() }),
                        tool: tool,
                        color: UIColor(penColor)
                    )
                    .allowsHitTesting(tool == .pen || tool == .highlighter)
                    if tool == .laser {
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { value in laserPoint = value.location; scheduleSend() }
                                .onEnded { _ in laserPoint = nil; scheduleSend() })
                    }
                    if let laserPoint {
                        Circle()
                            .fill(.red)
                            .frame(width: 18, height: 18)
                            .shadow(color: .red, radius: 10)
                            .position(laserPoint)
                            .allowsHitTesting(false)
                    }
                }
                .onAppear { canvasSize = proxy.size }
                .onChange(of: proxy.size) { _, size in canvasSize = size }
            }
        }
        .frame(width: outer.size.width, height: outer.size.height)
        .scaleEffect(zoom, anchor: .topLeading)
        .offset(x: -zoomOrigin.x * outer.size.width * zoom, y: -zoomOrigin.y * outer.size.height * zoom)
        .overlay {
            if tool == .zoom {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(magnifier(size: outer.size))
                    .onTapGesture(count: 2) { location in toggleZoom(at: location, size: outer.size) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if zoom > 1.01 {
                Button {
                    withAnimation(.snappy) { zoom = 1; zoomOrigin = .zero }
                    send()
                } label: {
                    Text("\(String(format: "%.1f", zoom))× · 1×")
                        .font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .padding(8)
                .accessibilityLabel(Text("Reset zoom"))
            }
        }
        }
        .aspectRatio(bounds.width / max(bounds.height, 1), contentMode: .fit)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private var toolBar: some View {
        HStack(spacing: 10) {
            toolButton(.none, symbol: "hand.point.up.left", label: "Move")
            toolButton(.zoom, symbol: "plus.magnifyingglass", label: "Magnifier")
            toolButton(.pen, symbol: "pencil.tip", label: "Pen")
            toolButton(.highlighter, symbol: "highlighter", label: "Marker")
            toolButton(.laser, symbol: "light.beacon.max", label: "Laser")
            ColorPicker("Color", selection: $penColor, supportsOpacity: false).labelsHidden()
            Button {
                drawings[index] = PKDrawing()
                send()
                Feedback.tap()
            } label: {
                Image(systemName: "eraser").frame(width: 40, height: 40)
            }
            .accessibilityLabel(Text("Clear drawing"))
        }
        .padding(6)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
    }

    private func toolButton(_ value: Tool, symbol: String, label: LocalizedStringKey) -> some View {
        Button {
            tool = value
            Feedback.selection()
        } label: {
            Image(systemName: symbol)
                .frame(width: 40, height: 40)
                .background(tool == value ? Color.accentColor.opacity(0.18) : .clear, in: Circle())
        }
        .accessibilityLabel(Text(label))
    }

    private var thumbnails: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(0..<document.pageCount, id: \.self) { number in
                        Button {
                            index = number
                            send()
                        } label: {
                            Group {
                                if let page = document.page(at: number) {
                                    Image(uiImage: page.thumbnail(of: CGSize(width: 120, height: 90), for: .mediaBox))
                                        .resizable().scaledToFit()
                                }
                            }
                            .frame(height: 60)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(number == index ? Color.accentColor : .clear, lineWidth: 3))
                        }
                        .id(number)
                    }
                }
                .padding(.horizontal)
            }
            .frame(height: 64)
            .onChange(of: index) { _, value in withAnimation { proxy.scrollTo(value, anchor: .center) } }
        }
    }

    private func go(_ delta: Int) {
        let next = min(max(index + delta, 0), document.pageCount - 1)
        guard next != index else { return }
        index = next
        laserPoint = nil
        zoom = 1
        zoomOrigin = .zero
        Feedback.tap()
        send()
    }

    // MARK: Magnifier

    static let maxZoom: CGFloat = 5

    /// The part of the slide that is visible, in 0…1 units.
    static func visibleRect(zoom: CGFloat, origin: CGPoint) -> CGRect {
        let size = 1 / max(zoom, 1)
        let x = min(max(origin.x, 0), 1 - size)
        let y = min(max(origin.y, 0), 1 - size)
        return CGRect(x: x, y: y, width: size, height: size)
    }

    private func clampOrigin() {
        zoomOrigin = PresenterView.visibleRect(zoom: zoom, origin: zoomOrigin).origin
    }

    /// Pinch to zoom, drag to move around the zoomed slide.
    private func magnifier(size: CGSize) -> some Gesture {
        let pinch = MagnifyGesture()
            .onChanged { value in
                let start = gestureZoom ?? zoom
                if gestureZoom == nil { gestureZoom = zoom }
                let anchor = value.startAnchor
                let newZoom = min(max(start * value.magnification, 1), PresenterView.maxZoom)
                // Keep the point under the fingers in place.
                let focus = CGPoint(x: zoomOrigin.x + anchor.x / zoom, y: zoomOrigin.y + anchor.y / zoom)
                zoom = newZoom
                zoomOrigin = CGPoint(x: focus.x - anchor.x / newZoom, y: focus.y - anchor.y / newZoom)
                clampOrigin()
                scheduleSend()
            }
            .onEnded { _ in gestureZoom = nil; send() }
        let pan = DragGesture()
            .onChanged { value in
                let start = gestureOrigin ?? zoomOrigin
                if gestureOrigin == nil { gestureOrigin = zoomOrigin }
                zoomOrigin = CGPoint(x: start.x - value.translation.width / (size.width * zoom),
                                     y: start.y - value.translation.height / (size.height * zoom))
                clampOrigin()
                scheduleSend()
            }
            .onEnded { _ in gestureOrigin = nil; send() }
        return pinch.simultaneously(with: pan)
    }

    private func toggleZoom(at location: CGPoint, size: CGSize) {
        withAnimation(.snappy) {
            if zoom > 1.01 {
                zoom = 1
                zoomOrigin = .zero
            } else {
                zoom = 2.5
                let point = CGPoint(x: location.x / max(size.width, 1), y: location.y / max(size.height, 1))
                zoomOrigin = CGPoint(x: point.x - 0.5 / zoom, y: point.y - 0.5 / zoom)
                clampOrigin()
            }
        }
        Feedback.tap()
        send()
    }

    private func scheduleSend() {
        sendTask?.cancel()
        sendTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            send()
        }
    }

    private func send() {
        guard cast.isConnected else {
            if !showDevices && cast.connection == .disconnected { showDevices = true }
            return
        }
        guard let page else { return }
        let base = DocumentLoader.image(of: page, width: min(1920 * max(zoom, 1), 4096))
        var composed = PresenterView.compose(base: base, drawing: drawings[index], laser: laserPoint, canvasSize: canvasSize)
        if zoom > 1.01 {
            composed = PresenterView.crop(composed, to: PresenterView.visibleRect(zoom: zoom, origin: zoomOrigin))
        }
        guard let jpeg = composed.jpegData(compressionQuality: 0.85) else { return }
        let file = MediaPreparer.tempDirectory.appendingPathComponent("slide-\(UUID().uuidString.prefix(8)).jpg")
        try? jpeg.write(to: file)
        guard let url = MediaServer.shared.publish(file: file, contentType: "image/jpeg") else { return }
        let name = "\(title) · \(index + 1)/\(document.pageCount)"
        Task { await cast.cast(CastMedia(url: url, contentType: "image/jpeg", title: name), as: .document(title)) }
    }

    /// Cuts out the zoomed part and scales it to the TV size.
    static func crop(_ image: UIImage, to unit: CGRect) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let pixel = CGRect(x: unit.minX * CGFloat(cg.width), y: unit.minY * CGFloat(cg.height),
                           width: unit.width * CGFloat(cg.width), height: unit.height * CGFloat(cg.height)).integral
        guard let part = cg.cropping(to: pixel) else { return image }
        let width: CGFloat = 1920
        let height = width * pixel.height / max(pixel.width, 1)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { _ in
            UIImage(cgImage: part).draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    static func compose(base: UIImage, drawing: PKDrawing?, laser: CGPoint?, canvasSize: CGSize) -> UIImage {
        guard canvasSize.width > 0, drawing?.strokes.isEmpty == false || laser != nil else { return base }
        let scale = base.size.width / canvasSize.width
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: base.size, format: format).image { context in
            base.draw(at: .zero)
            if let drawing, !drawing.strokes.isEmpty {
                let image = drawing.image(from: CGRect(origin: .zero, size: canvasSize), scale: scale)
                image.draw(in: CGRect(origin: .zero, size: base.size))
            }
            if let laser {
                let point = CGPoint(x: laser.x * scale, y: laser.y * scale)
                let radius = 14 * scale / 2
                context.cgContext.setShadow(offset: .zero, blur: radius * 2, color: UIColor.red.cgColor)
                context.cgContext.setFillColor(UIColor.red.cgColor)
                context.cgContext.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            }
        }
    }
}

/// PencilKit canvas for drawing on slides with a finger or Apple Pencil.
struct DrawingCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let tool: PresenterView.Tool
    let color: UIColor

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.delegate = context.coordinator
        canvas.drawing = drawing
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        if canvas.drawing != drawing {
            context.coordinator.isUpdating = true
            canvas.drawing = drawing
            context.coordinator.isUpdating = false
        }
        switch tool {
        case .highlighter: canvas.tool = PKInkingTool(.marker, color: color.withAlphaComponent(0.5), width: 24)
        default: canvas.tool = PKInkingTool(.pen, color: color, width: 5)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: DrawingCanvas
        var isUpdating = false
        init(_ parent: DrawingCanvas) { self.parent = parent }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isUpdating else { return }
            parent.drawing = canvasView.drawing
        }
    }
}
