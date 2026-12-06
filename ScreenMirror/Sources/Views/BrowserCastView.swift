import SwiftUI
import WebKit

/// A small web browser that finds videos on pages and sends them to the TV.
struct BrowserCastView: View {
    @Environment(CastManager.self) private var cast
    @State private var model = BrowserModel()
    @State private var address = ""
    @State private var showVideos = false
    @State private var showDevices = false
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: model.isLoading ? "hourglass" : "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search or enter website", text: $address)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit { model.open(address) }
                if !address.isEmpty && addressFocused {
                    Button { address = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                }
            }
            .padding(10)
            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal)
            .padding(.vertical, 8)

            if model.isLoading {
                ProgressView(value: model.progress).progressViewStyle(.linear)
            }

            WebView(model: model)
                .overlay {
                    if model.currentURL == nil {
                        ContentUnavailableView {
                            Label("Videos from websites", systemImage: "safari")
                        } description: {
                            Text("Open a website with a video and press play. When the video is found, tap “Play on TV”. Videos protected by the website (for example Netflix or YouTube) cannot be sent.")
                        }
                        .background(Color(.systemBackground))
                    }
                }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 18) {
                Button { model.webView?.goBack() } label: { Image(systemName: "chevron.left") }.disabled(!model.canGoBack)
                Button { model.webView?.goForward() } label: { Image(systemName: "chevron.right") }.disabled(!model.canGoForward)
                Button { model.webView?.reload() } label: { Image(systemName: "arrow.clockwise") }
                Spacer()
                Button {
                    guard cast.isConnected else { showDevices = true; return }
                    showVideos = true
                } label: {
                    Label(model.videos.isEmpty ? String(localized: "No video yet") : String(localized: "Play on TV"), systemImage: "tv")
                        .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.videos.isEmpty)
                .symbolEffect(.bounce, value: model.videos.count)
            }
            .font(.title3)
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .navigationTitle("Browser")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.currentURL) { _, url in
            if !addressFocused { address = url?.host() ?? "" }
        }
        .confirmationDialog("Videos on this page", isPresented: $showVideos, titleVisibility: .visible) {
            ForEach(model.videos.prefix(8), id: \.self) { url in
                Button(BrowserModel.label(for: url)) {
                    Task { await castVideo(url) }
                }
            }
        }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
    }

    private func castVideo(_ url: URL) async {
        let isHLS = url.absoluteString.lowercased().contains(".m3u8")
        let title = model.title.isEmpty ? (url.host() ?? String(localized: "Video")) : model.title
        let media = CastMedia(url: url, contentType: isHLS ? "application/x-mpegURL" : "video/mp4", title: title)
        if await cast.cast(media, as: .web(title)) {
            _ = try? await model.webView?.evaluateJavaScript("document.querySelectorAll('video').forEach(v=>v.pause())")
            AppAnalytics.log("web_video_cast")
        }
    }
}

@MainActor
@Observable
final class BrowserModel: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var videos: [URL] = []
    var isLoading = false
    var progress = 0.0
    var canGoBack = false
    var canGoForward = false
    var currentURL: URL?
    var title = ""
    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    static let detectorScript = """
    (function(){
      const seen=new Set();
      function report(u){try{if(!u)return;u=new URL(u,location.href).href;if(u.startsWith('blob:')||u.startsWith('data:')||seen.has(u))return;
        if(/\\.(m3u8|mp4|m4v|mov|webm)(\\?|#|$)/i.test(u)||arguments[1]){seen.add(u);window.webkit.messageHandlers.video.postMessage(u);}}catch(e){}}
      function scan(){document.querySelectorAll('video,video source').forEach(v=>{report(v.currentSrc||v.src,true);});}
      document.addEventListener('play',e=>{if(e.target&&e.target.tagName==='VIDEO')report(e.target.currentSrc||e.target.src,true);},true);
      const of=window.fetch;window.fetch=function(i,o){try{report(typeof i==='string'?i:i.url);}catch(e){};return of.apply(this,arguments);};
      const oo=XMLHttpRequest.prototype.open;XMLHttpRequest.prototype.open=function(m,u){report(u);return oo.apply(this,arguments);};
      setInterval(scan,1500);
    })();
    """

    func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addUserScript(WKUserScript(source: BrowserModel.detectorScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.add(WeakScriptHandler(self), name: "video")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        observations = [
            webView.observe(\.estimatedProgress) { [weak self] view, _ in Task { @MainActor in self?.progress = view.estimatedProgress } },
            webView.observe(\.isLoading) { [weak self] view, _ in Task { @MainActor in self?.isLoading = view.isLoading } },
            webView.observe(\.url) { [weak self] view, _ in Task { @MainActor in self?.currentURL = view.url } },
            webView.observe(\.title) { [weak self] view, _ in Task { @MainActor in self?.title = view.title ?? "" } },
            webView.observe(\.canGoBack) { [weak self] view, _ in Task { @MainActor in self?.canGoBack = view.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] view, _ in Task { @MainActor in self?.canGoForward = view.canGoForward } }
        ]
        self.webView = webView
        return webView
    }

    func open(_ text: String) {
        guard let url = BrowserModel.url(from: text) else { return }
        videos.removeAll()
        webView?.load(URLRequest(url: url))
    }

    static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("."), !trimmed.contains(" ") {
            return URL(string: trimmed.hasPrefix("http") ? trimmed : "https://" + trimmed)
        }
        var components = URLComponents(string: "https://duckduckgo.com/")
        components?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        return components?.url
    }

    static func label(for url: URL) -> String {
        let name = url.lastPathComponent
        return name.isEmpty ? (url.host() ?? url.absoluteString) : String(name.prefix(40))
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        videos.removeAll()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { return }
        if !videos.contains(url) {
            // Prefer playlists and real video files over other matches.
            videos.insert(url, at: url.absoluteString.contains(".m3u8") ? 0 : videos.count)
            Feedback.selection()
        }
    }
}

/// Avoids a retain cycle between WKUserContentController and the model.
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

struct WebView: UIViewRepresentable {
    let model: BrowserModel
    func makeUIView(context: Context) -> WKWebView { model.makeWebView() }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
