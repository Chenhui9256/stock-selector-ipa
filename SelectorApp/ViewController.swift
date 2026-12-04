import UIKit
import WebKit

class ViewController: UIViewController, WKNavigationDelegate {

    private var webView: WKWebView!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 1.0)

        let config = WKWebViewConfiguration()
        // 允许本地 file:// 页面访问同目录资源与 localStorage
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        if let store = config.websiteDataStore as? WKWebsiteDataStore {
            _ = store // 使用默认数据存储，保证 localStorage 持久化
        }
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        let frame = CGRect(x: 0,
                           y: view.safeAreaInsets.top,
                           width: view.bounds.width,
                           height: view.bounds.height - view.safeAreaInsets.top - view.safeAreaInsets.bottom)
        webView = WKWebView(frame: frame, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(webView)

        if let url = Bundle.main.url(forResource: "index", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            let label = UILabel(frame: view.bounds)
            label.text = "资源文件缺失"
            label.textColor = .white
            label.textAlignment = .center
            view.addSubview(label)
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        webView.frame = CGRect(x: 0, y: view.safeAreaInsets.top,
                               width: view.bounds.width,
                               height: view.bounds.height - view.safeAreaInsets.top - view.safeAreaInsets.bottom)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 页面加载完成
    }
}
