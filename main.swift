//
//  NarutoWheel — 火影转盘 WKWebView 壳
//  单文件 UIKit 应用, 无需 Xcode 工程, 可直接用 swiftc 交叉编译为 arm64 iOS 二进制
//

import UIKit
import WebKit

final class WheelViewController: UIViewController, WKNavigationDelegate {

    private var webView: WKWebView!

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = UIColor(red: 0.070, green: 0.063, blue: 0.102, alpha: 1.0)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.suppressesIncrementalRendering = false

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.translatesAutoresizingMaskIntoConstraints = false
        wv.navigationDelegate = self
        wv.isOpaque = false
        wv.backgroundColor = UIColor(red: 0.070, green: 0.063, blue: 0.102, alpha: 1.0)
        wv.scrollView.bounces = true
        wv.scrollView.showsVerticalScrollIndicator = false
        wv.allowsBackForwardNavigationGestures = false

        view.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            wv.topAnchor.constraint(equalTo: view.topAnchor),
            wv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.webView = wv

        loadLocalPage()
    }

    private func loadLocalPage() {
        guard let url = Bundle.main.url(forResource: "index",
                                        withExtension: "html",
                                        subdirectory: "www") else {
            showError("找不到内置页面 www/index.html")
            return
        }
        // 用 https 基址把页面塞进去: 这样页面拿到的是一个稳定 origin,
        // localStorage 才能真正持久化(抽中移出池子 / 记录 / 自定义名单才会被记住)。
        // file:// 下 WKWebView 的 localStorage 行为不保证, 所以不用 loadFileURL。
        if let html = try? String(contentsOf: url, encoding: .utf8) {
            let base = URL(string: "https://naruto-wheel.local/")!
            webView.loadHTMLString(html, baseURL: base)
            return
        }
        webView.loadFileURL(url, allowingReadAccessTo: Bundle.main.bundleURL)
    }

    private func showError(_ message: String) {
        let label = UILabel()
        label.text = message
        label.textColor = .white
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.8),
        ])
    }

    // 页面被杀时自动重载, 避免白屏
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadLocalPage()
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        loadLocalPage()
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override var shouldAutorotate: Bool { false }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
}

final class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let win = UIWindow(frame: UIScreen.main.bounds)
        win.backgroundColor = UIColor(red: 0.070, green: 0.063, blue: 0.102, alpha: 1.0)
        win.rootViewController = WheelViewController()
        win.makeKeyAndVisible()
        self.window = win
        return true
    }
}

// 入口 (main.swift 顶层代码)
_ = UIApplicationMain(CommandLine.argc,
                      CommandLine.unsafeArgv,
                      nil,
                      NSStringFromClass(AppDelegate.self))
