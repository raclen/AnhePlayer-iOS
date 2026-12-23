import SwiftUI
import WebKit

struct NeteaseOfficialLoginPane: View {
    @EnvironmentObject private var account: NeteaseAccount
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var session = NeteaseOfficialLoginSession()
    let authorized: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            NeteaseLoginWebView(webView: session.webView)
                .privacySensitive().frame(minHeight: 160, maxHeight: .infinity)
            VStack(spacing: 10) {
                if let problem = session.problem {
                    AnheItemInfo(tone: .warning, text: problem)
                } else {
                    Text("请在网易云网页中手动登录，再验证本人账号。")
                        .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                Button {
                    session.verify(account: account, authorized: authorized)
                } label: {
                    Group {
                        if session.verifying {
                            HStack(spacing: 8) {
                                ProgressView().tint(AnheTheme.onAccent)
                                Text("正在验证账号…")
                            }
                        } else {
                            Text("我已登录，验证账号")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AnheButtonStyle(kind: .primary))
                .disabled(!session.canVerify || session.verifying || scenePhase != .active)
                Button("重新加载官方网页") { session.open() }
                    .buttonStyle(AnheButtonStyle(kind: .subtle, compact: true))
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(AnheTheme.panel)
            .overlay(alignment: .top) {
                Rectangle().fill(AnheTheme.stroke).frame(height: 0.5)
            }
        }
        .onAppear { session.open() }
        .onDisappear { session.close() }
        .onChange(of: scenePhase) { phase in if phase != .active { session.cancelVerification() } }
    }
}

private struct NeteaseLoginWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor private final class NeteaseOfficialLoginSession: NSObject, ObservableObject, WKNavigationDelegate {
    private static let entry = URL(string: "https://music.163.com/m/login")!
    private static let musicHosts: Set<String> = ["music.163.com", "y.music.163.com"]
    private static let navigationHosts = musicHosts.union(["st.music.163.com", "reg.163.com", "passport.163.com", "dl.reg.163.com"])
    private static let cookieDomains = musicHosts.union(["163.com"])
    private static let verificationPath = "/weapi/w/nuser/account/get"
    let webView: WKWebView
    @Published private(set) var canVerify = false
    @Published private(set) var verifying = false
    @Published private(set) var problem: String?
    private var active = false
    private var attempt = UUID()
    private var verification: Task<Void, Never>?
    private weak var verifyingAccount: NeteaseAccount?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
    }

    func open() {
        cancelVerification(); canVerify = false; problem = nil; active = true
        webView.load(URLRequest(url: Self.entry, timeoutInterval: 15))
    }

    func close() {
        active = false; canVerify = false; cancelVerification(); webView.stopLoading()
    }

    func cancelVerification() {
        attempt = UUID(); verification?.cancel(); verification = nil
        verifyingAccount?.cancelLogin(); verifyingAccount = nil
        verifying = false
    }

    func verify(account: NeteaseAccount, authorized: @escaping () -> Void) {
        guard active, canVerify, !verifying else { return }
        let stamp = UUID(); attempt = stamp; verifyingAccount = account; verifying = true; problem = nil
        verification = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.attempt == stamp { self.verification = nil; self.verifying = false; self.verifyingAccount = nil }
            }
            do {
                guard let candidate = await self.candidate(), self.isCurrent(stamp) else {
                    if self.isCurrent(stamp) { self.problem = "尚未读到已登录的网易云会话，请完成网页登录后再验证。" }
                    return
                }
                try await account.login(candidate, isCurrent: { [weak self] in
                    guard let self, self.isCurrent(stamp) else { return false }
                    let candidateNow = await self.candidate()
                    return self.isCurrent(stamp) && candidateNow == candidate
                })
                guard self.isCurrent(stamp) else { return }
                authorized()
            } catch {
                if self.isCurrent(stamp) { self.problem = "未能确认当前网页账号。可再次验证，或使用扫码授权。" }
            }
        }
    }

    private func isCurrent(_ stamp: UUID) -> Bool {
        active && canVerify && stamp == attempt && !Task.isCancelled
    }

    private func candidate() async -> NeteaseCredential? {
        guard let visibleHost = Self.host(webView.url), Self.musicHosts.contains(visibleHost) else { return nil }
        let host = "music.163.com"
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { callback in
            store.getAllCookies { callback.resume(returning: $0) }
        }
        // 仅取本次官方 WebView 里对网易云账号验证地址适用的音乐会话，不读取联合登录方的凭据。
        let eligible = cookies.filter { cookie in
            let domain = cookie.domain.lowercased(), base = String(domain.drop(while: { $0 == "." }))
            let path = cookie.path.isEmpty ? "/" : cookie.path
            return Self.cookieDomains.contains(base) && (host == base || (domain.hasPrefix(".") && host.hasSuffix("." + base)))
                && (cookie.expiresDate.map { $0 > Date() } ?? true)
                && (Self.verificationPath == path || Self.verificationPath.hasPrefix(path.hasSuffix("/") ? path : path + "/"))
        }
        var fields: [String] = []
        for name in ["MUSIC_U", "__csrf"] {
            let matching = eligible.filter { $0.name == name }.sorted { $0.path.count > $1.path.count }
            if let first = matching.first {
                guard !matching.contains(where: { $0.path.count == first.path.count && $0.value != first.value }) else { return nil }
                fields.append("\(name)=\(first.value)")
            }
        }
        return try? NeteaseCredential(fields.joined(separator: "; "))
    }

    private static func host(_ url: URL?) -> String? {
        guard let url, Web.secureURL(url.absoluteString) != nil, url.port == nil || url.port == 443 else { return nil }
        return url.host?.lowercased()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if active && action.targetFrame?.isMainFrame == false && action.request.url?.absoluteString == "about:blank" {
            decisionHandler(.allow); return
        }
        let allowed = active && Self.host(action.request.url).map(Self.navigationHosts.contains) == true
        if !allowed && action.targetFrame?.isMainFrame != false { problem = "已阻止跳转到非网易云官方登录页面。" }
        decisionHandler(allowed && action.targetFrame != nil ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let allowed = active && response.canShowMIMEType && Self.host(response.response.url).map(Self.navigationHosts.contains) == true
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        canVerify = false; cancelVerification()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        canVerify = active && Self.host(webView.url).map(Self.musicHosts.contains) == true
        if canVerify { problem = nil }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }

    private func failed() {
        guard active else { return }
        canVerify = false; cancelVerification(); problem = "官方登录网页未能加载，请重试或切换扫码授权。"
    }
}
