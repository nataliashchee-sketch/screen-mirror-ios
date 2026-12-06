import CoreImage.CIFilterBuiltins
import Foundation
import Observation
import UIKit

/// Party mode: guests scan a QR code, open a web page and send photos to the TV.
@MainActor
@Observable
final class PartySession {
    struct GuestPhoto: Identifiable {
        let id = UUID()
        let file: URL
        let thumbnail: UIImage?
        let sender: String
    }

    private(set) var isRunning = false
    private(set) var photos: [GuestPhoto] = []
    private(set) var pageURL: URL?
    var autoShow = true
    private var queue: [GuestPhoto] = []
    private var showTask: Task<Void, Never>?

    func start(cast: CastManager, interval: Int) {
        guard !isRunning else { return }
        MediaServer.shared.startIfNeeded()
        guard let base = MediaServer.shared.baseURL() else { return }
        pageURL = base.appendingPathComponent("party")
        isRunning = true
        MediaServer.shared.uploadHandler = { [weak self] request in
            PartySession.handle(request) { data, sender in
                Task { @MainActor in self?.received(data, sender: sender) }
            }
        }
        showTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.autoShow, !self.queue.isEmpty, cast.isConnected {
                    let next = self.queue.removeFirst()
                    if let url = MediaServer.shared.publish(file: next.file, contentType: "image/jpeg") {
                        let title = String(localized: "From \(next.sender)")
                        await cast.cast(CastMedia(url: url, contentType: "image/jpeg", title: title), as: .photo(title))
                    }
                    try? await Task.sleep(for: .seconds(max(interval, 3)))
                } else {
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        AppAnalytics.log("party_started")
    }

    func stop() {
        showTask?.cancel()
        MediaServer.shared.uploadHandler = nil
        isRunning = false
    }

    func show(_ photo: GuestPhoto, cast: CastManager) async {
        guard let url = MediaServer.shared.publish(file: photo.file, contentType: "image/jpeg") else { return }
        let title = String(localized: "From \(photo.sender)")
        await cast.cast(CastMedia(url: url, contentType: "image/jpeg", title: title), as: .photo(title))
    }

    private func received(_ data: Data, sender: String) {
        guard let jpeg = MediaPreparer.jpeg(from: data, maxSize: 1920) else { return }
        let file = MediaPreparer.tempDirectory.appendingPathComponent("party-\(UUID().uuidString.prefix(8)).jpg")
        try? jpeg.write(to: file)
        let item = GuestPhoto(file: file, thumbnail: MediaPreparer.thumbnail(from: jpeg, size: 300), sender: sender.isEmpty ? String(localized: "Guest") : sender)
        photos.insert(item, at: 0)
        queue.append(item)
        Feedback.success()
    }

    nonisolated static func handle(_ request: HTTPServer.Request, onPhoto: (Data, String) -> Void) -> HTTPServer.Response {
        if request.method == "POST", request.path.hasPrefix("/party/upload") {
            guard !request.body.isEmpty else { return .text("empty", status: 400) }
            let sender = String((request.query["name"] ?? "").prefix(30))
            onPhoto(request.body, sender)
            return .text("ok")
        }
        return .text(page, contentType: "text/html; charset=utf-8")
    }

    func qrImage(scale: CGFloat = 10) -> UIImage? {
        guard let pageURL else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(pageURL.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    nonisolated static let page: String = {
        let title = String(localized: "Send photos to the TV")
        let namePlaceholder = String(localized: "Your name")
        let button = String(localized: "Choose photos")
        let sent = String(localized: "Sent! They will appear on the TV.")
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title>
        <style>
        body{font-family:-apple-system,system-ui,sans-serif;margin:0;padding:32px 20px;background:#f2f2f7;color:#111;text-align:center}
        @media (prefers-color-scheme:dark){body{background:#000;color:#fff}input{background:#1c1c1e;color:#fff}}
        h1{font-size:28px;margin:12px 0 24px}.icon{font-size:56px}
        input[type=text]{width:100%;max-width:340px;box-sizing:border-box;font-size:17px;padding:14px;border-radius:12px;border:1px solid #ccc;margin-bottom:16px}
        label.btn{display:inline-block;background:#007aff;color:#fff;font-size:18px;font-weight:600;padding:16px 28px;border-radius:14px}
        #s{margin-top:20px;font-size:17px;min-height:24px}
        </style></head><body>
        <div class="icon">📺</div><h1>\(title)</h1>
        <input id="n" type="text" placeholder="\(namePlaceholder)" maxlength="30"><br>
        <label class="btn">\(button)<input id="f" type="file" accept="image/*" multiple hidden></label>
        <div id="s"></div>
        <script>
        const f=document.getElementById('f'),s=document.getElementById('s'),n=document.getElementById('n');
        n.value=localStorage.getItem('n')||'';
        async function shrink(file){const img=await createImageBitmap(file);const k=Math.min(1,1920/Math.max(img.width,img.height));
        const c=document.createElement('canvas');c.width=img.width*k;c.height=img.height*k;c.getContext('2d').drawImage(img,0,0,c.width,c.height);
        return await new Promise(r=>c.toBlob(r,'image/jpeg',0.85));}
        f.onchange=async()=>{localStorage.setItem('n',n.value);let i=0;
        for(const file of f.files){i++;s.textContent=i+' / '+f.files.length+' …';
        try{const b=await shrink(file);await fetch('/party/upload?name='+encodeURIComponent(n.value),{method:'POST',headers:{'Content-Type':'image/jpeg'},body:b});}catch(e){}}
        s.textContent='✅ \(sent)';f.value='';};
        </script></body></html>
        """
    }()
}
