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
    @ObservationIgnored private weak var castManager: CastManager?

    func start(cast: CastManager, interval: Int) {
        guard !isRunning else { return }
        MediaServer.shared.startIfNeeded()
        guard let base = MediaServer.shared.baseURL() else { return }
        pageURL = base.appendingPathComponent("party")
        isRunning = true
        castManager = cast
        cast.keepsAppAwake = true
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
        castManager?.keepsAppAwake = false
    }

    func show(_ photo: GuestPhoto, cast: CastManager) async {
        guard let url = MediaServer.shared.publish(file: photo.file, contentType: "image/jpeg") else { return }
        let title = String(localized: "From \(photo.sender)")
        await cast.cast(CastMedia(url: url, contentType: "image/jpeg", title: title), as: .photo(title))
    }

    private func received(_ data: Data, sender: String) {
        guard let jpeg = MediaPreparer.jpeg(from: data, maxSize: 1920) else {
            DiagnosticsLog.shared.add("party: could not read photo (\(data.count) bytes)")
            return
        }
        DiagnosticsLog.shared.add("party: photo received")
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
        func js(_ text: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
            return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
        }
        let sent = js(String(localized: "Sent! They will appear on the TV."))
        let failed = js(String(localized: "Could not send. Make sure you are on the same Wi-Fi as the TV and try again."))
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title>
        <style>
        body{font-family:-apple-system,system-ui,sans-serif;margin:0;padding:32px 20px;background:#f2f2f7;color:#111;text-align:center}
        @media (prefers-color-scheme:dark){body{background:#000;color:#fff}input{background:#1c1c1e;color:#fff}}
        h1{font-size:28px;margin:12px 0 24px}.icon{font-size:56px}
        input[type=text]{width:100%;max-width:340px;box-sizing:border-box;font-size:17px;padding:14px;border-radius:12px;border:1px solid #ccc;margin-bottom:16px}
        label.btn{display:inline-block;background:#007aff;color:#fff;font-size:18px;font-weight:600;padding:16px 28px;border-radius:14px}
        label.btn.busy{opacity:.5;pointer-events:none}
        #s{margin-top:24px;font-size:19px;font-weight:600;min-height:24px}
        #p{display:flex;flex-wrap:wrap;gap:6px;justify-content:center;margin-top:16px}#p img{width:72px;height:72px;object-fit:cover;border-radius:10px}
        </style></head><body>
        <div class="icon">📺</div><h1>\(title)</h1>
        <input id="n" type="text" placeholder="\(namePlaceholder)" maxlength="30"><br>
        <label class="btn" id="b">\(button)<input id="f" type="file" accept="image/*" multiple hidden></label>
        <div id="s"></div><div id="p"></div>
        <script>
        const f=document.getElementById('f'),s=document.getElementById('s'),n=document.getElementById('n'),b=document.getElementById('b'),p=document.getElementById('p');
        n.value=localStorage.getItem('n')||'';
        async function shrink(file){
          try{const img=await createImageBitmap(file);const k=Math.min(1,1920/Math.max(img.width,img.height));
            const c=document.createElement('canvas');c.width=Math.round(img.width*k);c.height=Math.round(img.height*k);
            c.getContext('2d').drawImage(img,0,0,c.width,c.height);
            const blob=await new Promise(r=>c.toBlob(r,'image/jpeg',0.85));if(blob)return blob;}catch(e){}
          return file;}
        async function send(blob){
          for(let attempt=0;attempt<2;attempt++){
            try{const ctl=new AbortController();const t=setTimeout(()=>ctl.abort(),30000);
              const r=await fetch('/party/upload?name='+encodeURIComponent(n.value),{method:'POST',headers:{'Content-Type':blob.type||'application/octet-stream'},body:blob,signal:ctl.signal});
              clearTimeout(t);if(r.ok)return true;}catch(e){}
          }
          return false;}
        f.onchange=async()=>{localStorage.setItem('n',n.value);const files=[...f.files];if(!files.length)return;
          b.classList.add('busy');let ok=0;
          for(let i=0;i<files.length;i++){s.textContent='⏳ '+(i+1)+' / '+files.length;
            const blob=await shrink(files[i]);
            if(await send(blob)){ok++;const img=document.createElement('img');img.src=URL.createObjectURL(blob);p.prepend(img);}}
          b.classList.remove('busy');f.value='';
          s.textContent=ok>0?('✅ '+\(sent)+(ok<files.length?(' ('+ok+'/'+files.length+')'):'')):('⚠️ '+\(failed));};
        </script></body></html>
        """
    }()
}
