import UIKit
import WebKit
import AVFoundation

/// 墨卷 iOS 壳：全屏 WKWebView 加载原有网址，数据与功能留在网页，不重写。
/// 原生只负责：后台音频会话、内联播放、安全区、下载落盘、本机备份加固、网址可改。
final class ViewController: UIViewController,
                            WKNavigationDelegate,
                            WKDownloadDelegate,
                            WKScriptMessageHandler,
                            UIGestureRecognizerDelegate,
                            UIDocumentPickerDelegate {

    private static let defaultURL = "https://abc99cf002320977a.app.workbuddy.host/?sharecode=WOS72BRISF"
    private static let urlKey = "mojuan_app_url"
    private static let handlerName = "mojuanBackup"

    private var webView: WKWebView!
    private var exportPicker: UIDocumentPickerViewController?

    // MARK: - 视图构建

    override func loadView() {
        let config = WKWebViewConfiguration()
        // 音频内联播放：不弹系统全屏播放器
        config.allowsInlineMediaPlayback = true
        // 允许网页在用户点击后直接播放音频，不被自动播放策略拦
        config.mediaTypesRequiringUserActionForPlayback = []
        let prefs = WKPreferences()
        prefs.javaScriptEnabled = true
        prefs.javaScriptCanOpenWindowsAutomatically = false
        config.preferences = prefs

        let content = WKUserContentController()
        content.add(self, name: Self.handlerName)
        // 启动时把原生备份注入网页，防止 localStorage 被 ITP 清理或卸载重装后书架丢失
        if let script = Self.backupInjectionScript() {
            content.addUserScript(WKUserScript(source: script,
                                               injectionTime: .atDocumentStart,
                                               forMainFrameOnly: true))
        }
        config.userContentController = content

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.bounces = false
        wv.navigationDelegate = self
        wv.downloadDelegate = self
        wv.backgroundColor = UIColor(red: 0.98, green: 0.97, blue: 0.95, alpha: 1)
        webView = wv
        view = wv
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupAudioSession()
        // 长按屏幕顶部 80pt 可更换网址（域名失效时无需重新编译签名）
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleTopLongPress(_:)))
        longPress.minimumPressDuration = 1.0
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        view.addGestureRecognizer(longPress)
        loadSavedURL()
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    // MARK: - 音频：锁屏后当前段落可继续播完并显示锁屏控制

    private func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.allowBluetooth])
            try session.setActive(true)
        } catch {
            NSLog("AVAudioSession 配置失败: %@", error.localizedDescription)
        }
    }

    // MARK: - 网址加载

    private func loadSavedURL() {
        let text = UserDefaults.standard.string(forKey: Self.urlKey) ?? Self.defaultURL
        guard let url = URL(string: text), url.scheme == "https" else {
            alert("网址无效", "请长按屏幕顶部设置正确的 https 网址")
            return
        }
        webView.load(URLRequest(url: url))
    }

    @objc private func handleTopLongPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        let current = UserDefaults.standard.string(forKey: Self.urlKey) ?? Self.defaultURL
        let ac = UIAlertController(title: "修改应用地址",
                                   message: "线上域名变更时可填新网址，保存后重新打开",
                                   preferredStyle: .alert)
        ac.addTextField { tf in
            tf.text = current
            tf.keyboardType = .URL
            tf.autocapitalizationType = .none
        }
        ac.addAction(UIAlertAction(title: "取消", style: .cancel))
        ac.addAction(UIAlertAction(title: "保存并打开", style: .default) { [weak self] _ in
            guard let self = self,
                  let text = ac.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: text), url.scheme == "https" else {
                self?.alert("网址无效", "请输入 https 开头的完整网址")
                return
            }
            UserDefaults.standard.set(text, forKey: Self.urlKey)
            self.loadSavedURL()
        })
        present(ac, animated: true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.location(in: view).y <= 80
    }

    // MARK: - 本机备份加固（数据仍只存本机，不上传）

    private static func backupFileURL() -> URL {
        let fm = FileManager.default
        let dir = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return dir.appendingPathComponent("mojuan-backup.json")
    }

    private static func backupInjectionScript() -> String? {
        guard let data = try? Data(contentsOf: backupFileURL()),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = obj["key"] as? String,
              let payload = obj["data"],
              let json = try? JSONSerialization.data(withJSONObject: ["key": key, "data": payload], options: []),
              let js = String(data: json, encoding: .utf8) else { return nil }
        return "window.__MOJUAN_NATIVE_BACKUP__=\(js);"
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == Self.handlerName,
              let body = message.body as? [String: Any],
              let key = body["key"] as? String,
              let raw = body["data"] as? String,
              let payload = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { return }
        let record: [String: Any] = ["key": key, "data": payload]
        DispatchQueue.global(qos: .utility).async {
            guard let json = try? JSONSerialization.data(withJSONObject: record, options: []) else { return }
            let fm = FileManager.default
            let file = Self.backupFileURL()
            let tmp = file.appendingPathExtension("tmp")
            if (try? json.write(to: tmp, options: .atomic)) != nil {
                try? fm.replaceItemAt(file, withItemAt: tmp)
            }
        }
    }

    // MARK: - 网页导出落盘（下载入口在 WKNavigationDelegate，落盘在 WKDownloadDelegate）

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView,
                 decideDestinationUsing response: URLResponse,
                 suggestedFilename: String,
                 completionHandler: @escaping (URL?) -> Void) {
        // 返回 nil 会被视为取消下载，必须给一个真实的临时路径，didFinish 里再同步移动
        let name = suggestedFilename.isEmpty ? "export.txt" : suggestedFilename
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "_" + name)
        completionHandler(tmp)
    }

    func webView(_ webView: WKWebView,
                 download: WKDownload,
                 didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        let dir = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let exportsDir = dir.appendingPathComponent("exports", isDirectory: true)
        try? fm.createDirectory(at: exportsDir, withIntermediateDirectories: true)
        let name = location.lastPathComponent.isEmpty ? "export.txt" : location.lastPathComponent
        let dest = exportsDir.appendingPathComponent("\(Int(Date().timeIntervalSince1970))_\(name)")
        // 该方法返回后 location 会被系统清除，必须同步转移
        try? fm.moveItem(at: location, to: dest)
        DispatchQueue.main.async {
            let picker = UIDocumentPickerViewController(forExporting: [dest], asCopy: true)
            picker.delegate = self
            self.exportPicker = picker
            self.present(picker, animated: true)
        }
    }

    func webView(_ webView: WKWebView,
                 download: WKDownload,
                 didFailWithError error: Error,
                 resumeData: Data?) {
        DispatchQueue.main.async { self.alert("导出失败", error.localizedDescription) }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        cleanupExports()
        exportPicker = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        cleanupExports()
        exportPicker = nil
    }

    private func cleanupExports() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("exports", isDirectory: true)
        guard let dir = dir,
              let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for item in items { try? FileManager.default.removeItem(at: item) }
    }

    // MARK: - 加载失败提示

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        alert("无法连接", "请检查网络，或长按屏幕顶部更换应用地址")
    }

    private func alert(_ title: String, _ message: String) {
        guard presentedViewController == nil else { return }
        let ac = UIAlertController(title: title, message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "知道了", style: .default))
        present(ac, animated: true)
    }
}
