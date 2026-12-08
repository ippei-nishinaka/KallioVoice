import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 設定画面。マイク、言い直しの清書、画面の言葉に表記をそろえる、辞書（よみがな・言葉）を見て直せる。
/// 「保存」で settings.json と dictionary.json に書き、アプリに読み直させる。
@MainActor
final class SettingsWindow {
    private var window: NSWindow?
    /// 保存した後に呼ぶ（AppDelegate が設定を読み直す）。
    var onSave: (() -> Void)?
    /// ショートカットを記録している間 true（AppDelegate が今のホットキーを止める）。
    var onRecordingShortcut: ((Bool) -> Void)?

    func show() {
        let view = SettingsView(settings: Settings.load(), dictionary: PostProcessor.loadDictionary(),
                                devices: AudioDevices.inputDevices().map(\.name), models: LlamaModel.available(),
                                onRecording: { [weak self] on in self?.onRecordingShortcut?(on) }) { [weak self] s, d in
            s.save()
            Self.saveDictionary(d)
            AppLog.write("設定画面で保存（辞書 \(d.words.count)語）")
            self?.onSave?()
            self?.window?.close()
        } onCancel: { [weak self] in
            self?.window?.close()
        }
        let w = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "KallioVoice の設定"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: view)
        if window == nil { w.center() }
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// 言葉（words）だけを書き換える。以前の形式の hints・replace は、そのまま残す。
    static func saveDictionary(_ d: PostProcessor.Dictionary) {
        var current = PostProcessor.loadDictionary()
        current.words = d.words
        PostProcessor.save(current)
    }
}

private struct SettingsView: View {
    @State var settings: Settings
    @State private var words: [Row]
    let devices: [String]
    let models: [String]
    let onRecording: (Bool) -> Void
    let onSave: (Settings, PostProcessor.Dictionary) -> Void
    let onCancel: () -> Void

    struct Row: Identifiable { let id = UUID(); var reading: String; var word: String }
    @State private var confirmClear = false
    @State private var clearedMessage: String?

    init(settings: Settings, dictionary: PostProcessor.Dictionary, devices: [String], models: [String], onRecording: @escaping (Bool) -> Void,
         onSave: @escaping (Settings, PostProcessor.Dictionary) -> Void, onCancel: @escaping () -> Void) {
        _settings = State(initialValue: settings)
        _words = State(initialValue: dictionary.words.map { Row(reading: $0.reading, word: $0.word) })
        self.devices = devices
        self.models = models
        self.onRecording = onRecording
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ShortcutRecorder(title: "音声入力の開始・停止", spec: $settings.normalHotKey, onRecording: onRecording)
                    ShortcutRecorder(title: "メール・チャット返信", spec: $settings.emailHotKey, onRecording: onRecording)
                    if sameShortcut {
                        Text("2つのショートカットが同じです。別のキーにしてください。").font(.caption).foregroundStyle(.red)
                    }
                } header: {
                    Text("ショートカット")
                } footer: {
                    Text("「変更…」を押してから、使いたいキーを押します。右Command のような修飾キー1つだけ（他のキーを挟まずに押して離す）、Shift を押しながら右Command のような修飾キーの組み合わせ、Option＋Space のような組み合わせを使えます。Esc でやめます。メール・チャット返信は、選んでいる文（メールやチャットのやり取り）と話した要点から返信文を作ります。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("名乗り")
                        TextEditor(text: $settings.emailIntro)
                            .font(.body)
                            .frame(minHeight: 50)
                            .overlay(alignment: .topLeading) { Placeholder(show: settings.emailIntro.isEmpty, text: "例：株式会社〇〇の山田です。") }
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("署名")
                        TextEditor(text: $settings.emailSignature)
                            .font(.body)
                            .frame(minHeight: 90)
                            .overlay(alignment: .topLeading) {
                                Placeholder(show: settings.emailSignature.isEmpty,
                                            text: "例：\n――――――――――\n山田 太郎\n株式会社〇〇 営業部\nyamada@example.com\n03-0000-0000")
                            }
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                    }
                } header: {
                    Text("メール返信")
                } footer: {
                    Text("名乗り（例：株式会社〇〇の山田です。）は、返信文の冒頭の挨拶（お世話になっております。）の直後に入ります。署名は、返信文の最後にそのまま付けます（LLM には書かせません）。チャット返信には付けません。空にすると入れません。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("一般") {
                    Toggle("Mac にログインしたときに自動で起動する", isOn: $settings.launchAtLogin)
                }
                Section("マイク") {
                    Picker("マイク", selection: $settings.inputDevice) {
                        Text("システムの既定").tag("")
                        ForEach(devices, id: \.self) { Text($0).tag($0) }
                        if !settings.inputDevice.isEmpty && !devices.contains(settings.inputDevice) {
                            Text("\(settings.inputDevice)（見つからない）").tag(settings.inputDevice)
                        }
                    }
                }
                Section {
                    Picker("清書に使うモデル", selection: $settings.llmModel) {
                        Text("Apple（端末内の Foundation Models）").tag("")
                        ForEach(models, id: \.self) { m in
                            if LlamaModel.isExcluded(m) { Text("\(m)（使わない設定のモデル）").tag(m).disabled(true) }
                            else { Text(m).tag(m) }
                        }
                        if !settings.llmModel.isEmpty && !models.contains(settings.llmModel) {
                            Text("\(settings.llmModel)（見つからない）").tag(settings.llmModel)
                        }
                    }
                    Button("Models フォルダを開く") {
                        try? FileManager.default.createDirectory(at: LlamaModel.directory, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(LlamaModel.directory)
                    }
                } header: {
                    Text("モデル")
                } footer: {
                    Text("言い直しの清書に使うモデルです。モデルのファイル（.gguf）を Models フォルダに置くと、ここで選べます。すべて端末内で動きます。大きいモデルほど清書は賢くなりますが、遅くなりメモリを使います。中国系のモデル（Qwen など）は使えない設定にしています。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("仕上げ") {
                    Toggle("言い直しを清書する（「いや」「じゃなくて」などがあるときだけ、端末内の LLM を使う）", isOn: $settings.refineCorrections)
                    Toggle("画面の言葉に表記をそろえる（英字語・固有名詞など。読みが同じか近い語を、画面に出ている書き方に直す）", isOn: $settings.screenTerms)
                }
                Section {
                    ForEach($words) { $r in
                        HStack {
                            TextField("よみがな", text: $r.reading, prompt: Text("さーびすなう"))
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            TextField("言葉", text: $r.word, prompt: Text("ServiceNow"))
                            Button { words.removeAll { $0.id == r.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("語を追加") { words.append(Row(reading: "", word: "")) }
                } header: {
                    Text("辞書")
                } footer: {
                    Text("よみがなで聞き取れた語を、言葉に置き換えます。読みが少し崩れていても、近ければ直します。音声入力のあとに手で直した語も、登録するとここに入ります。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Toggle("デバッグモード（音声と詳細なログを残す）", isOn: $settings.debugMode)
                    HStack {
                        Button("ログと録音を消す…") { confirmClear = true }
                        Button("フォルダを開く") { NSWorkspace.shared.open(Settings.directory) }
                        if let clearedMessage { Text(clearedMessage).font(.caption).foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("高度な設定")
                } footer: {
                    Text("デバッグモードがオンのあいだ、音声入力の音声（recordings フォルダ）と、認識した文・整えた文・LLM の答え（debug.log）を、この Mac の中だけに残します。不具合を調べるためのもので、外には送りません。「ログと録音を消す」は app.log・debug.log・latency.jsonl・test.log と録音を消します（テスト用の正解付きの録音は残します）。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .confirmationDialog("ログと録音を消しますか？", isPresented: $confirmClear) {
                Button("消す", role: .destructive) {
                    let n = LogFiles.clear()
                    AppLog.write("ログと録音を消した（\(n)ファイル）")
                    clearedMessage = "\(n)個のファイルを消しました"
                }
            } message: {
                Text("app.log・debug.log・latency.jsonl・test.log と、デバッグモードで残した録音を消します。元には戻せません。")
            }
            Divider()
            HStack {
                Spacer()
                Button("キャンセル", action: onCancel).keyboardShortcut(.cancelAction)
                Button("保存") { onSave(settings, dictionary) }.keyboardShortcut(.defaultAction).disabled(sameShortcut)
            }
            .padding(12)
        }
        .frame(minWidth: 520, minHeight: 560)
    }

    private var sameShortcut: Bool {
        settings.normalHotKey.key.lowercased() == settings.emailHotKey.key.lowercased()
            && Set(settings.normalHotKey.modifiers.map { $0.lowercased() }) == Set(settings.emailHotKey.modifiers.map { $0.lowercased() })
    }

    private var dictionary: PostProcessor.Dictionary {
        var d = PostProcessor.Dictionary()
        var seen = Set<PostProcessor.Dictionary.Word>()
        for r in words {
            let reading = Kana.hiragana(r.reading.trimmingCharacters(in: .whitespaces))
            let word = r.word.trimmingCharacters(in: .whitespaces)
            let w = PostProcessor.Dictionary.Word(reading: reading, word: word)
            if !reading.isEmpty && !word.isEmpty && seen.insert(w).inserted { d.words.append(w) }
        }
        return d
    }
}

/// ショートカットを記録する欄。押されたキーを HotKeySpec にする（修飾キー単体、または修飾キー＋キー）。
private struct ShortcutRecorder: View {
    let title: String
    @Binding var spec: HotKeySpec
    let onRecording: (Bool) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    /// 修飾キーだけの候補（押してから、他のキーを挟まずに離したら確定）。最後に押した修飾キーがキー、先に押していたものが修飾キー
    /// （Shift を押したまま右Command → 「Shift＋右Command」）。
    @State private var pendingModifier: String?
    @State private var pendingOthers: [String] = []

    var body: some View {
        LabeledContent(title) {
            HStack {
                Text(recording ? "キーを押してください…" : Self.name(spec))
                    .foregroundStyle(recording ? .secondary : .primary)
                Button(recording ? "やめる" : "変更…") { recording ? stop() : start() }
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        pendingModifier = nil
        onRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            onMain { handle(e) }
            return nil  // 記録中のキーは画面のほかの部分に渡さない
        }
    }

    private func stop() {
        guard recording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        pendingModifier = nil
        onRecording(false)
    }

    private func handle(_ e: NSEvent) {
        if e.type == .keyDown {
            pendingModifier = nil
            if Int(e.keyCode) == kVK_Escape { stop(); return }
            guard let key = HotKeyManager.keyCodes.first(where: { $0.value == UInt32(e.keyCode) && $0.key != "esc" })?.key
            else { NSSound.beep(); return }
            let mods = Self.modifierNames(e.modifierFlags)
            // 修飾キーなしで使えるのはファンクションキーだけ（普通の文字キーを奪わないため）。
            guard !mods.isEmpty || key.hasPrefix("f") && key.count > 1 else { NSSound.beep(); return }
            spec = HotKeySpec(key: key, modifiers: mods)
            stop()
            return
        }
        // flagsChanged：修飾キー1つだけを押して、そのまま離したら確定する。
        let name = HotKeyManager.modifierKeyTable.first(where: { $0.value.0 == e.keyCode && !$0.key.hasSuffix("cmd") })?.key
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if let name, let (_, mask) = HotKeyManager.modifierKeyTable[name], e.modifierFlags.rawValue & mask != 0 {
            let own = name.contains("command") ? "command" : name.contains("option") ? "option" : name.contains("shift") ? "shift" : "control"
            let others = Self.modifierNames(flags).filter { $0 != own }
            pendingModifier = others.count <= 2 ? name : nil
            pendingOthers = others
        } else if flags.isEmpty, let p = pendingModifier {
            spec = HotKeySpec(key: p, modifiers: pendingOthers)
            stop()
        } else {
            pendingModifier = nil
        }
    }

    static func modifierNames(_ f: NSEvent.ModifierFlags) -> [String] {
        var m: [String] = []
        if f.contains(.control) { m.append("control") }
        if f.contains(.option) { m.append("option") }
        if f.contains(.shift) { m.append("shift") }
        if f.contains(.command) { m.append("command") }
        return m
    }

    /// 表示用の名前（「右Command」「Option＋Space」）。
    static func name(_ spec: HotKeySpec) -> String {
        let sides = ["right": "右", "left": "左"]
        let mods = ["command": "Command", "cmd": "Command", "option": "Option", "opt": "Option", "alt": "Option",
                    "shift": "Shift", "control": "Control", "ctrl": "Control"]
        var key = spec.key.lowercased()
        var prefix = ""
        for (en, ja) in sides where key.hasPrefix(en) { prefix = ja; key.removeFirst(en.count) }
        let keyName = mods[key].map { prefix + $0 } ?? (key.count == 1 ? key.uppercased() : key.capitalized)
        return (spec.modifiers.map { mods[$0.lowercased()] ?? $0 } + [keyName]).joined(separator: "＋")
    }
}

/// TextEditor が空のときに出す薄い字の例（TextEditor には placeholder が無いため）。クリックは下の欄に通す。
private struct Placeholder: View {
    let show: Bool
    let text: String
    var body: some View {
        if show {
            Text(text)
                .font(.body)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .allowsHitTesting(false)
        }
    }
}
