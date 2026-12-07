import Foundation

/// ~/Library/Application Support/KallioVoice/settings.json の中身。
/// 項目が欠けていても既定値で補う。
struct Settings: Codable, Sendable {
    enum Activation: String, Codable, Sendable {
        case toggle  // 押すたびに開始・停止
        case hold    // 押している間だけ録音
    }

    var activation: Activation = .toggle
    /// key には通常のキー（"space" など）か、修飾キー単体（"rightcommand" など）を書ける。
    var normalHotKey = HotKeySpec(key: "rightcommand", modifiers: [])
    var emailHotKey = HotKeySpec(key: "rightcommand", modifiers: ["shift"])
    /// 入力デバイス名の一部（例: "MacBook Air"）。空ならシステムの既定。
    var inputDevice = ""
    /// 貼り付け後にクリップボードを元に戻す。
    var restoreClipboard = true
    /// 言い直し（「いや」「じゃなくて」など）を、端末内の LLM で清書する。
    var refineCorrections = true
    /// 通常モードで LLM を待つ上限（超えたら整形前のテキストを貼る）。
    var llmTimeoutMs = 800
    /// この語が含まれるときだけ LLM を通す。
    var correctionWords = CorrectionDetector.defaultWords
    /// 録音開始時に画面の英字語を拾い、読みの近いカタカナを置き換える（ScreenTerms + PhoneticMatcher）。
    var screenTerms = true
    /// 語を拾う範囲。all：すべてのディスプレイの見えている窓、front：前面アプリのフォーカス中の窓だけ。
    var screenTermsScope = ScreenTerms.Scope.all
    /// アクセシビリティで取れない文字を、画面の OCR（Vision、端末内）で補う。画面収録の許可が無ければ使わない。
    var screenOCR = true
    /// 認識の方式（hybrid〔既定〕/ speech / speechFast / dictation）。設定画面には出さない（開発用）。
    var recognizer = Recognizer.hybrid
    /// Mac にログインしたときに自動で起動する（SMAppService でログイン項目に登録する）。
    var launchAtLogin = true
    /// 清書に使うモデル。空なら Apple のモデル（Foundation Models）、ファイル名なら Models フォルダの .gguf（llama.cpp）。
    var llmModel = ""
    /// 試験中：言い直しの無い文も LLM で整える（明らかな聞き間違いと句読点だけ）。設定画面には出さない。
    var refineAlways = false
    /// .gguf のモデルを、この分数だけ使わなければ外してメモリを返す（0 なら外さない）。外している間は Apple のモデルで清書する。
    var llmIdleUnloadMinutes = 10
    /// 試験中：録音中に、続きがある文の清書を先に始める（既定はオン）。
    var refinePrefetch = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        activation = try c.decodeIfPresent(Activation.self, forKey: .activation) ?? d.activation
        normalHotKey = try c.decodeIfPresent(HotKeySpec.self, forKey: .normalHotKey) ?? d.normalHotKey
        emailHotKey = try c.decodeIfPresent(HotKeySpec.self, forKey: .emailHotKey) ?? d.emailHotKey
        inputDevice = try c.decodeIfPresent(String.self, forKey: .inputDevice) ?? d.inputDevice
        restoreClipboard = try c.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? d.restoreClipboard
        refineCorrections = try c.decodeIfPresent(Bool.self, forKey: .refineCorrections) ?? d.refineCorrections
        llmTimeoutMs = try c.decodeIfPresent(Int.self, forKey: .llmTimeoutMs) ?? d.llmTimeoutMs
        correctionWords = try c.decodeIfPresent([String].self, forKey: .correctionWords) ?? d.correctionWords
        screenTerms = try c.decodeIfPresent(Bool.self, forKey: .screenTerms) ?? d.screenTerms
        screenTermsScope = try c.decodeIfPresent(ScreenTerms.Scope.self, forKey: .screenTermsScope) ?? d.screenTermsScope
        screenOCR = try c.decodeIfPresent(Bool.self, forKey: .screenOCR) ?? d.screenOCR
        recognizer = try c.decodeIfPresent(Recognizer.self, forKey: .recognizer) ?? d.recognizer
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        llmModel = try c.decodeIfPresent(String.self, forKey: .llmModel) ?? d.llmModel
        refineAlways = try c.decodeIfPresent(Bool.self, forKey: .refineAlways) ?? d.refineAlways
        llmIdleUnloadMinutes = try c.decodeIfPresent(Int.self, forKey: .llmIdleUnloadMinutes) ?? d.llmIdleUnloadMinutes
        refinePrefetch = try c.decodeIfPresent(Bool.self, forKey: .refinePrefetch) ?? d.refinePrefetch
    }

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KallioVoice", isDirectory: true)
    }
    static var fileURL: URL { directory.appendingPathComponent("settings.json") }

    /// 書き出す（メニューから設定を変えたとき）。
    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { try enc.encode(self).write(to: Self.fileURL) }
        catch { AppLog.write("settings.json の書き込みに失敗: \(error)") }
    }

    /// 読み込む。ファイルが無ければ既定値で作る。
    static func load() -> Settings {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: fileURL) {
            do { return try JSONDecoder().decode(Settings.self, from: data) }
            catch { AppLog.write("settings.json の読み込みに失敗: \(error)") }
            return Settings()
        }
        let s = Settings()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(s).write(to: fileURL)
        return s
    }
}

struct HotKeySpec: Codable, Sendable, CustomStringConvertible {
    var key: String
    var modifiers: [String]
    var description: String { (modifiers + [key]).joined(separator: "+") }
}

/// ~/Library/Application Support/KallioVoice/app.log に追記する（認識したテキストは書かない）。
enum AppLog {
    static func write(_ line: String) {
        append("\(ISO8601DateFormatter().string(from: Date())) \(line)\n", to: "app.log")
    }

    static func append(_ text: String, to name: String) {
        let url = Settings.directory.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: Settings.directory, withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
