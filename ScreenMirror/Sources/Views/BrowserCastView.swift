import SwiftUI
import WebKit

/// A small web browser that finds videos on pages and sends them to the TV.
struct BrowserCastView: View {
    @Environment(CastManager.self) private var cast
    @Environment(AppSettings.self) private var settings
    @State private var model = BrowserModel()
    @State private var address = ""
    @State private var showVideos = false
    @State private var showDevices = false
    @State private var showLibrary = false
    /// The video on the TV, to send again at the new quality.
    @State private var castedVideo: BrowserModel.WebVideo?
    @FocusState private var addressFocused: Bool
    private var library: BrowserLibrary { .shared }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: model.isLoading ? "hourglass" : "magnifyingglass").foregroundStyle(.secondary)
                TextField("Type a site name or paste a link", text: $address)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit { model.open(address) }
                if !address.isEmpty && addressFocused {
                    Button { address = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                } else if let url = model.currentURL {
                    Button {
                        library.toggleBookmark(url: url, title: model.title)
                        Feedback.selection()
                    } label: {
                        Image(systemName: library.isBookmarked(url) ? "star.fill" : "star")
                            .foregroundStyle(library.isBookmarked(url) ? .yellow : .secondary)
                    }
                    .accessibilityLabel(Text(library.isBookmarked(url) ? LocalizedStringKey("Remove from Bookmarks") : LocalizedStringKey("Add to Bookmarks")))
                    .accessibilityIdentifier("button.bookmark")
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
                        BrowserStartPage(library: library) { site in
                            address = site.host
                            model.open(site.url.absoluteString)
                        }
                    }
                }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if case .web = cast.activity {
                    // Pause, rewind and volume for the video on the TV.
                    NowPlayingCard()
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                HStack(spacing: 18) {
                    Button { model.webView?.goBack() } label: { Image(systemName: "chevron.left") }.disabled(!model.canGoBack)
                    Button { model.webView?.goForward() } label: { Image(systemName: "chevron.right") }.disabled(!model.canGoForward)
                    Button { model.webView?.reload() } label: { Image(systemName: "arrow.clockwise") }
                    Button { showLibrary = true } label: { Image(systemName: "book") }
                        .accessibilityLabel(Text("Bookmarks and History"))
                        .accessibilityIdentifier("button.browserLibrary")
                    Menu {
                        Picker("Quality", selection: Binding(get: { settings.webVideoMaxHeight }, set: { settings.webVideoMaxHeight = $0 })) {
                            ForEach(AppSettings.webVideoHeights, id: \.self) { height in
                                if height == 0 { Text("Automatic").tag(0) } else { Text(verbatim: "\(height)p").tag(height) }
                            }
                        }
                    } label: {
                        Image(systemName: "dial.medium")
                    }
                    .accessibilityLabel(Text("Quality"))
                    .accessibilityIdentifier("button.webQuality")
                    Spacer()
                    Button {
                        guard cast.isConnected else { showDevices = true; return }
                        // One clear main video: send it right away. Otherwise let the person choose.
                        if let best = model.mainVideo {
                            Task { await castVideo(best) }
                        } else {
                            showVideos = true
                        }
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
            .animation(.default, value: cast.activity)
        }
        .navigationTitle("Browser")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: settings.webVideoMaxHeight) { _, _ in
            // Quality changed while a playlist is on the TV: send it again from the same moment.
            guard case .web = cast.activity, let video = castedVideo, video.isHLS else { return }
            let position = cast.playback.duration > 0 ? cast.playback.currentTime : 0
            Task { await castVideo(video, from: position) }
        }
        .onChange(of: model.currentURL) { _, url in
            if !addressFocused { address = url?.host() ?? "" }
        }
        .confirmationDialog("Videos on this page", isPresented: $showVideos, titleVisibility: .visible) {
            ForEach(model.videos.prefix(8)) { video in
                Button(BrowserModel.label(for: video)) {
                    Task { await castVideo(video) }
                }
            }
        }
        .sheet(isPresented: $showDevices) { DevicePickerView() }
        .sheet(isPresented: $showLibrary) {
            BrowserLibraryView(library: library) { site in
                showLibrary = false
                address = site.host
                model.open(site.url.absoluteString)
            }
        }
    }

    private func castVideo(_ video: BrowserModel.WebVideo, from position: Double = 0) async {
        let url = video.url
        let isHLS = video.isHLS
        let title = model.title.isEmpty ? (url.host() ?? String(localized: "Video")) : model.title
        var target = url
        if isHLS, let base = MediaServer.shared.baseURL() {
            // Playlists go through the iPhone with the page's cookies; many sites need that.
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            let agent = try? await model.webView?.evaluateJavaScript("navigator.userAgent") as? String
            WebVideoProxy.shared.prepare(cookies: cookies, referer: video.referer, userAgent: agent, maxHeight: settings.webVideoMaxHeight)
            target = WebVideoProxy.shared.proxiedURL(for: url, base: base)
        }
        DiagnosticsLog.shared.add("web: cast \(isHLS ? "hls" : "file") duration=\(Int(video.duration))")
        var media = CastMedia(url: target, contentType: isHLS ? "application/x-mpegURL" : "video/mp4", title: title)
        media.startTime = position
        if await cast.cast(media, as: .web(title)) {
            castedVideo = video
            _ = try? await model.webView?.evaluateJavaScript("document.querySelectorAll('video').forEach(v=>v.pause());0")
            AppAnalytics.log("web_video_cast")
        }
    }
}

@MainActor
@Observable
final class BrowserModel: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    struct WebVideo: Identifiable, Equatable {
        let url: URL
        var duration: Double
        var referer: String?
        var id: String { url.absoluteString }
        var isHLS: Bool { url.absoluteString.lowercased().contains("m3u8") }
    }

    /// Found videos, the most likely main video first.
    var videos: [WebVideo] = []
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
      if(window.__smv)return;window.__smv=1;
      const seen=new Set();
      function post(u,d){try{if(!u)return;u=new URL(u,location.href).href;if(u.startsWith('blob:')||u.startsWith('data:'))return;
        d=(d&&isFinite(d))?d:0;const k=u+'|'+Math.round(d);if(seen.has(k))return;seen.add(k);
        window.webkit.messageHandlers.video.postMessage({u:u,d:d,r:location.href});}catch(e){}}
      function isMedia(u){return /\\.(m3u8|mp4|m4v|mov|webm)(\\?|#|$)/i.test(u)||/mpegurl/i.test(u);}
      function seenRequest(u){try{if(!u)return;u=String(u);if(!isMedia(u))return;
        if(/m3u8|mpegurl/i.test(u)){if(!window.__smvHls)window.__smvHls=u;}post(u,0);}catch(e){}}
      function scan(){let blob=0;document.querySelectorAll('video').forEach(v=>{const d=isFinite(v.duration)?v.duration:0;const s=v.currentSrc||v.src;
        if(s&&!s.startsWith('blob:'))post(s,d);v.querySelectorAll('source').forEach(x=>post(x.src,d));
        if(s&&s.startsWith('blob:'))blob=Math.max(blob,d);});
        if(blob>0&&window.__smvHls)post(window.__smvHls,blob);}
      document.addEventListener('play',function(){setTimeout(scan,300);setTimeout(scan,3000);},true);
      document.addEventListener('loadedmetadata',function(){setTimeout(scan,100);},true);
      const of=window.fetch;window.fetch=function(i,o){try{seenRequest(typeof i==='string'?i:(i&&i.url));}catch(e){};return of.apply(this,arguments);};
      const oo=XMLHttpRequest.prototype.open;XMLHttpRequest.prototype.open=function(m,u){seenRequest(u);return oo.apply(this,arguments);};
      setInterval(scan,2000);
    })();
    """

    /// Addresses that belong to advertising, not to the video itself.
    static let adMarkers = ["doubleclick", "googlesyndication", "googleads", "imasdk", "adservice", "/ads/", "/ad/", "vast", "vpaid",
                            "adfox", "adriver", "moatads", "2mdn.net", "adnxs", "advert", "preroll", "midroll", "banner", "/promo"]

    static func isAd(_ url: URL) -> Bool {
        let text = url.absoluteString.lowercased()
        return adMarkers.contains { text.contains($0) }
    }

    /// Orders videos: long ones first, playlists before files of the same length.
    static func ranked(_ videos: [WebVideo]) -> [WebVideo] {
        videos.sorted { a, b in
            if Int(a.duration) != Int(b.duration) { return a.duration > b.duration }
            return a.isHLS && !b.isHLS
        }
    }

    /// The video to send when it is clear which one the person wants.
    var mainVideo: WebVideo? {
        guard let first = videos.first else { return nil }
        if videos.count == 1 { return first }
        // A long video (a film or an episode) next to short ones (ads, previews).
        if first.duration >= 300, videos.dropFirst().allSatisfy({ $0.duration < first.duration / 2 }) { return first }
        return nil
    }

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
        // A pasted message can contain a link among other words: use the link.
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
           let match = detector.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            // "site.com" typed without http: use the secure address.
            if !trimmed.lowercased().contains("http"), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                components.scheme = "https"
                return components.url ?? url
            }
            return url
        }
        if trimmed.contains("."), !trimmed.contains(" ") {
            return URL(string: trimmed.hasPrefix("http") ? trimmed : "https://" + trimmed)
        }
        var components = URLComponents(string: "https://duckduckgo.com/")
        components?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        return components?.url
    }

    static func label(for video: WebVideo) -> String {
        let host = video.url.host() ?? ""
        let kind = video.isHLS ? "HLS" : (video.url.pathExtension.uppercased().isEmpty ? "Video" : video.url.pathExtension.uppercased())
        if video.duration > 0 { return "▶︎ \(video.duration.timeText) · \(kind) · \(host)" }
        return "\(kind) · \(host)"
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        videos.removeAll()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url {
            BrowserLibrary.shared.addToHistory(url: url, title: webView.title ?? "")
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let text = body["u"] as? String,
              let url = URL(string: text), url.scheme?.hasPrefix("http") == true, !Self.isAd(url) else { return }
        let duration = body["d"] as? Double ?? 0
        let referer = body["r"] as? String
        let hadVideos = !videos.isEmpty
        if let index = videos.firstIndex(where: { $0.url == url }) {
            guard duration > videos[index].duration else { return }
            videos[index].duration = duration
            if referer != nil { videos[index].referer = referer }
        } else {
            videos.append(WebVideo(url: url, duration: duration, referer: referer))
        }
        videos = Self.ranked(videos)
        if !hadVideos { Feedback.selection() }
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

/// Shown before a page is opened: saved sites and recent sites.
struct BrowserStartPage: View {
    let library: BrowserLibrary
    let open: (BrowserLibrary.Site) -> Void

    private let columns = [GridItem(.adaptive(minimum: 76), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !library.bookmarks.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Bookmarks").font(.title3.bold())
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(library.bookmarks) { site in
                                Button { open(site) } label: { SiteTile(site: site) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                if !library.history.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recently Opened").font(.title3.bold())
                        ForEach(library.history.prefix(8)) { site in
                            Button { open(site) } label: { SiteRow(site: site) }
                                .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Label("Videos from websites", systemImage: "safari").font(.headline)
                    Text("Type the site name or paste a link to the page with the video at the top and tap Go. Start the video on the page. When the TV button turns blue, tap “Play on TV”. Videos protected by the website (for example Netflix or YouTube) cannot be sent.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Tap the star to save a site. Saved and recent sites appear here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .background(Color(.systemBackground))
    }
}

/// A round letter icon with the site name under it.
struct SiteTile: View {
    let site: BrowserLibrary.Site

    var body: some View {
        VStack(spacing: 6) {
            SiteIcon(site: site, size: 56)
            Text(site.host.isEmpty ? site.displayTitle : site.host)
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct SiteRow: View {
    let site: BrowserLibrary.Site

    var body: some View {
        HStack(spacing: 12) {
            SiteIcon(site: site, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(site.displayTitle).lineLimit(1).foregroundStyle(.primary)
                Text(site.host).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

struct SiteIcon: View {
    let site: BrowserLibrary.Site
    let size: CGFloat

    private var color: Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .green, .indigo, .red]
        let sum = site.host.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[sum % palette.count]
    }

    var body: some View {
        Text(String(site.host.first ?? "•").uppercased())
            .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

/// Bookmarks and history in one sheet with two tabs.
struct BrowserLibraryView: View {
    let library: BrowserLibrary
    let open: (BrowserLibrary.Site) -> Void
    @State private var tab = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if tab == 0 {
                    if library.bookmarks.isEmpty {
                        Text("No bookmarks yet. Tap the star next to the address to save a site.").foregroundStyle(.secondary)
                    }
                    ForEach(library.bookmarks) { site in
                        Button { open(site) } label: { SiteRow(site: site) }.buttonStyle(.plain)
                    }
                    .onDelete { library.removeBookmarks(at: $0) }
                } else {
                    if library.history.isEmpty {
                        Text("Sites you open will appear here.").foregroundStyle(.secondary)
                    }
                    ForEach(library.history) { site in
                        Button { open(site) } label: { SiteRow(site: site) }.buttonStyle(.plain)
                    }
                    .onDelete { library.removeHistory(at: $0) }
                }
            }
            .safeAreaInset(edge: .top) {
                Picker("Show", selection: $tab) {
                    Text("Bookmarks").tag(0)
                    Text("History").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
            }
            .navigationTitle(tab == 0 ? String(localized: "Bookmarks") : String(localized: "History"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if tab == 1 && !library.history.isEmpty {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("Clear") { library.clearHistory() }
                    }
                }
            }
        }
    }
}
