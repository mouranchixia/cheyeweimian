//
//  ChaoxingHelper
//  学习通自动作答助手 · iOS 版
//  iOS 14+ / arm64 / 无第三方依赖（UIKit + WebKit）
//
//  说明：App 用 WKWebView 内嵌学习通网页版（默认手机 UA，可切回桌面 UA），自动识别题目页，
//  优先使用自测参考答案，否则调用 OpenAI 兼容接口生成答案并填入。
//  手机版与桌面版页面均可适配；拼图滑块验证会尝试自动完成，其他验证码仍需手动处理。
//  不会自动交卷。识别对象是 App 内嵌的学习通网页版题目页；
//  原生 App 界面由 Mac 上的 XCUITest 方案处理。
//

import UIKit
import WebKit

// MARK: - 基础工具

enum HelperFailure: Error, LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

func errorText(_ error: Error) -> String {
    if let failure = error as? HelperFailure, let text = failure.errorDescription {
        return text
    }
    return error.localizedDescription
}

func nsString(_ value: Any?) -> String? {
    if let text = value as? String { return text }
    return nil
}

func stringArray(_ value: Any?) -> [String] {
    guard let array = value as? [Any] else { return [] }
    return array.compactMap { nsString($0) }
}

func displayTypeName(_ data: [String: Any], qtype: Int) -> String {
    let raw = nsString(data["typeName"]) ?? ""
    if !raw.isEmpty { return raw }
    return qtypeName(qtype)
}

func nsInt(_ value: Any?) -> Int? {
    if let number = value as? NSNumber { return number.intValue }
    if let text = value as? String { return Int(text) }
    return nil
}

func nsBool(_ value: Any?) -> Bool? {
    if let number = value as? NSNumber { return number.boolValue }
    if let flag = value as? Bool { return flag }
    if let text = value as? String {
        let lower = text.lowercased()
        if lower == "true" || lower == "1" { return true }
        if lower == "false" || lower == "0" { return false }
    }
    return nil
}

func parseJSONObject(_ text: String) -> [String: Any]? {
    guard let data = text.data(using: .utf8) else { return nil }
    guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
    return object as? [String: Any]
}

func shortText(_ text: String, _ limit: Int) -> String {
    if text.count <= limit { return text }
    return String(text.prefix(limit)) + "…"
}

let qtypeNames: [Int: String] = [
    0: "单选题",
    1: "多选题",
    2: "填空题",
    3: "判断题",
    4: "简答题",
    6: "论述题",
    8: "材料题",
    15: "材料/多小问题"
]

func qtypeName(_ qtype: Int) -> String {
    qtypeNames[qtype] ?? "题型 \(qtype)"
}

// MARK: - 配置

struct AppConfig {
    var apiUrl: String = "https://api.deepseek.com/chat/completions"
    var apiKey: String = ""
    var model: String = "deepseek-chat"
    var subjectiveCasual: Bool = true
    var speedName: String = "考试节奏"
    var desktopSite: Bool = false
}

enum ConfigStore {
    private static let defaults = UserDefaults.standard

    static func load() -> AppConfig {
        var config = AppConfig()
        if let value = defaults.string(forKey: "cx_api_url"), !value.isEmpty {
            config.apiUrl = value
        }
        if let value = defaults.string(forKey: "cx_api_key") {
            config.apiKey = value
        }
        if let value = defaults.string(forKey: "cx_model"), !value.isEmpty {
            config.model = value
        }
        if defaults.object(forKey: "cx_subjective_casual") != nil {
            config.subjectiveCasual = defaults.bool(forKey: "cx_subjective_casual")
        }
        if let value = defaults.string(forKey: "cx_speed_name"), !value.isEmpty {
            config.speedName = value
        }
        if defaults.object(forKey: "cx_desktop_site") != nil {
            config.desktopSite = defaults.bool(forKey: "cx_desktop_site")
        }
        return config
    }

    static func save(_ config: AppConfig) {
        defaults.set(config.apiUrl, forKey: "cx_api_url")
        defaults.set(config.apiKey, forKey: "cx_api_key")
        defaults.set(config.model, forKey: "cx_model")
        defaults.set(config.subjectiveCasual, forKey: "cx_subjective_casual")
        defaults.set(config.speedName, forKey: "cx_speed_name")
        defaults.set(config.desktopSite, forKey: "cx_desktop_site")
    }
}

// MARK: - 速度档位

struct SpeedPreset {
    let name: String
    let delay: Double
    let poll: Double
    let jumpMs: Double
    let settle: Double
    let retry: Double
    let paced: Bool
    let targetMinutes: Double
    let targetJitterMinutes: Double
    let assumedQuestions: Double
    let typing: Bool

    init(name: String,
         delay: Double,
         poll: Double,
         jumpMs: Double,
         settle: Double,
         retry: Double,
         paced: Bool = false,
         targetMinutes: Double = 45.0,
         targetJitterMinutes: Double = 1.2,
         assumedQuestions: Double = 110.0,
         typing: Bool = false) {
        self.name = name
        self.delay = delay
        self.poll = poll
        self.jumpMs = jumpMs
        self.settle = settle
        self.retry = retry
        self.paced = paced
        self.targetMinutes = targetMinutes
        self.targetJitterMinutes = targetJitterMinutes
        self.assumedQuestions = assumedQuestions
        self.typing = typing
    }

    static let order = ["考试节奏", "稳定", "快速", "极速"]

    static let presets: [String: SpeedPreset] = [
        "考试节奏": SpeedPreset(
            name: "考试节奏", delay: 0.35, poll: 0.05, jumpMs: 60, settle: 0.12, retry: 0.25,
            paced: true, targetMinutes: 45.0, targetJitterMinutes: 1.2,
            assumedQuestions: 110.0, typing: true
        ),
        "稳定": SpeedPreset(name: "稳定", delay: 1.8, poll: 0.20, jumpMs: 200, settle: 0.35, retry: 0.8),
        "快速": SpeedPreset(name: "快速", delay: 0.35, poll: 0.05, jumpMs: 60, settle: 0.12, retry: 0.25),
        "极速": SpeedPreset(name: "极速", delay: 0.08, poll: 0.03, jumpMs: 30, settle: 0.05, retry: 0.10)
    ]

    static func named(_ name: String) -> SpeedPreset {
        presets[name] ?? presets["考试节奏"]!
    }
}

// MARK: - 日志

extension Notification.Name {
    static let logStoreDidUpdate = Notification.Name("ChaoxingHelperLogDidUpdate")
}

final class LogStore {
    static let shared = LogStore()

    private(set) var lines: [String] = []
    private let formatter: DateFormatter

    private init() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        self.formatter = formatter
    }

    func add(_ text: String) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.add(text)
            }
            return
        }
        lines.append("[\(formatter.string(from: Date()))] \(text)")
        if lines.count > 600 {
            lines.removeFirst(lines.count - 600)
        }
        NotificationCenter.default.post(name: .logStoreDidUpdate, object: nil)
    }

    func clear() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.clear() }
            return
        }
        lines.removeAll()
        NotificationCenter.default.post(name: .logStoreDidUpdate, object: nil)
    }

    var text: String {
        lines.joined(separator: "\n")
    }
}

// MARK: - 设置页

final class SettingsViewController: UIViewController {
    var onSave: (() -> Void)?

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let apiField = UITextField()
    private let keyField = UITextField()
    private let modelField = UITextField()
    private let speedControl = UISegmentedControl(items: SpeedPreset.order)
    private let casualSwitch = UISwitch()
    private let desktopSwitch = UISwitch()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI 与速度设置"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消", style: .plain, target: self, action: #selector(cancelTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "保存", style: .done, target: self, action: #selector(saveTapped)
        )
        buildUI()
        loadCurrent()
    }

    private func buildUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -30)
        ])

        configureField(
            apiField,
            placeholder: "https://api.deepseek.com/chat/completions",
            keyboard: .URL
        )
        configureField(keyField, placeholder: "sk-...（可留空，自测题仍可用）", keyboard: .asciiCapable, secure: true)
        configureField(modelField, placeholder: "deepseek-chat", keyboard: .asciiCapable)

        stack.addArrangedSubview(sectionLabel("AI 接口"))
        stack.addArrangedSubview(fieldStack("接口地址", apiField))
        stack.addArrangedSubview(fieldStack("API Key", keyField))
        stack.addArrangedSubview(fieldStack("模型", modelField))

        let aiHint = noteLabel(
            "兼容 OpenAI Chat Completions 接口。Key 只保存在本机 App 沙盒中；" +
            "普通考试需要填写，自测练习可以优先使用网页参考答案。"
        )
        stack.addArrangedSubview(aiHint)

        stack.addArrangedSubview(sectionLabel("答题速度"))
        speedControl.selectedSegmentIndex = 0
        stack.addArrangedSubview(speedControl)
        stack.addArrangedSubview(noteLabel(
            "考试节奏：按总题量估算时间，主观题会模拟逐字输入；" +
            "其余档位只调整逐题停留、轮询和跳题间隔。"
        ))

        let casualRow = UIStackView()
        casualRow.axis = .horizontal
        casualRow.alignment = .center
        casualRow.spacing = 12
        let casualTitle = UILabel()
        casualTitle.text = "主观题口语化"
        casualTitle.font = .systemFont(ofSize: 15, weight: .medium)
        casualTitle.textColor = .label
        casualRow.addArrangedSubview(casualTitle)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        casualRow.addArrangedSubview(spacer)
        casualRow.addArrangedSubview(casualSwitch)
        stack.addArrangedSubview(casualRow)
        stack.addArrangedSubview(noteLabel("开启后主观题答案更简短、口语化；关闭后更接近标准答案。"))

        stack.addArrangedSubview(sectionLabel("页面版本"))
        let desktopRow = UIStackView()
        desktopRow.axis = .horizontal
        desktopRow.alignment = .center
        desktopRow.spacing = 12
        let desktopTitle = UILabel()
        desktopTitle.text = "桌面版网页"
        desktopTitle.font = .systemFont(ofSize: 15, weight: .medium)
        desktopTitle.textColor = .label
        desktopRow.addArrangedSubview(desktopTitle)
        let desktopSpacer = UIView()
        desktopSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        desktopSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        desktopRow.addArrangedSubview(desktopSpacer)
        desktopRow.addArrangedSubview(desktopSwitch)
        stack.addArrangedSubview(desktopRow)
        stack.addArrangedSubview(noteLabel(
            "关闭时使用 iPhone 手机版网页和手机版考试页面（推荐）；仅在手机版入口异常时开启桌面版。"
        ))

        stack.addArrangedSubview(sectionLabel("使用提醒"))
        stack.addArrangedSubview(noteLabel(
            "1. 请在本 App 的网页里登录学习通，登录状态会自动保留在本机。\n" +
            "2. 自动监听只有在题目页位于本 App 前台时才会运行。\n" +
            "3. 自动作答不会自动交卷；遇到拼图滑块会尝试自动完成，其他验证码仍需手动处理。\n" +
            "4. 本 App 识别的是学习通网页版题目页；手机版和桌面版页面均可适配。"
        ))

        let saveButton = UIButton(type: .system)
        saveButton.setTitle("保存设置", for: .normal)
        saveButton.setTitleColor(.white, for: .normal)
        saveButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        saveButton.backgroundColor = UIColor(red: 0.05, green: 0.45, blue: 0.48, alpha: 1.0)
        saveButton.layer.cornerRadius = 10
        saveButton.heightAnchor.constraint(equalToConstant: 46).isActive = true
        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        stack.addArrangedSubview(saveButton)

        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tap)
    }

    private func configureField(_ field: UITextField,
                                placeholder: String,
                                keyboard: UIKeyboardType,
                                secure: Bool = false) {
        field.placeholder = placeholder
        field.keyboardType = keyboard
        field.isSecureTextEntry = secure
        field.borderStyle = .roundedRect
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.clearButtonMode = .whileEditing
        field.font = .systemFont(ofSize: 15)
        field.heightAnchor.constraint(equalToConstant: 42).isActive = true
    }

    private func sectionLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 16, weight: .bold)
        label.textColor = .label
        label.numberOfLines = 0
        return label
    }

    private func noteLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }

    private func fieldStack(_ title: String, _ field: UITextField) -> UIStackView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .secondaryLabel
        let row = UIStackView(arrangedSubviews: [titleLabel, field])
        row.axis = .vertical
        row.spacing = 6
        return row
    }

    private func loadCurrent() {
        let config = ConfigStore.load()
        apiField.text = config.apiUrl
        keyField.text = config.apiKey
        modelField.text = config.model
        casualSwitch.isOn = config.subjectiveCasual
        desktopSwitch.isOn = config.desktopSite
        if let index = SpeedPreset.order.firstIndex(of: config.speedName) {
            speedControl.selectedSegmentIndex = index
        } else {
            speedControl.selectedSegmentIndex = 0
        }
    }

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    @objc private func dismissKeyboard() {
        view.endEditing(true)
    }

    @objc private func saveTapped() {
        let apiUrl = (apiField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = (keyField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (modelField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: apiUrl),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            showAlert("接口地址格式不正确", "需要以 http:// 或 https:// 开头的完整地址。")
            return
        }
        guard !model.isEmpty else {
            showAlert("请填写模型名", "例如 deepseek-chat。")
            return
        }

        var config = ConfigStore.load()
        config.apiUrl = apiUrl
        config.apiKey = apiKey
        config.model = model
        config.subjectiveCasual = casualSwitch.isOn
        config.desktopSite = desktopSwitch.isOn
        let index = speedControl.selectedSegmentIndex
        config.speedName = (index >= 0 && index < SpeedPreset.order.count)
            ? SpeedPreset.order[index]
            : "考试节奏"
        ConfigStore.save(config)
        onSave?()
        dismiss(animated: true)
    }

    private func showAlert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - 日志页

final class LogViewController: UIViewController {
    private let textView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "运行日志"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "关闭", style: .plain, target: self, action: #selector(closeTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "清空", style: .plain, target: self, action: #selector(clearTapped)
        )

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.backgroundColor = .systemBackground
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .label
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 20, right: 12)
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(logChanged(_:)),
            name: .logStoreDidUpdate,
            object: nil
        )
        refresh()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func logChanged(_ notification: Notification) {
        refresh()
    }

    private func refresh() {
        let content = LogStore.shared.text
        if textView.text != content {
            textView.text = content
        }
        let length = (content as NSString).length
        if length > 0 {
            textView.scrollRangeToVisible(NSRange(location: length - 1, length: 1))
        }
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func clearTapped() {
        LogStore.shared.clear()
    }
}

// MARK: - 主页面

enum NextWaitResult {
    case ok
    case captcha
    case stopped
    case timeout
}

struct TypingEvent {
    let part: Int
    let html: String?
    let delay: Double
}

struct GeneratedAnswer {
    let answer: String
    let parts: [String]
}

@MainActor
private final class HelperPageBridge: NSObject, WKScriptMessageHandlerWithReply {
    private weak var owner: HelperViewController?

    init(owner: HelperViewController) {
        self.owner = owner
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard let owner = owner else {
            replyHandler(nil, "页面控制器已释放")
            return
        }
        owner.handlePageBridgeMessage(message, replyHandler: replyHandler)
    }
}

private enum HelperPageBridgeScripts {
    static let probe = """
    return JSON.stringify({
      submitOnce: !!window.submitOnce,
      submit: typeof window.submitForm === 'function',
      next: typeof window.getTheNextQuestion === 'function'
    });
    """

    static let submit = """
    return await new Promise(function (resolve) {
      function finish(value) { resolve(JSON.stringify(value)); }
      if (window.submitOnce) {
        finish({ ok: false, pending: true, error: '页面正在提交' });
        return;
      }
      if (typeof window.submitForm !== 'function') {
        finish({ ok: false, error: '页面没有 submitForm' });
        return;
      }
      var settled = false;
      var poll = null;
      var timer = null;
      function settle(value) {
        if (settled) return;
        settled = true;
        if (poll) clearInterval(poll);
        if (timer) clearTimeout(timer);
        resolve(JSON.stringify(value));
      }
      function showingCaptcha() {
        var frames = document.querySelectorAll(
          'iframe.sf-box, iframe[src*="antispiderShowVerify"], .sf-box'
        );
        for (var i = 0; i < frames.length; i++) {
          var f = frames[i];
          var fs = getComputedStyle(f);
          var fr = f.getBoundingClientRect();
          if (fs.display !== 'none' && fs.visibility !== 'hidden' &&
              fs.opacity !== '0' && fr.width > 0 && fr.height > 0) return true;
        }
        var bg = document.querySelector('#cx_imgBg');
        if (!bg) return false;
        var bs = getComputedStyle(bg);
        var br = bg.getBoundingClientRect();
        return bs.display !== 'none' && bs.visibility !== 'hidden' &&
          bs.opacity !== '0' && br.width > 0 && br.height > 0;
      }
      function onSaved(data) {
        settle({ ok: true, value: data ? String(data) : 'saved' });
      }
      poll = setInterval(function () {
        if (showingCaptcha()) {
          settle({ ok: false, pending: true, error: '等待滑块验证' });
        }
      }, 100);
      timer = setTimeout(function () {
        settle({ ok: false, pending: true, error: '等待页面保存超时' });
      }, 15000);
      try {
        if (mobile === true) {
          window.submitForm(true, onSaved, false);
        } else {
          window.submitForm(true, false, onSaved);
        }
      } catch (e) {
        settle({ ok: false, error: String(e) });
      }
    });
    """

    static let next = """
    try {
      if (typeof window.getTheNextQuestion !== 'function') {
        return JSON.stringify({ ok: false, error: '页面没有 getTheNextQuestion' });
      }
      if (mobile === true) {
        var button = null;
        if (typeof nextId === 'string' && nextId) {
          button = document.getElementById(nextId);
        }
        if (!button) button = document.querySelector('#nextQuestion');
        if (!button) {
          return JSON.stringify({ ok: false, error: '手机页面没有找到下一题按钮' });
        }
        window.getTheNextQuestion(button, 1);
      } else {
        window.getTheNextQuestion(1);
      }
      return JSON.stringify({ ok: true });
    } catch (e) {
      return JSON.stringify({ ok: false, error: String(e) });
    }
    """

    static let editor = """
    try {
      var content = typeof html === 'string' ? html : '';
      var targetId = typeof editorId === 'string' ? editorId : '';
      if (targetId.indexOf('ed:') === 0) {
        var index = parseInt(targetId.slice(3), 10);
        var instance = window.editors && window.editors[index];
        var editor = instance && (instance.ueditor || instance);
        if (!editor) {
          return JSON.stringify({ ok: false, error: '找不到编辑器：' + targetId });
        }
        editor.setContent(content);
        if (sync === true) {
          if (typeof editor.sync === 'function') {
            try { editor.sync(); } catch (e) {}
          }
          if (typeof editor.fireEvent === 'function') {
            try { editor.fireEvent('contentChange'); } catch (e) {}
          }
          if (typeof window.synFormAnswer === 'function') {
            try { window.synFormAnswer(editor); } catch (e) {}
          }
          if (typeof editor.sync === 'function') {
            try { editor.sync(); } catch (e) {}
          }
        }
        var text = '';
        if (typeof editor.getContentTxt === 'function') {
          text = editor.getContentTxt();
        } else if (typeof editor.getContent === 'function') {
          var box = document.createElement('div');
          box.innerHTML = String(editor.getContent() || '');
          text = box.textContent || '';
        }
        return JSON.stringify({ ok: true, text: String(text || '') });
      }
      if (!window.UE || typeof window.UE.getEditor !== 'function') {
        return JSON.stringify({ ok: false, error: '页面编辑器（UEditor）尚未加载' });
      }
      var ueditor = window.UE.getEditor(targetId);
      if (!ueditor) {
        return JSON.stringify({ ok: false, error: '找不到编辑器：' + targetId });
      }
      ueditor.setContent(content);
      if (sync === true && typeof ueditor.sync === 'function') {
        ueditor.sync();
      }
      var plain = typeof ueditor.getContentTxt === 'function' ? ueditor.getContentTxt() : '';
      return JSON.stringify({ ok: true, text: String(plain || '') });
    } catch (e) {
      return JSON.stringify({ ok: false, error: String(e) });
    }
    """

    static let captchaTrust = """
    try {
      var jq = window.jQuery || window.$;
      if (!jq || typeof jq.ajax !== 'function') {
        return JSON.stringify({ ok: false, error: '页面没有 jQuery.ajax' });
      }
      var original = jq.ajax;
      var restored = false;
      function restore() {
        if (restored) return;
        restored = true;
        if (jq.ajax === wrapped) jq.ajax = original;
      }
      var wrapped = function (url, options) {
        try {
          var settings = typeof url === 'string' ? options : url;
          if (settings && settings.data && typeof settings.data === 'object' &&
              settings.data.captchaId != null && settings.data.t) {
            settings.data.t = 'a';
            setTimeout(restore, 200);
          }
        } catch (e) {}
        return original.apply(this, arguments);
      };
      for (var key in original) {
        if (Object.prototype.hasOwnProperty.call(original, key)) wrapped[key] = original[key];
      }
      jq.ajax = wrapped;
      setTimeout(restore, 4000);
      return JSON.stringify({ ok: true });
    } catch (e) {
      return JSON.stringify({ ok: false, error: String(e) });
    }
    """
}

final class HelperViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private static let helperWorld = WKContentWorld.world(name: "cx-page-helper")
    private let homeURL = URL(string: "https://i.chaoxing.com/base")!
    private static let mobileUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 " +
        "(KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    private static let desktopUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    private static func userAgent(desktop: Bool) -> String {
        desktop ? desktopUserAgent : mobileUserAgent
    }

    private var webView: WKWebView!
    private var pageBridge: HelperPageBridge?
    private let statusLabel = UILabel()
    private var topBar: UIToolbar!
    private var bottomBar: UIToolbar!

    private var backItem: UIBarButtonItem!
    private var forwardItem: UIBarButtonItem!
    private var listenItem: UIBarButtonItem!
    private var autoItem: UIBarButtonItem!

    private var watchTask: Task<Void, Never>?
    private var autoTask: Task<Void, Never>?

    private var autoRunning = false
    private var watchEnabled = true
    private var watchHandled = Set<String>()
    private var watchLastCheck = Date.distantPast
    private var watchCooldownUntil = Date.distantPast
    private var currentAutoSig = ""

    // MARK: 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .light
        view.backgroundColor = .systemBackground
        buildWebView()
        buildChrome()
        updateButtons()
        updateNavButtons()
        setStatus("监听中 · 打开考试题目页会自动作答")
        webView.load(URLRequest(url: homeURL))
        startWatchLoop()
    }

    deinit {
        watchTask?.cancel()
        autoTask?.cancel()
    }

    // MARK: 界面

    private func buildWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        // helper 只运行在独立的内容世界，页面脚本看不到 window.__cx 或原生桥。
        let bridge = HelperPageBridge(owner: self)
        configuration.userContentController.addScriptMessageHandler(
            bridge,
            contentWorld: Self.helperWorld,
            name: "cxPage"
        )
        pageBridge = bridge

        if let scriptURL = Bundle.main.url(forResource: "helper", withExtension: "js"),
           let source = try? String(contentsOf: scriptURL, encoding: .utf8),
           !source.isEmpty {
            let script = WKUserScript(
                source: source,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false,
                in: Self.helperWorld
            )
            configuration.userContentController.addUserScript(script)
        } else {
            LogStore.shared.add("没有找到 helper.js，自动识别功能不可用。")
        }

        let web = WKWebView(frame: .zero, configuration: configuration)
        web.translatesAutoresizingMaskIntoConstraints = false
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsLinkPreview = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.overrideUserInterfaceStyle = .light
        web.backgroundColor = .white
        // 默认手机 UA：学习通返回手机版页面；设置里可以切回桌面版考试页面。
        web.customUserAgent = Self.userAgent(desktop: ConfigStore.load().desktopSite)
        webView = web
    }

    private func buildChrome() {
        topBar = UIToolbar()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar = UIToolbar()
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let imageConfig = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        backItem = UIBarButtonItem(
            image: UIImage(systemName: "chevron.left", withConfiguration: imageConfig),
            style: .plain, target: self, action: #selector(goBack)
        )
        forwardItem = UIBarButtonItem(
            image: UIImage(systemName: "chevron.right", withConfiguration: imageConfig),
            style: .plain, target: self, action: #selector(goForward)
        )
        let reloadItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise", withConfiguration: imageConfig),
            style: .plain, target: self, action: #selector(reloadTapped)
        )
        let homeItem = UIBarButtonItem(
            image: UIImage(systemName: "house", withConfiguration: imageConfig),
            style: .plain, target: self, action: #selector(homeTapped)
        )
        let topFlex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        topBar.items = [backItem, forwardItem, reloadItem, topFlex, homeItem]

        listenItem = UIBarButtonItem(
            title: "监听中", style: .plain, target: self, action: #selector(toggleListen)
        )
        autoItem = UIBarButtonItem(
            title: "自动答完", style: .plain, target: self, action: #selector(toggleAuto)
        )
        let readItem = UIBarButtonItem(
            title: "读取", style: .plain, target: self, action: #selector(readTapped)
        )
        let settingsItem = UIBarButtonItem(
            title: "设置", style: .plain, target: self, action: #selector(settingsTapped)
        )
        let logItem = UIBarButtonItem(
            title: "日志", style: .plain, target: self, action: #selector(logTapped)
        )
        bottomBar.items = [
            listenItem,
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            autoItem,
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            readItem,
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            settingsItem,
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            logItem
        ]

        let tint = UIColor(red: 0.05, green: 0.45, blue: 0.48, alpha: 1.0)
        topBar.tintColor = tint
        bottomBar.tintColor = tint

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 1
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.75

        view.addSubview(topBar)
        view.addSubview(statusLabel)
        view.addSubview(webView)
        view.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 44),

            statusLabel.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            statusLabel.heightAnchor.constraint(equalToConstant: 22),

            webView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 49)
        ])
    }

    private func setStatus(_ text: String) {
        statusLabel.text = "状态：\(text)"
    }

    private func log(_ text: String) {
        LogStore.shared.add(text)
    }

    private func updateButtons() {
        listenItem?.title = watchEnabled ? "监听中" : "开监听"
        autoItem?.title = autoRunning ? "停止" : "自动答完"
    }

    private func updateNavButtons() {
        backItem?.isEnabled = webView?.canGoBack ?? false
        forwardItem?.isEnabled = webView?.canGoForward ?? false
    }

    // MARK: 导航栏动作

    @objc private func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    @objc private func goForward() {
        if webView.canGoForward { webView.goForward() }
    }

    @objc private func reloadTapped() {
        webView.reload()
    }

    @objc private func homeTapped() {
        if autoRunning {
            stopAuto()
        }
        webView.load(URLRequest(url: homeURL))
    }

    // MARK: 底部栏动作

    @objc private func toggleListen() {
        setWatchEnabled(!watchEnabled)
    }

    private func setWatchEnabled(_ enabled: Bool) {
        watchEnabled = enabled
        watchHandled.removeAll()
        watchCooldownUntil = Date()
        updateButtons()
        if enabled {
            log("自动监听已开启：打开考试题目页会自动开始作答（不会自动交卷）。")
            if !autoRunning {
                setStatus("监听中 · 等待考试题目页")
            }
        } else {
            log("自动监听已关闭。")
            if !autoRunning {
                setStatus("已就绪")
            }
        }
    }

    @objc private func toggleAuto() {
        if autoRunning {
            stopAuto()
        } else {
            startAuto()
        }
    }

    private func startAuto() {
        guard !autoRunning else { return }
        autoRunning = true
        updateButtons()
        UIApplication.shared.isIdleTimerDisabled = true
        setStatus("正在自动作答…")
        autoTask = Task { [weak self] in
            guard let self = self else { return }
            await self.runAuto()
        }
    }

    private func stopAuto() {
        guard autoRunning else { return }
        log("已请求停止自动作答…")
        setStatus("正在停止…")
        autoTask?.cancel()
    }

    @objc private func readTapped() {
        Task { [weak self] in
            guard let self = self else { return }
            await self.showCurrentQuestion()
        }
    }

    @objc private func settingsTapped() {
        let controller = SettingsViewController()
        controller.onSave = { [weak self] in
            guard let self = self else { return }
            let config = ConfigStore.load()
            let pageMode = config.desktopSite ? "桌面版" : "手机版"
            self.log(
                "设置已保存：\(pageMode)页面，速度 \(config.speedName)，模型 \(config.model)，接口 " +
                shortText(config.apiUrl, 80)
            )
            let desiredUA = Self.userAgent(desktop: config.desktopSite)
            if self.webView.customUserAgent != desiredUA {
                if self.autoRunning {
                    self.stopAuto()
                }
                self.webView.customUserAgent = desiredUA
                self.watchHandled.removeAll()
                self.watchCooldownUntil = Date()
                self.log("已切换为\(pageMode)网页，正在重新载入当前页面。")
                if self.webView.url != nil {
                    self.webView.reload()
                }
            }
            if !self.autoRunning {
                self.setStatus("设置已保存")
            }
        }
        let navigation = UINavigationController(rootViewController: controller)
        present(navigation, animated: true)
    }

    @objc private func logTapped() {
        let navigation = UINavigationController(rootViewController: LogViewController())
        present(navigation, animated: true)
    }

    // MARK: WebView 回调

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if !autoRunning {
            setStatus("页面加载中…")
        }
        updateNavButtons()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !autoRunning {
            if watchEnabled {
                setStatus("监听中 · 等待考试题目页")
            } else {
                setStatus("页面已加载")
            }
        }
        updateNavButtons()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        log("页面加载失败：\(error.localizedDescription)")
        if !autoRunning {
            setStatus("页面加载失败")
        }
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        log("页面加载失败：\(error.localizedDescription)")
        if !autoRunning {
            setStatus("页面加载失败")
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        log("WebView 进程终止，正在重新加载页面。")
        if autoRunning {
            stopAuto()
        }
        webView.reload()
    }

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        // 学习通有些链接使用 target=_blank，直接在当前 WebView 里打开。
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    @available(iOS 15.0, *)
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        // 有些考试页会要求摄像头/麦克风（如人脸核验），交给系统权限弹窗处理。
        decisionHandler(.grant)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in
            completionHandler()
        })
        presentWhenIdle(alert)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
            completionHandler(false)
        })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(true)
        })
        presentWhenIdle(alert)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = defaultText
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
            completionHandler(nil)
        })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text)
        })
        presentWhenIdle(alert)
    }

    // MARK: 读取当前题目

    private func showCurrentQuestion() async {
        guard let data = await readQuestion() else {
            log("读取当前题失败：页面还没有准备好。")
            showInfo("读取失败", "当前页面还没有准备好，请等待页面加载完成后再试。")
            return
        }
        if nsBool(data["ok"]) != true {
            let message = nsString(data["error"]) ?? "当前页面不是学习通题目页"
            let pageText = nsString(data["pageText"]) ?? ""
            log("读取当前题失败：\(message)")
            showInfo("读取失败", message + (pageText.isEmpty ? "" : "\n\n" + shortText(pageText, 250)))
            return
        }
        let state = (data["state"] as? [String: Any]) ?? [:]
        let qid = nsString(state["qid"]) ?? ""
        let qtype = nsInt(data["qtype"]) ?? -1
        let start = nsInt(state["start"]) ?? -1
        let number = start >= 0 ? start + 1 : 0
        let text = nsString(data["text"]) ?? ""
        log("读取当前题：第 \(number) 题（\(qtypeName(qtype))），题号 \(qid)")
        var lines: [String] = []
        lines.append("第 \(number) 题 ｜ \(qtypeName(qtype)) ｜ 题号ID：\(qid)")
        lines.append("")
        lines.append(shortText(text, 400))
        if let options = data["options"] as? [[String: Any]], !options.isEmpty {
            lines.append("")
            for option in options {
                let label = nsString(option["letter"]) ?? ""
                let optionText = nsString(option["text"]) ?? ""
                lines.append("\(label). \(shortText(optionText, 120))")
            }
        }
        showInfo("当前题目", shortText(lines.joined(separator: "\n"), 900))
    }

    private func showInfo(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        presentWhenIdle(alert)
    }

    /// 有设置页/日志页等弹层时先等待它关闭，避免弹窗被系统丢掉导致页面 JS 卡住。
    private func presentWhenIdle(_ controller: UIViewController) {
        if presentedViewController != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.presentWhenIdle(controller)
            }
            return
        }
        present(controller, animated: true)
    }

    // MARK: JavaScript 桥

    private func evalAsync(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            webView.callAsyncJavaScript(
                body,
                arguments: arguments,
                in: nil,
                in: Self.helperWorld
            ) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: value)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func pause(_ seconds: Double) async -> Bool {
        if seconds <= 0 { return !Task.isCancelled }
        let nanoseconds = UInt64(min(seconds * 1_000_000_000.0, 9_000_000_000_000_000_000.0))
        do {
            try await Task.sleep(nanoseconds: nanoseconds)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    private func pauseUntil(_ date: Date) async -> Bool {
        let seconds = date.timeIntervalSinceNow
        if seconds > 0 {
            return await pause(seconds)
        }
        return !Task.isCancelled
    }

    private func getState(retries: Int = 8, poll: Double = 0.1) async -> [String: Any]? {
        let attempts = max(1, retries)
        for attempt in 0..<attempts {
            if Task.isCancelled { return nil }
            do {
                let result = try await evalAsync(
                    "return window.__cx ? window.__cx.stateJson() : '';"
                )
                if let text = result as? String,
                   !text.isEmpty,
                   let object = parseJSONObject(text) {
                    return object
                }
            } catch {
                // 页面切换中 JS 上下文会消失，等待后重试。
            }
            if attempt < attempts - 1 {
                if !(await pause(poll)) { return nil }
            }
        }
        return nil
    }

    private func readQuestion() async -> [String: Any]? {
        for attempt in 0..<3 {
            if Task.isCancelled { return nil }
            do {
                let result = try await evalAsync("return await window.__cx.readJson();")
                if let text = result as? String, let object = parseJSONObject(text) {
                    return object
                }
            } catch {
                // 页面尚未注入 helper 或正在切换，稍后重试。
            }
            if attempt < 2 {
                if !(await pause(0.25)) { return nil }
            }
        }
        return nil
    }

    private func fillAnswer(qid: String,
                            qtype: Int,
                            answer: String,
                            parts: [String],
                            navigate: Bool,
                            jumpMs: Double) async -> (ok: Bool, error: String) {
        let args: [String: Any] = [
            "qid": qid,
            "qtype": qtype,
            "answer": answer,
            "parts": parts,
            "navigate": navigate,
            "jumpMs": jumpMs
        ]
        do {
            let result = try await evalAsync("return await window.__cx.fill(args);", arguments: ["args": args])
            if let text = result as? String,
               let object = parseJSONObject(text) {
                return (nsBool(object["ok"]) == true, nsString(object["error"]) ?? "")
            }
            return (false, "写入脚本返回的结果解析失败")
        } catch {
            return (false, errorText(error))
        }
    }

    private func setEditor(qid: String, editorId: String, html: String) async -> (ok: Bool, error: String) {
        let args: [String: Any] = ["qid": qid, "editorId": editorId, "html": html]
        do {
            let result = try await evalAsync("return await window.__cx.type(args);", arguments: ["args": args])
            if let text = result as? String, let object = parseJSONObject(text) {
                return (nsBool(object["ok"]) == true, nsString(object["error"]) ?? "")
            }
            return (false, "编辑器脚本返回的结果解析失败")
        } catch {
            return (false, errorText(error))
        }
    }

    private func goNext(ms: Double) async -> Bool {
        do {
            let result = try await evalAsync("return window.__cx.next(ms);", arguments: ["ms": ms])
            if let text = result as? String, let object = parseJSONObject(text) {
                if nsBool(object["ok"]) == true { return true }
                log("跳题失败：\(nsString(object["error"]) ?? "未知错误")")
                return false
            }
            log("跳题失败：脚本返回的结果解析失败")
            return false
        } catch {
            log("跳题失败：\(errorText(error))")
            return false
        }
    }

    // MARK: 页面世界桥

    fileprivate func handlePageBridgeMessage(
        _ message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String else {
            replyHandler(nil, "页面桥参数无效")
            return
        }
        let args = (body["args"] as? [String: Any]) ?? [:]
        switch action {
        case "probe":
            callPageWorld(
                HelperPageBridgeScripts.probe,
                arguments: [:],
                frame: message.frameInfo,
                replyHandler: replyHandler
            )
        case "submit":
            callPageWorld(
                HelperPageBridgeScripts.submit,
                arguments: ["mobile": nsBool(args["mobile"]) == true],
                frame: message.frameInfo,
                replyHandler: replyHandler
            )
        case "next":
            callPageWorld(
                HelperPageBridgeScripts.next,
                arguments: [
                    "mobile": nsBool(args["mobile"]) == true,
                    "nextId": nsString(args["nextId"]) ?? ""
                ],
                frame: message.frameInfo,
                replyHandler: replyHandler
            )
        case "editor":
            callPageWorld(
                HelperPageBridgeScripts.editor,
                arguments: [
                    "editorId": nsString(args["editorId"]) ?? "",
                    "html": nsString(args["html"]) ?? "",
                    "sync": nsBool(args["sync"]) == true
                ],
                frame: message.frameInfo,
                replyHandler: replyHandler
            )
        case "captchaTrust":
            callPageWorld(
                HelperPageBridgeScripts.captchaTrust,
                arguments: [:],
                frame: message.frameInfo,
                replyHandler: replyHandler
            )
        case "captchaSolved":
            notifyHelperCaptchaSolved()
            replyHandler("{\"ok\":true}", nil)
        default:
            replyHandler("{\"ok\":false,\"error\":\"未知页面操作\"}", nil)
        }
    }

    private func callPageWorld(
        _ body: String,
        arguments: [String: Any],
        frame: WKFrameInfo?,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard let webView = webView else {
            replyHandler(nil, "网页尚未创建")
            return
        }
        webView.callAsyncJavaScript(
            body,
            arguments: arguments,
            in: frame,
            in: .page
        ) { result in
            switch result {
            case .success(let value):
                replyHandler(value, nil)
            case .failure(let error):
                replyHandler(nil, errorText(error))
            }
        }
    }

    private func notifyHelperCaptchaSolved() {
        guard let webView = webView else { return }
        webView.callAsyncJavaScript(
            "return window.__cxHelperNativeCaptchaSolved ? window.__cxHelperNativeCaptchaSolved() : JSON.stringify({ ok: false, error: 'no helper' });",
            arguments: [:],
            in: nil,
            in: Self.helperWorld
        ) { [weak self] result in
            if case .failure(let error) = result {
                self?.log("页面桥通知滑块完成失败：\(errorText(error))")
            }
        }
    }

    // MARK: 自动监听

    private func startWatchLoop() {
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                } catch {
                    break
                }
                guard let self = self else { return }
                await self.watchTick()
            }
        }
    }

    private func watchTick() async {
        guard watchEnabled, !autoRunning else { return }
        let now = Date()
        if now.timeIntervalSince(watchLastCheck) < 1.5 { return }
        watchLastCheck = now

        guard let state = await getState(retries: 2, poll: 0.05),
              let qid = nsString(state["qid"]), !qid.isEmpty,
              let url = nsString(state["url"]) else { return }
        let lowerURL = url.lowercased()
        if !lowerURL.contains("chaoxing.com") { return }
        if lowerURL.contains("exam/test/look") || lowerURL.contains("answeredview") { return }
        if (nsString(state["answeredView"]) ?? "0") == "1" { return }
        if (nsString(state["timeOver"]) ?? "") == "true" { return }
        if isCaptchaState(state) { return }

        let signature = examSignature(state)
        if signature.isEmpty { return }
        if watchHandled.contains(signature) { return }
        if now < watchCooldownUntil { return }

        watchHandled.insert(signature)
        log("检测到新的考试题目页，自动开始作答（不会自动交卷）。")
        setStatus("检测到考试题目页，自动开始作答…")
        watchCooldownUntil = Date().addingTimeInterval(2)
        startAuto()
    }

    private func isCaptchaState(_ state: [String: Any]) -> Bool {
        if nsBool(state["captchaPresent"]) == true { return true }
        let title = nsString(state["title"]) ?? ""
        let text = nsString(state["bodyText"]) ?? ""
        let url = nsString(state["url"]) ?? ""
        return title == "提示页面"
            || text.contains("操作异常")
            || text.contains("请输入图片中的验证码")
            || url.contains("processVerify")
    }

    private func examSignature(_ state: [String: Any]) -> String {
        guard let urlText = nsString(state["url"]), let url = URL(string: urlText) else { return "" }
        let host = url.host ?? ""
        let path = url.path
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var query: [String: String] = [:]
        for item in items {
            if query[item.name] == nil {
                query[item.name] = item.value ?? ""
            }
        }
        var parts = [host + path]
        for key in ["courseId", "classId", "tId", "examId", "id", "p"] {
            if let value = query[key], !value.isEmpty {
                parts.append("\(key)=\(value)")
            }
        }
        return parts.joined(separator: "|")
    }

    private func isLastQuestion(_ state: [String: Any]) -> Bool {
        let total = nsInt(state["total"]) ?? 0
        let start = nsInt(state["start"]) ?? -1
        if total > 0 && start >= 0 {
            return start >= total - 1
        }
        return nsBool(state["hasNext"]) == false
    }

    private func stripAnsweredView(_ state: [String: Any]) async -> [String: Any]? {
        guard let urlText = nsString(state["url"]),
              let url = URL(string: urlText),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let items = (components.queryItems ?? []).filter { $0.name != "answeredView" }
        components.queryItems = items.isEmpty ? nil : items
        guard let target = components.url else { return nil }
        webView.load(URLRequest(url: target))

        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if Task.isCancelled { return nil }
            if !(await pause(0.2)) { return nil }
            if let newState = await getState(retries: 2, poll: 0.1),
               let qid = nsString(newState["qid"]), !qid.isEmpty,
               (nsString(newState["answeredView"]) ?? "0") != "1" {
                return newState
            }
        }
        return nil
    }

    private func waitNext(prev: [String: Any], poll: Double) async -> NextWaitResult {
        let previousStart = nsInt(prev["start"]) ?? -1
        var normalDeadline = Date().addingTimeInterval(20)
        var captchaSince: Date?
        while Date() < normalDeadline ||
                (captchaSince != nil && Date().timeIntervalSince(captchaSince!) < 28) {
            if Task.isCancelled { return .stopped }
            if !(await pause(poll)) { return .stopped }
            guard let state = await getState(retries: 2, poll: 0.05) else { continue }
            if isCaptchaState(state) {
                if nsBool(state["captchaPresent"]) == true {
                    // 拼图滑块由页面内的 helper.js 自动完成；验证结束后重试原提交/跳题。
                    if captchaSince == nil { captchaSince = Date() }
                    continue
                }
                return .captcha
            }
            if captchaSince != nil {
                captchaSince = nil
                normalDeadline = max(normalDeadline, Date().addingTimeInterval(10))
            }
            if let qid = nsString(state["qid"]), !qid.isEmpty,
               (nsInt(state["start"]) ?? -999) == previousStart + 1,
               (nsString(state["answeredView"]) ?? "0") != "1" {
                return .ok
            }
        }
        return captchaSince == nil ? .timeout : .captcha
    }

    private func waitCaptchaClear(timeout: Double = 28, poll: Double = 0.4) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { return false }
            if !(await pause(poll)) { return false }
            guard let state = await getState(retries: 2, poll: 0.08) else { continue }
            if !isCaptchaState(state) { return true }
            if nsBool(state["captchaPresent"]) != true { return false }
        }
        return false
    }

    private func waitSave(timeout: Double, poll: Double) async -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { return "" }
            if !(await pause(poll)) { return "" }
            do {
                let result = try await evalAsync(
                    "return window.__cx ? window.__cx.lastSave() : '';"
                )
                if let text = result as? String,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return text
                }
            } catch {
                // 保存后页面可能正在切换，继续轮询。
            }
        }
        return ""
    }

    // MARK: 自动作答

    private func runAuto() async {
        var solved = 0
        var skipped = 0
        var summary = "自动作答结束"
        var lastReason = ""
        var paceStarted: Date?
        var paceTargetTotal = 0.0
        var pacePerQuestion = 0.0
        var paceAnswered = 0
        var paceTotal = 0
        var loopGuard = 0

        let config = ConfigStore.load()
        let preset = SpeedPreset.named(config.speedName)
        let paced = preset.paced

        defer {
            if let started = paceStarted {
                let elapsed = Date().timeIntervalSince(started)
                log(
                    "本轮自动作答用时约 " + String(format: "%.1f", elapsed / 60.0) +
                    " 分钟（计划约 " + String(format: "%.1f", paceTargetTotal / 60.0) + " 分钟）。"
                )
            }
            if lastReason == "captcha" && !currentAutoSig.isEmpty {
                watchHandled.remove(currentAutoSig)
                watchCooldownUntil = Date().addingTimeInterval(8)
            }
            log(
                "\(summary)（实际作答 \(solved) 题，跳过已答 \(skipped) 题）。" +
                "自动作答不会交卷，请在页面中检查后再决定是否交卷。"
            )
            autoRunning = false
            autoTask = nil
            UIApplication.shared.isIdleTimerDisabled = false
            updateButtons()
            setStatus(lastReason == "captcha" ? "等待验证码" : "就绪")
        }

        log("开始自动作答：自测题优先使用网页参考答案，其余题型调用 AI；不会自动交卷。")

        guard var state = await getState(retries: 20, poll: 0.15) else {
            log("当前页面还没有准备好，停止自动作答。")
            summary = "页面未就绪，已停止"
            lastReason = "failed"
            return
        }
        guard let firstQid = nsString(state["qid"]), !firstQid.isEmpty else {
            log("没有找到题目页，请先在页面中进入考试题目页面。")
            summary = "不在题目页，已停止"
            lastReason = "no_page"
            return
        }

        currentAutoSig = examSignature(state)
        if !currentAutoSig.isEmpty {
            watchHandled.insert(currentAutoSig)
        }

        if (nsString(state["answeredView"]) ?? "0") == "1" {
            log("当前是答案查看模式，先切换到正常作答页面。")
            if let switched = await stripAnsweredView(state) {
                state = switched
                currentAutoSig = examSignature(switched)
                if !currentAutoSig.isEmpty {
                    watchHandled.insert(currentAutoSig)
                }
            } else {
                log("切换到作答页面失败，停止自动作答。")
                summary = "答案查看模式切换失败，已停止"
                lastReason = "failed"
                return
            }
        }

        if paced {
            let actualTotal = nsInt(state["total"]) ?? 0
            let assumed = max(1, Int(preset.assumedQuestions))
            paceTotal = actualTotal > 0 ? actualTotal : assumed
            let jitter = preset.targetJitterMinutes
            let targetMinutes = preset.targetMinutes + Double.random(in: -jitter...jitter)
            paceTargetTotal = max(1.0, targetMinutes * 60.0)
            pacePerQuestion = paceTargetTotal / Double(max(1, paceTotal))
            paceStarted = Date()
            let startValue = nsInt(state["start"]) ?? 0
            let currentNumber = startValue >= 0 ? startValue + 1 : 1
            let remaining = max(1, paceTotal - currentNumber + 1)
            log(
                "考试节奏：约 " + String(format: "%.1f", pacePerQuestion) + " 秒/题，" +
                "剩余 \(remaining) 题，预计约 " +
                String(format: "%.1f", pacePerQuestion * Double(remaining) / 60.0) +
                " 分钟（总题数 \(paceTotal)）。"
            )
        }

        while !Task.isCancelled {
            loopGuard += 1
            if loopGuard > 2000 {
                log("循环次数异常，停止自动作答。")
                summary = "循环次数异常，已停止"
                lastReason = "failed"
                return
            }

            guard let current = await getState(retries: 8, poll: 0.12) else {
                log("读取页面状态失败，停止自动作答。")
                summary = "页面状态读取失败，已停止"
                lastReason = "failed"
                return
            }
            state = current

            if isCaptchaState(state) {
                if nsBool(state["captchaPresent"]) == true {
                    log("检测到拼图滑块验证，正在自动处理并重试当前操作…")
                    setStatus("正在自动完成滑块验证…")
                    if await waitCaptchaClear() {
                        continue
                    }
                }
                log("遇到验证码页面，请在页面中手动完成验证，然后重新开启监听或点击“自动答完”继续。")
                summary = "遇到验证码，已停止"
                lastReason = "captcha"
                return
            }

            guard let qid = nsString(state["qid"]), !qid.isEmpty else {
                log("当前页面没有题目，停止自动作答。")
                summary = "不在题目页，已停止"
                lastReason = "no_page"
                return
            }

            let start = nsInt(state["start"]) ?? -1
            let num = start + 1
            let stateQtype = nsInt(state["qtype"]) ?? -1
            let last = isLastQuestion(state)

            if (nsString(state["isAnswered"]) ?? "") == "true" {
                if last {
                    log("第 \(num) 题已经作答，已到最后一题。")
                    _ = await readQuestion()
                    summary = "已到最后一题（已作答），未交卷"
                    lastReason = "completed"
                    return
                }
                log("第 \(num) 题已经作答，跳过。")
                let jumped = await goNext(ms: preset.jumpMs)
                if !jumped {
                    summary = "跳题失败，已停止"
                    lastReason = "failed"
                    return
                }
                let outcome = await waitNext(prev: state, poll: preset.poll)
                switch outcome {
                case .ok:
                    skipped += 1
                    if !paced {
                        if !(await pause(preset.delay)) {
                            summary = "已停止，本次作答 \(solved) 题"
                            lastReason = "stop"
                            return
                        }
                    }
                    continue
                case .captcha:
                    log("遇到验证码页面，请手动完成验证后继续。")
                    summary = "遇到验证码，已停止"
                    lastReason = "captcha"
                    return
                case .stopped:
                    summary = "已停止，本次作答 \(solved) 题"
                    lastReason = "stop"
                    return
                case .timeout:
                    log("当前题已作答，但页面没有跳到下一题。")
                    summary = "已到末尾或等待下一题超时，本次作答 \(solved) 题"
                    lastReason = "timeout"
                    return
                }
            }

            if paced {
                setStatus("第 \(num) 题：读题/思考中…")
            }

            if stateQtype < 0 {
                log("第 \(num) 题没有识别到题型，停止自动作答。")
                _ = await readQuestion()
                summary = "第 \(num) 题题型识别失败，已停止"
                lastReason = "failed"
                return
            }

            let readData = await readQuestion()
            guard let data = readData, nsBool(data["ok"]) == true else {
                let message = nsString(readData?["error"]) ?? "未知错误"
                log("读取题目失败：\(message)")
                summary = "读取题目失败，已停止"
                lastReason = "failed"
                return
            }

            if let readState = data["state"] as? [String: Any],
               let readQid = nsString(readState["qid"]), !readQid.isEmpty,
               readQid != qid {
                log("题号已变化，停止本轮自动作答。")
                summary = "题号已变化，已停止"
                lastReason = "failed"
                return
            }

            let qtype = nsInt(data["qtype"]) ?? stateQtype
            let typeName = displayTypeName(data, qtype: qtype)
            let editors = stringArray(data["editors"])
            let selftest = (nsString(state["selftestMode"]) ?? "") == "1"

            if selftest, let ref = data["ref"] as? [String: Any], nsInt(ref["status"]) == 202 {
                log("获取自测参考答案时出现验证码/操作异常，停止自动作答。")
                summary = "遇到验证码，已停止"
                lastReason = "captcha"
                return
            }

            let needsEditor = !(qtype == 0 || qtype == 1 || qtype == 3)
            if needsEditor && editors.isEmpty {
                log("第 \(num) 题没有找到答题框，停止自动作答。")
                _ = await readQuestion()
                summary = "第 \(num) 题没有答题框，已停止"
                lastReason = "failed"
                return
            }

            var answer = ""
            var rawParts: [String] = []
            var source = ""

            if selftest, let refAnswer = answerFromSelftest(data) {
                answer = refAnswer.answer
                rawParts = refAnswer.parts
                source = "自测答案"
            } else {
                let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if apiKey.isEmpty {
                    log(
                        "第 \(num) 题需要 AI 作答，但还没有配置 API Key。" +
                        "请先在“设置”里填写后，再开启监听或点击“自动答完”。"
                    )
                    _ = await readQuestion()
                    summary = "停在需要 AI 的题目（第 \(num) 题），本次未交卷"
                    lastReason = "need_ai"
                    return
                }

                do {
                    var success = false
                    var lastFormatError: Error?
                    for attempt in 0..<2 {
                        if Task.isCancelled {
                            summary = "已停止，本次作答 \(solved) 题"
                            lastReason = "stop"
                            return
                        }
                        let extra = attempt == 0 ? "" : (
                            "上次输出格式不符合要求。请只输出答案正文，严格遵守格式：" +
                            "单选只输出一个字母；多选只输出若干字母；判断只输出“对”或“错”；" +
                            "多空/多小问按顺序作答，每两段之间单独一行 ---。"
                        )
                        setStatus("第 \(num) 题正在请求 AI 生成答案…")
                        log("第 \(num) 题（\(typeName)）正在调用 AI 生成答案…")

                        let aiText = try await callAI(config: config, data: data, extra: extra)

                        do {
                            let formatted = try formatAIAnswer(
                                qtype: qtype, text: aiText, editorCount: editors.count
                            )
                            answer = formatted.answer
                            rawParts = formatted.parts
                            source = "AI"
                            success = true
                            break
                        } catch {
                            lastFormatError = error
                            log("第 \(num) 题 AI 答案格式异常（第 \(attempt + 1) 次）：\(errorText(error))")
                            if attempt == 0 {
                                if !(await pause(preset.retry)) {
                                    summary = "已停止，本次作答 \(solved) 题"
                                    lastReason = "stop"
                                    return
                                }
                            } else {
                                throw error
                            }
                        }
                    }
                    if !success {
                        throw lastFormatError ?? HelperFailure.message("AI 未能生成可用答案")
                    }
                } catch {
                    log("第 \(num) 题生成答案失败：\(errorText(error))")
                    _ = await readQuestion()
                    summary = "第 \(num) 题答案生成失败，已停止"
                    lastReason = "failed"
                    return
                }
            }

            var parts: [String] = []
            if qtype == 2 {
                parts = rawParts
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            } else if needsEditor {
                parts = rawParts
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .map { textToHTML($0) }
            }

            if Task.isCancelled {
                summary = "已停止，本次作答 \(solved) 题"
                lastReason = "stop"
                return
            }

            var actionJumpMs = preset.jumpMs
            if paced {
                let sequence = Double(paceAnswered + 1)
                var targetFinish = (paceStarted ?? Date()).addingTimeInterval(sequence * pacePerQuestion)
                if !last {
                    targetFinish.addTimeInterval(Double.random(in: -0.12...0.12) * pacePerQuestion)
                }
                actionJumpMs = Double.random(in: 450.0...1000.0)

                var typedOK = false
                if needsEditor && qtype != 2 && preset.typing && !editors.isEmpty {
                    typedOK = await typeSubjectiveAnswer(
                        qid: qid,
                        editors: editors,
                        rawParts: rawParts,
                        targetFinish: targetFinish,
                        label: "第 \(num) 题："
                    )
                    if !typedOK && Task.isCancelled {
                        summary = "已停止，本次作答 \(solved) 题"
                        lastReason = "stop"
                        return
                    }
                    if !typedOK {
                        log("第 \(num) 题模拟打字未完成，改为直接填入最终答案。")
                    }
                }
                if !typedOK {
                    if !(await pauseUntil(targetFinish.addingTimeInterval(-0.35))) {
                        summary = "已停止，本次作答 \(solved) 题"
                        lastReason = "stop"
                        return
                    }
                    setStatus("第 \(num) 题：开始作答…")
                }
            }

            let fillResult = await fillAnswer(
                qid: qid,
                qtype: qtype,
                answer: answer,
                parts: parts,
                navigate: !last,
                jumpMs: actionJumpMs
            )
            if !fillResult.ok {
                log("第 \(num) 题写入失败：\(fillResult.error.isEmpty ? "未知错误" : fillResult.error)")
                summary = "写入失败，已停止"
                lastReason = "failed"
                return
            }

            if !last {
                let outcome = await waitNext(prev: state, poll: preset.poll)
                switch outcome {
                case .ok:
                    break
                case .captcha:
                    log("作答后遇到验证码页面，请手动完成验证后继续。")
                    summary = "遇到验证码，本次作答 \(solved) 题"
                    lastReason = "captcha"
                    return
                case .stopped:
                    summary = "已停止，本次作答 \(solved) 题"
                    lastReason = "stop"
                    return
                case .timeout:
                    log("第 \(num) 题已发送答案，但等待下一题超时。请在页面中确认状态。")
                    summary = "下一题等待超时，本次作答 \(solved) 题"
                    lastReason = "timeout"
                    return
                }
            } else {
                let saved = await waitSave(timeout: 35.0, poll: preset.poll)
                if saved.isEmpty {
                    log("最后一题已发送保存请求，但没有收到保存返回；请在页面中确认。")
                } else {
                    log("最后一题已保存（保存返回：\(shortText(saved, 80))）。")
                }
            }

            solved += 1
            if paced {
                paceAnswered += 1
            }
            let answerShow: String
            if qtype == 0 || qtype == 1 || qtype == 3 {
                answerShow = answer
            } else {
                answerShow = rawParts.joined(separator: "；")
            }
            log(
                "第 \(num) 题（\(typeName)，\(source)）已作答：" +
                shortText(answerShow, 160)
            )

            if last {
                if !(await pause(preset.settle)) {
                    summary = "已停止，本次作答 \(solved) 题"
                    lastReason = "stop"
                    return
                }
                _ = await readQuestion()
                summary = "已完成到最后一题（第 \(num) 题），本次作答 \(solved) 题，未交卷"
                lastReason = "completed"
                return
            }

            if !paced {
                if !(await pause(preset.delay)) {
                    summary = "已停止，本次作答 \(solved) 题"
                    lastReason = "stop"
                    return
                }
            }
        }

        summary = "已停止，本次作答 \(solved) 题"
        lastReason = "stop"
    }

    // MARK: 答案生成

    private func answerFromSelftest(_ data: [String: Any]) -> GeneratedAnswer? {
        let qtype = nsInt(data["qtype"]) ?? -1
        guard let ref = data["ref"] as? [String: Any] else { return nil }
        if let refError = nsString(ref["error"]), !refError.isEmpty { return nil }
        if let status = nsInt(ref["status"]), status != 200 { return nil }

        let correct = (nsString(ref["correct"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let judge = (nsString(ref["judge"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let list = stringArray(ref["list"])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let editors = stringArray(data["editors"])

        do {
            if qtype == 0 || qtype == 1 {
                guard !correct.isEmpty else { return nil }
                return GeneratedAnswer(answer: try normalizeObjective(qtype: qtype, text: correct), parts: [])
            }
            if qtype == 3 {
                if judge == "true" || judge == "false" {
                    return GeneratedAnswer(answer: judge, parts: [])
                }
                if !correct.isEmpty {
                    return GeneratedAnswer(answer: try normalizeJudge(correct), parts: [])
                }
                return nil
            }
            if qtype == 2 {
                let count = editors.count
                if !list.isEmpty && count > 0 && list.count == count {
                    return GeneratedAnswer(answer: "", parts: list)
                }
                return nil
            }
            if qtype > 0 {
                let count = editors.count
                guard !correct.isEmpty, count > 0 else { return nil }
                if count == 1 {
                    return GeneratedAnswer(answer: "", parts: [correct])
                }
                if let split = try? splitParts(correct, expected: count) {
                    return GeneratedAnswer(answer: "", parts: split)
                }
                return nil
            }
        } catch {
            return nil
        }
        return nil
    }

    private func formatAIAnswer(qtype: Int, text: String, editorCount: Int) throws -> GeneratedAnswer {
        if qtype == 0 || qtype == 1 {
            return GeneratedAnswer(answer: try normalizeObjective(qtype: qtype, text: text), parts: [])
        }
        if qtype == 3 {
            return GeneratedAnswer(answer: try normalizeJudge(text), parts: [])
        }
        let count = max(1, editorCount)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts: [String]
        if count > 1 {
            parts = try splitParts(trimmed, expected: count)
        } else {
            guard !trimmed.isEmpty else {
                throw HelperFailure.message("答案为空")
            }
            parts = [trimmed]
        }
        if parts.isEmpty || parts.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw HelperFailure.message("存在空答案段")
        }
        return GeneratedAnswer(answer: "", parts: parts)
    }

    private func normalizeJudge(_ text: String) throws -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["对", "正确", "true", "t", "√", "是"].contains(value) { return "true" }
        if ["错", "错误", "false", "f", "×", "否"].contains(value) { return "false" }
        throw HelperFailure.message("判断题答案请填“对”或“错”")
    }

    private func normalizeObjective(qtype: Int, text: String) throws -> String {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            throw HelperFailure.message("答案为空")
        }
        let letters = raw.filter { $0.isASCII && $0.isLetter }
        if qtype == 0 {
            guard let first = letters.first else {
                throw HelperFailure.message("单选题答案请填选项字母，例如 A")
            }
            return String(first).uppercased()
        }
        if qtype == 1 {
            guard !letters.isEmpty else {
                throw HelperFailure.message("多选题答案请填选项字母，例如 ACD")
            }
            return String(Set(letters.map { Character(String($0).uppercased()) }).sorted())
        }
        if qtype == 3 {
            return try normalizeJudge(raw)
        }
        throw HelperFailure.message("未知客观题题型")
    }

    private func splitParts(_ text: String, expected: Int) throws -> [String] {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if expected <= 1 {
            guard !raw.isEmpty else { throw HelperFailure.message("答案为空") }
            return [raw]
        }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var parts: [String] = []
        var current: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                parts.append(
                    current.joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                )
                current.removeAll()
            } else {
                current.append(line)
            }
        }
        parts.append(
            current.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard parts.count == expected else {
            throw HelperFailure.message(
                "需要 \(expected) 段答案（多个空/小问请用单独一行 --- 分隔），当前是 \(parts.count) 段"
            )
        }
        if parts.contains(where: { $0.isEmpty }) {
            throw HelperFailure.message("存在空答案段")
        }
        return parts
    }

    private func textToHTML(_ text: String) -> String {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return "" }
        if raw.range(
            of: "<\\s*(p|div|br|ul|ol|li|h[1-6])\\b",
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return raw
        }
        let regex = try? NSRegularExpression(pattern: "\\n\\s*\\n")
        let ns = raw as NSString
        var paragraphs: [String] = []
        var cursor = 0
        if let matches = regex?.matches(in: raw, options: [], range: NSRange(location: 0, length: ns.length)) {
            for match in matches {
                let range = NSRange(location: cursor, length: match.range.location - cursor)
                paragraphs.append(ns.substring(with: range))
                cursor = match.range.location + match.range.length
            }
        }
        paragraphs.append(ns.substring(from: cursor))

        var html = ""
        for paragraph in paragraphs {
            let escaped = escapeHTML(paragraph.trimmingCharacters(in: .whitespacesAndNewlines))
            let lines = escaped.components(separatedBy: .newlines).joined(separator: "<br>")
            html += "<p>\(lines)</p>"
        }
        return html
    }

    private func escapeHTML(_ text: String) -> String {
        return text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#x27;")
    }

    private func callAI(config: AppConfig, data: [String: Any], extra: String) async throws -> String {
        let prompt = buildAIPrompt(data: data, extra: extra)
        let qtype = nsInt(data["qtype"]) ?? -1
        let isSubjective = !(qtype == 0 || qtype == 1 || qtype == 2 || qtype == 3)
        let systemText: String
        if isSubjective && config.subjectiveCasual {
            systemText =
                "你是一名普通大学生，正在随手完成考试题。请根据题目给出可直接填写的答案。" +
                "要求：中文作答；主观题用自然、口语化的学生口吻，篇幅短一些，只挑最核心的一两个要点写，" +
                "不要分点罗列，不要像标准答案、教材或范文那样面面俱到，不要堆砌术语；" +
                "可以带一点个人语气（如“我觉得”“其实”），但不要说自己不会，也不要解释作答原因。" +
                "只输出答案正文。如果有多个小问，请按顺序作答，并且每两问之间单独一行输出 ---。"
        } else {
            systemText =
                "你是一名严谨、博学的中国大学课程答题助手。请根据题目给出可直接填写的答案。" +
                "要求：中文作答；观点准确，覆盖采分点；只输出答案正文，不输出多余说明。" +
                "如果题目有多个空或多个小问，请按顺序作答，并且每两问之间单独一行输出 ---。"
        }

        guard let url = URL(string: config.apiUrl),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw HelperFailure.message("接口地址格式不正确")
        }
        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw HelperFailure.message("尚未配置 API Key")
        }

        let messages: [[String: Any]] = [
            ["role": "system", "content": systemText],
            ["role": "user", "content": prompt]
        ]
        let body: [String: Any] = [
            "model": config.model,
            "messages": messages,
            "temperature": 0.2,
            "stream": false
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (responseData, response) = try await dataTask(request: request)
        guard let HTTPResponse = response as? HTTPURLResponse else {
            throw HelperFailure.message("AI 接口没有返回 HTTP 响应")
        }
        guard (200..<300).contains(HTTPResponse.statusCode) else {
            let bodyText = String(data: responseData, encoding: .utf8) ?? ""
            var message = "AI 接口 HTTP \(HTTPResponse.statusCode)"
            if let object = parseJSONObject(bodyText),
               let errorObject = object["error"] as? [String: Any],
               let detail = nsString(errorObject["message"]), !detail.isEmpty {
                message += "：" + shortText(detail, 300)
            } else if !bodyText.isEmpty {
                message += "：" + shortText(bodyText, 300)
            }
            throw HelperFailure.message(message)
        }
        guard let object = try JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let first = choices.first,
              let messageObject = first["message"] as? [String: Any],
              let content = messageObject["content"] as? String else {
            throw HelperFailure.message("AI 返回格式异常，没有找到 choices[0].message.content")
        }
        let answer = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else {
            throw HelperFailure.message("AI 返回了空答案")
        }
        return answer
    }

    private func dataTask(request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), Error>) in
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data = data, let response = response else {
                    continuation.resume(throwing: HelperFailure.message("AI 接口没有返回数据"))
                    return
                }
                continuation.resume(returning: (data, response))
            }
            task.resume()
        }
    }

    private func buildAIPrompt(data: [String: Any], extra: String) -> String {
        let qtype = nsInt(data["qtype"]) ?? -1
        let editors = stringArray(data["editors"])
        let casual = !(qtype == 0 || qtype == 1 || qtype == 2 || qtype == 3)
        let count = (qtype == 0 || qtype == 1 || qtype == 3) ? 1 : editors.count
        let typeName = displayTypeName(data, qtype: qtype)

        var lines: [String] = []
        lines.append("题型：" + typeName)
        if qtype == 0 || qtype == 1 {
            lines.append("只输出选项字母，例如 A 或 ABCD。")
        } else if qtype == 3 {
            lines.append("只输出“对”或“错”。")
        } else if qtype == 2 {
            lines.append("填空题，共 \(count) 个空。只输出每个空的答案；多个空之间每两空单独一行 ---。")
        } else if count > 1 {
            if casual {
                lines.append("本题有 \(count) 个小问，请按顺序分别给出答案，每两问之间单独一行 ---。")
            } else {
                lines.append("本题有 \(count) 个空/小问，请按顺序分别给出答案，每两问之间单独一行 ---。")
            }
        } else if casual {
            lines.append("主观题请用普通学生随口作答的口吻，简短回答即可，不必面面俱到。")
        } else if !(qtype == 0 || qtype == 1 || qtype == 2 || qtype == 3) {
            lines.append("主观题请分点作答，写清要点，必要时可以分段。")
        }
        if casual {
            lines.append("口吻要求：简短、自然、口语化，不要分点，不要像教材或标准答案。")
        }
        lines.append("")
        lines.append("【题目】")
        lines.append(nsString(data["text"]) ?? "")
        if let options = data["options"] as? [[String: Any]], !options.isEmpty {
            lines.append("")
            lines.append("【选项】")
            for option in options {
                lines.append(nsString(option["text"]) ?? "")
            }
        }
        if let ref = data["ref"] as? [String: Any],
           (nsString(ref["error"]) ?? "").isEmpty {
            var refText = nsString(ref["correct"]) ?? ""
            let list = stringArray(ref["list"])
            if !list.isEmpty {
                refText = list.enumerated().map { index, value in
                    "第\(index + 1)空：\(value)"
                }.joined(separator: "\n")
            }
            if !refText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("")
                lines.append("【可参考的自测答案】")
                lines.append(shortText(refText, 4000))
            }
        }
        if !extra.isEmpty {
            lines.append("")
            lines.append(extra)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: 模拟逐字输入

    private func typeSubjectiveAnswer(qid: String,
                                      editors: [String],
                                      rawParts: [String],
                                      targetFinish: Date,
                                      label: String) async -> Bool {
        guard !editors.isEmpty, editors.count == rawParts.count else { return false }

        var events: [TypingEvent] = []
        let punctuation = CharacterSet(charactersIn: "，。！？；：,.!?;:")
        for (partIndex, text) in rawParts.enumerated() {
            let characters = Array(text)
            var cursor = 0
            var shown = ""
            while cursor < characters.count {
                let roll = Int.random(in: 0..<10)
                let chunkSize = roll < 2 ? 1 : (roll < 7 ? 2 : 3)
                let end = min(characters.count, cursor + chunkSize)
                let chunk = String(characters[cursor..<end])
                cursor = end
                shown += chunk

                var delay = Double.random(in: 0.50...0.95)
                if chunk.unicodeScalars.contains(where: { punctuation.contains($0) }) {
                    delay += Double.random(in: 0.25...0.65)
                }
                if chunk.contains("\n") {
                    delay += Double.random(in: 0.30...0.80)
                }
                events.append(
                    TypingEvent(part: partIndex, html: textToHTML(shown), delay: delay)
                )
            }
            if partIndex != rawParts.count - 1 {
                events.append(
                    TypingEvent(part: partIndex, html: nil, delay: Double.random(in: 0.6...1.3))
                )
            }
        }

        let planSeconds = events.reduce(0.0) { $0 + $1.delay }
        let buffer = Double.random(in: 0.35...0.8)
        let startAt = targetFinish.addingTimeInterval(-planSeconds - buffer)
        let now = Date()
        if startAt > now {
            if !(await pauseUntil(startAt)) { return false }
        } else {
            let seconds = min(
                Double.random(in: 0.6...1.2),
                max(0.0, targetFinish.timeIntervalSince(now) - 0.2)
            )
            if seconds > 0 {
                if !(await pause(seconds)) { return false }
            }
        }

        if Task.isCancelled { return false }
        setStatus("\(label)正在逐字录入答案…")

        for editor in editors {
            let cleared = await setEditor(qid: qid, editorId: editor, html: "")
            if !cleared.ok {
                log("清空答题框失败：\(cleared.error.isEmpty ? "未知错误" : cleared.error)")
                return false
            }
        }

        for event in events {
            if Task.isCancelled { return false }
            if let html = event.html {
                guard event.part >= 0, event.part < editors.count else { return false }
                let result = await setEditor(
                    qid: qid, editorId: editors[event.part], html: html
                )
                if !result.ok {
                    log("模拟打字失败：\(result.error.isEmpty ? "未知错误" : result.error)")
                    return false
                }
            }
            if !(await pause(event.delay)) { return false }
        }
        return true
    }
}

// MARK: - App 入口

final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = HelperViewController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}

_ = UIApplicationMain(
    CommandLine.argc,
    CommandLine.unsafeArgv,
    nil,
    NSStringFromClass(AppDelegate.self)
)
