import UIKit
import WebKit

class ViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {

    private var webView: WKWebView!
    private var refreshControl: UIRefreshControl!
    private var netSeq = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 1.0)

        let config = WKWebViewConfiguration()
        // 允许本地 file:// 页面访问同目录资源与 localStorage
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs
        // 原生网络桥：页面把请求交给原生 URLSession，绕过本地 file:// 的 CORS 限制
        config.userContentController.add(self, name: "net")
        // 下拉刷新结束回调
        config.userContentController.add(self, name: "refreshEnd")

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

        // 原生下拉刷新：下拉即调用页面 window.__pullRefresh() 自动联网更新
        refreshControl = UIRefreshControl()
        refreshControl.tintColor = UIColor(red: 0.93, green: 0.73, blue: 0.36, alpha: 1.0)
        refreshControl.attributedTitle = NSAttributedString(string: "下拉刷新 · 自动联网更新")
        refreshControl.addTarget(self, action: #selector(handlePullRefresh), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl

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

    // MARK: - 原生下拉刷新
    @objc private func handlePullRefresh() {
        webView.evaluateJavaScript("window.__pullRefresh && window.__pullRefresh()", completionHandler: nil)
        // 兜底：若页面未及时回调，45 秒后自动收起刷新动画
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            if let rc = self?.refreshControl, rc.isRefreshing {
                rc.endRefreshing()
            }
        }
    }

    // MARK: - 原生网络桥
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        if message.name == "refreshEnd" {
            DispatchQueue.main.async { [weak self] in
                self?.refreshControl?.endRefreshing()
            }
            return
        }
        guard message.name == "net",
              let body = message.body as? String,
              let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? Int,
              let urlStr = obj["url"] as? String else { return }

        guard let url = URL(string: urlStr) else {
            evalCallback(id, text: nil, err: "bad url")
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        req.setValue("https://quote.eastmoney.com/", forHTTPHeaderField: "Referer")
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            if let err = error {
                DispatchQueue.main.async { self.evalCallback(id, text: nil, err: err.localizedDescription) }
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                DispatchQueue.main.async { self.evalCallback(id, text: nil, err: "HTTP \(http.statusCode)") }
                return
            }
            guard let d = data else {
                DispatchQueue.main.async { self.evalCallback(id, text: nil, err: "empty response") }
                return
            }
            // 腾讯实时行情为 GBK/GB18030 编码，UTF-8 解码失败时回退 GB18030
            var s = String(data: d, encoding: .utf8)
            if s == nil {
                let gb = CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
                s = String(data: d, encoding: String.Encoding(rawValue: gb))
            }
            guard let text = s else {
                DispatchQueue.main.async { self.evalCallback(id, text: nil, err: "decode error") }
                return
            }
            DispatchQueue.main.async { self.evalCallback(id, text: text, err: nil) }
        }.resume()
    }

    private func evalCallback(_ id: Int, text: String?, err: String?) {
        var js = "if(window.__netCb)window.__netCb(\(id),"
        if let t = text,
           let encoded = try? JSONSerialization.data(withJSONObject: [t], options: []),
           let s = String(data: encoded, encoding: .utf8) {
            js += s + ",null)"
        } else {
            let msg = err ?? "network error"
            let encoded = (try? JSONSerialization.data(withJSONObject: [msg], options: []))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "\"network error\""
            js += "null," + encoded + ")"
        }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}
