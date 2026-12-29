import UIKit
import WebKit

class ViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {

    private var webView: WKWebView!
    private var refreshControl: UIRefreshControl!
    private var netSeq = 0
    private var kvDir: URL!
    private let kvQueue = DispatchQueue(label: "selector.kv.store", qos: .utility)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 1.0)

        // 原生文件存储：每个 key 一个文件，放在 Application Support/SelectorKV
        // 启动时整包注入 window.__nativeKV，页面同步可读；写入走 kv 消息异步落盘，退出不丢
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        kvDir = base.appendingPathComponent("SelectorKV", isDirectory: true)
        try? fm.createDirectory(at: kvDir, withIntermediateDirectories: true)
        var initial: [String: String] = [:]
        if let files = try? fm.contentsOfDirectory(at: kvDir, includingPropertiesForKeys: nil) {
            for f in files {
                if let s = try? String(contentsOf: f, encoding: .utf8) {
                    initial[f.lastPathComponent] = s
                }
            }
        }

        let config = WKWebViewConfiguration()
        // 允许本地 file:// 页面访问同目录资源与 localStorage
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs
        // 把已保存的数据注入页面（documentStart，早于页面所有脚本执行）
        var kvJson = "{}"
        if let d = try? JSONSerialization.data(withJSONObject: initial, options: []),
           let s = String(data: d, encoding: .utf8) {
            kvJson = s
                .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        }
        let kvScript = WKUserScript(source: "window.__nativeKV=" + kvJson + ";",
                                    injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(kvScript)
        // 原生网络桥：页面把请求交给原生 URLSession，绕过本地 file:// 的 CORS 限制
        config.userContentController.add(self, name: "net")
        // 本地存储桥：页面写数据 -> 原生落盘
        config.userContentController.add(self, name: "kv")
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
        if message.name == "kv" {
            guard let body = message.body as? [String: Any], let k = body["k"] as? String else { return }
            let safe = k.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
            guard !safe.isEmpty, let dir = kvDir else { return }
            let url = dir.appendingPathComponent(safe)
            if let v = body["v"] as? String {
                kvQueue.async {
                    if let d = v.data(using: .utf8) { try? d.write(to: url, options: .atomic) }
                }
            } else {
                kvQueue.async { try? FileManager.default.removeItem(at: url) }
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

    // JSON 字符串字面量（纯文本，不再包成数组，否则页面里 text.indexOf / JSON.parse 会失效）
    private func jsString(_ s: String) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed),
           let out = String(data: d, encoding: .utf8) {
            return out
        }
        return "\"\""
    }

    private func evalCallback(_ id: Int, text: String?, err: String?) {
        var js = "if(window.__netCb)window.__netCb(\(id),"
        if let t = text {
            js += jsString(t) + ",null)"
        } else {
            js += "null," + jsString(err ?? "network error") + ")"
        }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}
