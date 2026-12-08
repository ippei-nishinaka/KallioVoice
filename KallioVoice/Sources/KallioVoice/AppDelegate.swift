import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    enum Mode: String { case normal, email }

    enum State: Equatable { case idle, recording(Mode), finishing }

    let permissions = PermissionManager()
    let hotkeys = HotKeyManager()
    let audio = AudioCapture()
    /// 開発用：ここに録音を音声ファイルとして残す（kalliovoice://recordtests?on=1）。
    var recordDir: URL?
    let settingsWindow = SettingsWindow()
    /// 今の録音の音声の入口（録音中にマイクを切り替えるとき、同じ入口につなぎ直す）。
    var currentSink: AudioSink?
    let engine: TranscriptionEngine = SpeechAnalyzerEngine()
    let hud = OverlayHUD()
    let latency = LatencyLogger()
    var settings = Settings.load()
    var processor = PostProcessor.load()
    let paster = PasteHelper()
    let learner = CorrectionLearner()
    let candidates = CandidateStore()
    let prompt = CorrectionPrompt()
    var detector = CorrectionDetector()
    var refiner: LLMRefiner?
    /// 設定を読み直すたびに増やす（読み込み中の古い .gguf を使わないため）。
    var llmGeneration = 0
    var ggufState: GgufState = .none
    var lastLLMUse = ContinuousClock.now
    var ggufIdleTimer: Timer?
    var ggufWarming = false
    /// メール返信モード：返信元のメール（選んでいた文）を読むタスクと、返信文を作るタスク。
    var emailSourceTask: Task<SelectionReader.Result?, Never>?
    var composeTask: Task<(String?, LLMRefiner.Outcome), Never>?
    var composeCancelled = false
    /// 返信文を作っている（または、そのためにモデルの読み込みを待っている）間 true。Esc でやめられる。
    var composing = false
    /// メール返信モードの種類（録音を始めたアプリで決める）。
    var replyKind: SelectionReader.ReplyKind = .email
    /// デバッグモードで残した直前の録音のファイル名（debug.log 用）。
    var lastRecordingName: String?

    /// デバッグモードなら、音声入力の音声を recordings/ に残す。
    func applyDebugMode() {
        if settings.debugMode {
            try? FileManager.default.createDirectory(at: LogFiles.recordingsDirectory, withIntermediateDirectories: true)
            recordDir = LogFiles.recordingsDirectory
        } else {
            recordDir = nil
        }
    }
    /// 録音中に確定した区間を、整形済みで順に貯める。
    var processed: [String] = []
    var processedText: String { processed.joined() }
    /// 録音中に Delete で消した文字（認識の文が書き換わっても同じところを消したままにする）。
    var deletes = DeleteTracker()
    /// HUD に出している文のうち、確定した部分の文字数（その後ろが途中経過）。
    var previewSplit = 0
    /// Delete を押し続けたときの繰り返し。
    var deleteRepeat: Timer?
    typealias RefineTask = Task<(String?, LLMRefiner.Outcome), Never>
    /// 言い直しを含む文の清書。録音中から始めておき、停止時に同じ文があれば結果を使う。
    var refining: [String: RefineTask] = [:]
    typealias ScreenTask = Task<(ScreenTerms.Result, PhoneticMatcher), Never>
    /// 録音開始時に拾った画面の語と、それで作った照合器（録音1回分だけ使う）。
    var screenTask: ScreenTask?
    var matcher: PhoneticMatcher?
    var screenResult: ScreenTerms.Result?
    typealias OCRTask = Task<(ScreenOCR.Result, PhoneticMatcher), Never>
    /// 画面の OCR（アクセシビリティで取れない文字を補う）。終わったら照合器を、両方の語で作り直す。
    var ocrTask: OCRTask?
    var ocrResult: ScreenOCR.Result?
    var phoneticReplaced = 0
    /// 画面の日本語の言葉（漢字・カタカナの固有名詞など）に表記をそろえる照合器。英字語とは別に、できしだい使う。
    var readingMatcher: ReadingMatcher?
    var readingTask: Task<Void, Never>?
    var readingReplaced = 0
    var readingTerms = 0

    var state: State = .idle
    var startTask: Task<Bool, Never>?
    var updatesWhileRecording = 0
    /// 録音中に、改行を入れて表示した回数（調べ用）。
    var previewNewlineUpdates = 0
    /// 録音中の表示で、途中経過が確定済みの文と重なった回数（調べ用）。
    var previewOverlaps = 0
    var testFile: URL?
    var statusItem: NSStatusItem!
    let menu = NSMenu()
    /// 録音中に開いている HUD のメニューと、その間 Esc を見張るタイマー（AppDelegate+Menu）。
    var menuEscTimer: Timer?
    weak var trackingMenu: NSMenu?
    /// 開始・終了の音（macOS の音声入力と同じ音）。
    static let soundDir = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
    lazy var startSound = NSSound(contentsOfFile: Self.soundDir + "begin_record.caf", byReference: true) ?? NSSound(named: "Tink")
    lazy var stopSound = NSSound(contentsOfFile: Self.soundDir + "end_record.caf", byReference: true) ?? NSSound(named: "Pop")

    // MARK: - 起動

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu
        menu.delegate = self  // 開くたびに作り直し、つないだばかりのマイクも出す
        updateIcon()
        rebuildMenu()

        hotkeys.onEvent = { [weak self] action, phase in self?.handleHotKey(action, phase) }
        learner.onCorrections = { [weak self] found in self?.collect(found) }
        prompt.onAnswer = { [weak self] c, answer in self?.answer(c, answer) }
        hotkeys.registerMain(normal: settings.normalHotKey, email: settings.emailHotKey)
        hud.model.onSelectMic = { [weak self] name in self?.switchMic(to: name) }
        hud.model.onOpenSettings = { [weak self] in self?.openSettingsWindow() }
        watchEscapeInMenus()
        configureLLM()
        applyLaunchAtLogin()
        applyDebugMode()
        AppLog.write("起動 activation=\(settings.activation.rawValue) normal=\(settings.normalHotKey) email=\(settings.emailHotKey)")

        Task {
            if permissions.microphone == .notDetermined { _ = await permissions.requestMicrophone() }
            if permissions.accessibility != .granted { permissions.promptAccessibility() }
            rebuildMenu()
            // コールドスタートをなくすため、認識エンジンを先に準備しておく。
            let t0 = ContinuousClock.now
            engine.setHints(processor.hints)
            engine.setRecognizer(settings.recognizer)
            // 辞書（Dictionary Services）の初回の問い合わせは遅い（約130ms）ので、先に済ませておく。
            Task.detached { _ = PhoneticMatcher.systemDictionaryContains("サーバー") }
            do {
                try await engine.prepare()
                AppLog.write("認識エンジン準備完了 \(ContinuousClock.now - t0)")
            } catch {
                AppLog.write("認識エンジンの準備に失敗: \(error)")
            }
        }
    }

    /// .gguf のモデルを読み込んだまま終わると、llama.cpp（Metal）の後始末の確認で abort して落ちる
    /// （2026-12-05、終了時の静的デストラクタ ggml_metal_rsets_free）。その場合は後始末を飛ばして終える。
    func applicationWillTerminate(_ notification: Notification) {
        if !settings.llmModel.isEmpty {
            AppLog.write("終了（gguf を読み込んでいるため後始末を省く）")
            _exit(0)
        }
    }

    // MARK: - ホットキー

    func handleHotKey(_ action: HotKeyManager.Action, _ phase: HotKeyManager.Phase) {
        // テスト音声を流している間は、ホットキーで止めたり始めたりしない。
        if testFile != nil { return }
        switch action {
        case .escape:
            if phase == .down {
                // 返信文を作っている間の Esc は、作るのをやめる（何も貼らない）。
                if composing { composeCancelled = true; composeTask?.cancel() } else { cancel() }
            }
        case .enter, .keypadEnter:
            if phase == .down { stop() }
        case .delete:
            // 押した瞬間に1文字消し、押し続けたら繰り返す（キーの自動の繰り返しが届いても、繰り返し中は無視する）。
            if phase == .down, deleteRepeat == nil {
                deleteOne()
                deleteRepeat = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                    onMain {
                        guard let self, self.deleteRepeat != nil else { return }
                        self.deleteRepeat = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
                            onMain { self?.deleteOne() }
                        }
                    }
                }
            } else if phase == .up {
                stopDeleteRepeat()
            }
        case .normal, .email:
            let mode: Mode = action == .email ? .email : .normal
            switch (settings.activation, phase) {
            case (.toggle, .tap):
                if state == .idle { start(mode) } else { stop() }
            case (.hold, .down): start(mode)
            case (.hold, .up): stop()
            case (.hold, .interrupted): cancel()  // 右Command+C などのショートカットだった
            default: break
            }
        }
    }

    // MARK: - 録音

    func start(_ mode: Mode, testFile: URL? = nil, testScreen: URL? = nil, testReply: String? = nil,
               testKind: SelectionReader.ReplyKind? = nil) {
        guard state == .idle else { return }
        guard testFile != nil || permissions.microphone == .granted else {
            AppLog.write("マイクが未許可のため開始しない")
            permissions.openMicrophoneSettings()
            return
        }
        learner.finish()  // 前回の貼り付けの見張りは、ここまでの直しで締める
        AppLog.write("録音開始 mode=\(mode.rawValue)\(testFile != nil ? " test" : "")")
        // メール返信モード：選んでいる文（返信元のメール）を読み、返信文を作るモデル（.gguf）を読み込み始める。
        emailSourceTask = nil
        if mode == .email {
            // 録音を始めたアプリがチャット（Teams・Slack など）ならチャット返信、それ以外はメール返信。
            replyKind = testKind ?? SelectionReader.replyKind(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
            requestGguf()
            if let testReply {
                emailSourceTask = Task { SelectionReader.Result(text: testReply, method: "テスト") }
            } else if testFile == nil {
                emailSourceTask = Task { await SelectionReader.selectedText() }
            }
        }
        state = .recording(mode)
        self.testFile = testFile
        updatesWhileRecording = 0
        previewNewlineUpdates = 0
        previewOverlaps = 0
        processed = []
        deletes.reset()
        previewSplit = 0
        cancelRefining()
        latency.begin()
        startScreenTerms(testScreen: testScreen)
        hud.show(label: mode == .email ? replyKind.rawValue : "",
                 mic: testFile != nil ? "" : (AudioDevices.resolve(settings.inputDevice)?.name ?? "なし"),
                 devices: AudioDevices.inputDevices().map(\.name))
        if testFile == nil { playSound(start: true) }
        // テスト音声のときは Enter・Esc を奪わない（ほかのアプリで押した Enter でテストが止まっていた）。
        if testFile == nil { hotkeys.setEscapeEnabled(true, delete: true) }
        updateIcon()

        startTask = Task {
            do {
                let sink = try await engine.start { [self] update in
                    if !update.finalized.isEmpty || !update.volatile.isEmpty { latency.mark(.firstResult) }
                    if case .recording = state { updatesWhileRecording += 1 }
                    // 確定した区間は、その場で辞書置換とフィラー削除をする。
                    if let seg = update.newSegment { processed.append(fixReadings(processor.process(seg))) }
                    if mode == .normal, case .recording = state {
                        prefetchRefine(processedText + processor.process(update.volatile))
                    }
                    let volatile = PostProcessor.normalizeSpaces(update.volatile)
                    // 「改行」と話した位置は、録音中の表示でも改行して見せる（貼るときの改行は停止時に決め直す）。
                    var shown = engine.previewNewlines([processedText, volatile]).map { $0.map(PostProcessor.normalizeSpaces) }
                    if let s = shown, s[0].hasSuffix("\n") { shown?[1] = String(s[1].drop { $0 == " " || $0 == "　" || $0 == "\u{00A0}" }) }
                    if shown != nil { previewNewlineUpdates += 1 }
                    // 調べ用：途中経過の頭（句読点・空白・改行を除いた6文字）が、確定済みの文の中にあれば「重なり」と数える。
                    let head = String(volatile.filter { !"、。！？ 　\n".contains($0) }.prefix(6))
                    if head.count >= 6, processedText.filter({ !"、。！？ 　\n".contains($0) }).contains(head) { previewOverlaps += 1 }
                    // Delete で消した文字を除いて出す。
                    let fin = Array(shown?[0] ?? processedText), vol = Array(shown?[1] ?? volatile)
                    deletes.update(fin + vol)
                    previewSplit = fin.count
                    showPreview()
                }
                latency.mark(.audioStarted)
                if let testFile {
                    Task {
                        do { try await AudioFileFeeder.feed(url: testFile, into: sink) }
                        catch { AppLog.write("テストファイルの読み込みに失敗: \(error)") }
                        stop()
                    }
                } else {
                    var recordTo: URL?
                    if let dir = recordDir {
                        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
                        recordTo = dir.appendingPathComponent("rec-\(f.string(from: Date())).caf")
                    }
                    lastRecordingName = recordTo?.lastPathComponent
                    try audio.start(into: sink, device: settings.inputDevice, recordTo: recordTo)
                    currentSink = sink
                }
                return true
            } catch {
                AppLog.write("録音開始に失敗: \(error)")
                return false
            }
        }
    }

    func stop() {
        guard case .recording(let mode) = state else { return }
        latency.mark(.stop)
        if testFile == nil { playSound(start: false) }
        state = .finishing
        hotkeys.setEscapeEnabled(false)
        stopDeleteRepeat()
        hud.showFinishing()
        updateIcon()

        Task {
            let started = await startTask?.value ?? false
            audio.stop()
            currentSink = nil
            AppLog.write("audio \(audio.stats.summary)")
            var raw = ""
            if started {
                do { raw = try await engine.finish() } catch { AppLog.write("確定に失敗: \(error)") }
            } else {
                await engine.cancel()
            }
            latency.mark(.final)
            // 「改行」と話した位置に改行を入れる（SpeechTranscriber は「改行」を捨てるため、別の認識で位置を見つけた）。
            if let segs = engine.segmentsWithNewlines() {
                processed = segs.map { fixReadings(processor.process($0)) }
            }
            if let e = engine as? SpeechAnalyzerEngine, !e.lastNewlineStats.isEmpty, !e.lastNewlineStats.hasPrefix("見つけた 0") {
                AppLog.write("改行 \(e.lastNewlineStats)、録音中に改行して表示 \(previewNewlineUpdates)回")
            }
            // 画面の語がまだ照合に使われていない区間（語を拾い終わる前に確定した区間）にも当てる。
            // 読み取りが終わっていなければ最大150msだけ待ち、間に合わなければ照合しない（短い録音で遅れないため）。
            if let screenTask = self.screenTask {
                let waitUntil = ContinuousClock.now + .milliseconds(150)
                while screenResult == nil || (ocrTask != nil && ocrResult == nil),
                      self.screenTask == screenTask, ContinuousClock.now < waitUntil {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                if let result = screenResult {
                    processed = processed.map(fixReadings)
                    let ocr = ocrResult?.summary ?? (ocrTask != nil ? "OCR 間に合わず" : "OCR オフ")
                    let ja = readingMatcher.map { _ in "日本語の語 \(readingTerms)件 表記置換 \(readingReplaced)件" } ?? "日本語の語 間に合わず"
                    AppLog.write("\(result.summary) \(ocr) 読み置換 \(phoneticReplaced)件 \(ja)")
                } else {
                    AppLog.write("画面の読み取りが間に合わないため照合しない")
                }
            }
            // 言い直しを含む文だけを清書する。録音中に始めた清書があればそれを使い、無い文はここで並列に始める。
            var blockedSecure = false
            var signature: String?
            let refinerForTest = refiner
            // 言い直しは、まず決まりごとで直す（直せた文は LLM に回さない）。直せなかった文だけ LLM へ。
            // 録音中に Delete で消した文字を、確定した文からも消す（正確な認識・画面の語で書き換わった文に印を移して）。
            deletes.update(processedText)
            let edited = deletes.hasDeletions ? deletes.apply() : processedText
            if deletes.presses > 0 { AppLog.write("Delete で消した \(deletes.presses)文字（貼る文で消えた \(processedText.count - edited.count)文字）") }
            var baseText = edited
            var ruleFixes = 0
            if settings.refineCorrections, let (fixed, fixes) = RuleCorrector.correct(edited) {
                baseText = fixed
                ruleFixes = fixes.count
                AppLog.write("言い直しを決まりごとで直した \(fixes.count)か所（前の文 \(fixes.filter(\.farBack).count)）")
            }
            // メール返信モード：返信元のメールと話した要点から、返信文を作る（途中の文を HUD に流す。Esc でやめる）。
            var emailOutcome: String?
            if mode == .email, let r = refiner, !baseText.isEmpty {
                let source = await emailSourceTask?.value
                emailSourceTask = nil
                hud.showComposing()
                composing = true
                defer { composing = false }
                if testFile == nil { hotkeys.setEscapeEnabled(true) }
                // メール返信は速さより質が大事なので、.gguf を読み込み中なら（最大15秒）待つ（Apple のモデルは返信の立場を取り違えることがあった）。
                let waitUntil = ContinuousClock.now + .seconds(15)
                while ggufState == .loading, ContinuousClock.now < waitUntil, !composeCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                let t0 = ContinuousClock.now
                let firstText = FirstTime()
                let points = baseText
                let chat = replyKind == .chat
                let intro = settings.emailIntro
                let task = Task { () -> (String?, LLMRefiner.Outcome) in
                    await r.composeReply(source: source?.text, points: points, chat: chat, intro: intro, timeout: .seconds(10)) { partial in
                        Task { @MainActor in
                            firstText.mark(ContinuousClock.now - t0)
                            self.hud.updateComposed(partial)
                        }
                    }
                }
                composeTask = task
                let (reply, outcome) = await task.value
                composeTask = nil
                hotkeys.setEscapeEnabled(false)
                if composeCancelled {
                    composeCancelled = false
                    hud.hide()
                    AppLog.write("メール返信をやめた")
                    clearScreenTerms()
                    state = .idle
                    updateIcon()
                    rebuildMenu()
                    return
                }
                let first = firstText.value.map { "\(Int($0 / .milliseconds(1)))ms" } ?? "-"
                AppLog.write("\(replyKind.rawValue) 元の文 \(source.map { "\($0.text.count)文字（\($0.method)）" } ?? "なし") 要点 \(points.count)文字 返信 \(reply?.count ?? 0)文字 モデル \(await r.lastModel) 最初の文字 \(first) 生成 \(Int((ContinuousClock.now - t0) / .milliseconds(1)))ms \(outcome.rawValue)")
                // 作れなかったとき（時間切れ・失敗）は、話した要点をそのまま貼る。
                if let reply {
                    baseText = reply
                    // メールの署名は LLM に書かせず、設定した文をそのまま最後に付ける（空白の整理の後で。署名の空白を残すため）。
                    let sig = settings.emailSignature.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !chat, !sig.isEmpty, !reply.contains(sig) { signature = sig }
                }
                // 返信元の文を選んだまま貼ると、その文が返信文に置き換わって消える。選択を解除して、選んでいた文の先頭に
                // カーソルを置き、メールは返信文の後ろに空行を入れて、返信元の文を残す。
                if testFile == nil, let source, source.method != "テスト" {
                    PasteHelper.collapseSelectionToStart()
                    try? await Task.sleep(for: .milliseconds(50))
                    if !chat { baseText += "\n\n" }
                }
                emailOutcome = "email-\(outcome.rawValue)"
            }
            let units = mode == .normal && refiner != nil ? detector.units(baseText) : []
            let always = settings.refineAlways
            let needed = units.filter { $0.needsRefine || always }
            let prefetched = needed.filter { refining[$0.text] != nil }.count
            let tasks = units.map { $0.needsRefine || always ? refineTask($0.text, natural: !$0.needsRefine) : nil }
            if !needed.isEmpty {
                AppLog.write("清書 \(needed.count)文（録音中に開始済み \(prefetched)、録音中の依頼 \(refining.count - needed.count + prefetched)件）")
            }
            var parts: [String] = []
            var outcomes: [String] = []
            for (unit, task) in zip(units, tasks) {
                guard let task else { parts.append(unit.text); continue }
                let (out, outcome) = await task.value
                parts.append(out ?? unit.text)
                outcomes.append(outcome.rawValue)
            }
            if units.isEmpty { parts = [baseText] }
            if !outcomes.isEmpty, let r = refiner { AppLog.write("清書のモデル \(await r.lastModel)") }
            if ruleFixes > 0 { outcomes.insert("rule", at: 0) }
            if let emailOutcome { outcomes.append(emailOutcome) }
            cancelRefining()
            if !outcomes.isEmpty { latency.mark(.llm) }
            let llm = outcomes.isEmpty ? "skipped" : outcomes.joined(separator: ",")
            // 区間をまたいだ「改行の後ろの空白」も消すため、つないだ文全体でも空白を整える。
            var text = PostProcessor.normalizeSpaces(parts.joined())
            // 返信文 →（空行）→ 署名 →（空行）→ 選んでいた返信元の文、の順にする。
            let needsGap = mode == .email && parts.joined().hasSuffix("\n\n")
            if needsGap || signature != nil { while text.hasSuffix("\n") { text.removeLast() } }
            if let signature { text += "\n\n" + signature }
            if needsGap { text += "\n\n" }
            if !text.isEmpty {
                if testFile == nil, PasteHelper.focusIsSecure() {
                    // パスワード欄には貼らない（比べたアプリに倣う）。文はクリップボードに入れておく。
                    paster.copyOnly(text)
                    blockedSecure = true
                    AppLog.write("パスワード欄なので貼らない（クリップボードに入れた）")
                } else {
                    // テスト中は Cmd+V を送らない（使用中のアプリに文字を入れないため）。
                    paster.paste(text, restoreClipboard: settings.restoreClipboard, dryRun: testFile != nil)
                    if testFile == nil { learner.watch(pasted: text) }
                }
                latency.mark(.paste)
            }
            latency.commit(mode: mode.rawValue, chars: text.count, llm: llm)
            AppLog.write("確定 \(latency.lastSummary) chars=\(text.count) llm=\(llm) updatesWhileRecording=\(updatesWhileRecording) 表示の重なり \(previewOverlaps)")
            if let f = testFile {
                // テスト音声は合成したものなので、確認のため本文も残す。
                let dict = (engine as? SpeechAnalyzerEngine)?.lastDictation ?? ""
                // 試験用：LLM が返した文を、安全策で捨てたものも含めてつないだもの（LLM を通さなかった文はそのまま）。
                var llmRaw = ""
                for u in units { llmRaw += await refinerForTest?.rawOutput(for: u.text) ?? u.text }
                AppLog.append("\(f.lastPathComponent)\traw=\(raw)\tpre=\(processedText)\tllm=\(llm)\tout=\(text)\tllmraw=\(llmRaw.debugDescription)\tdict=\(dict.debugDescription)\n", to: "test.log")
                testFile = nil
            } else if settings.debugMode {
                // デバッグモード：本文も含めて debug.log に残す（端末内だけ。app.log には書かない）。
                let dict = (engine as? SpeechAnalyzerEngine)?.lastDictation ?? ""
                var llmRaw = ""
                for u in units { llmRaw += await refinerForTest?.rawOutput(for: u.text) ?? u.text }
                let f = ISO8601DateFormatter()
                f.timeZone = .current
                AppLog.append("\(f.string(from: Date()))\tmode=\(mode.rawValue)\trec=\(lastRecordingName ?? "")\t\(latency.lastSummary)\traw=\(raw.debugDescription)\tpre=\(processedText.debugDescription)\tllm=\(llm)\tout=\(text.debugDescription)\tllmraw=\(llmRaw.debugDescription)\tdict=\(dict.debugDescription)\n", to: "debug.log")
            }
            // 何も聞き取れなかったとき（話さずにもう一度押したなど）は、キャンセルと同じく何も出さずに閉じる。
            if text.isEmpty { hud.hide() }
            else if blockedSecure { hud.showDone("パスワード欄なので貼りませんでした（クリップボードに入っています）\n" + text, hideAfter: 3) }
            else { hud.showDone(text, hideAfter: 1.2) }
            clearScreenTerms()
            state = .idle
            updateIcon()
            rebuildMenu()
        }
    }

    /// 録音中に Delete：HUD に見えている最後の1文字を消す。
    func deleteOne() {
        guard case .recording = state else { stopDeleteRepeat(); return }
        if deletes.deleteLast() { showPreview() } else { stopDeleteRepeat() }
    }

    func stopDeleteRepeat() {
        deleteRepeat?.invalidate()
        deleteRepeat = nil
    }

    func showPreview() {
        hud.update(TranscriptUpdate(finalized: deletes.apply(0..<previewSplit),
                                    volatile: deletes.apply(previewSplit..<deletes.raw.count)))
    }

    func cancel() {
        guard case .recording = state else { return }
        state = .finishing
        hotkeys.setEscapeEnabled(false)
        stopDeleteRepeat()
        Task {
            _ = await startTask?.value
            audio.stop()
            currentSink = nil
            testFile = nil
            cancelRefining()
            clearScreenTerms()
            await engine.cancel()
            hud.hide()
            AppLog.write("キャンセル")
            state = .idle
            updateIcon()
        }
    }

    // MARK: - LLM

    /// 録音中のテキストから、もう書き換わりにくい文（後ろに続きがある文）を選び、言い直しを含むなら清書を始めておく。
    func prefetchRefine(_ text: String) {
        guard refiner != nil else { return }
        // 言い直しの語が聞こえたら .gguf を読み込み始める（停止までに間に合えば使う）。
        if !settings.llmModel.isEmpty, detector.needsRefine(text) { requestGguf() }
        guard settings.refinePrefetch else { return }
        // 決まりごとで直せる言い直しは LLM に回さない。
        let fixed = RuleCorrector.correct(text)?.0 ?? text
        for unit in detector.units(fixed).dropLast() where unit.needsRefine || settings.refineAlways {
            _ = refineTask(unit.text, natural: !unit.needsRefine)
        }
    }

    /// 同じ文の清書がすでにあればそれを、無ければ新しく始めて返す。
    func refineTask(_ text: String, natural: Bool = false) -> RefineTask? {
        if let t = refining[text] { return t }
        guard let refiner else { return nil }
        let timeout = Duration.milliseconds(settings.llmTimeoutMs)
        let system = natural ? LLMRefiner.naturalPrompt : LLMRefiner.normalPrompt
        let t = RefineTask { await refiner.refine(text, system: system, timeout: timeout) }
        refining[text] = t
        return t
    }

    func cancelRefining() {
        refining.values.forEach { $0.cancel() }
        refining = [:]
    }

    /// 設定から作り直す。Apple のモデルは起動時に温めておき、.gguf は言い直しの語が聞こえたときに読み込む
    /// （使わない時は外してメモリを返す。llmIdleUnloadMinutes が 0 なら起動時に読み込んで外さない）。
    func configureLLM() {
        detector = CorrectionDetector(words: settings.correctionWords)
        refiner = nil
        llmGeneration += 1
        ggufState = .none
        guard settings.refineCorrections else {
            AppLog.write("言い直しの清書はオフ")
            return
        }
        let reason = LLMRefiner.unavailableReason()
        if let reason { AppLog.write("Apple のモデルが使えない: \(reason)") }
        let protected = processor.dictionary.words.map(\.word) + Array(processor.dictionary.replace.values)
        let r = LLMRefiner(correctionWords: settings.correctionWords, protectedWords: protected, appleAvailable: reason == nil)
        refiner = r
        if reason == nil { Task.detached { await r.warmUp() } }
        if !settings.llmModel.isEmpty && settings.llmIdleUnloadMinutes == 0 { requestGguf() }
        startGgufIdleTimer()
    }

    enum GgufState { case none, loading, loaded }

    /// .gguf を読み込む（読み込み中・読み込み済みなら、使った時刻だけ更新する）。読み込みは数秒かかるので、メインスレッドの外で。
    func requestGguf() {
        let idle = ContinuousClock.now - lastLLMUse
        lastLLMUse = ContinuousClock.now
        // 読み込み済みでも、しばらく（1分以上）使っていなければ、裏で温め直す（停止までに間に合わせる）。
        if ggufState == .loaded, idle > .seconds(60), !ggufWarming, let r = refiner {
            ggufWarming = true
            Task.detached { [weak self] in
                await r.rewarm()
                await MainActor.run { self?.ggufWarming = false }
            }
            return
        }
        guard !settings.llmModel.isEmpty, let r = refiner, ggufState == .none else { return }
        ggufState = .loading
        let generation = llmGeneration
        let file = settings.llmModel
        Task.detached { [weak self] in
            let t0 = ContinuousClock.now
            do {
                let m = try LlamaModel(file: file)
                await r.setLlama(m)
                AppLog.write("gguf を読み込んだ \(file) \(ContinuousClock.now - t0)")
                await r.warmUp()
                await MainActor.run { [weak self] in
                    guard let self, self.llmGeneration == generation else { return }
                    self.ggufState = .loaded
                    self.lastLLMUse = ContinuousClock.now
                }
            } catch {
                AppLog.write("gguf を使えないため Apple のモデルを使う: \(error)")
                await MainActor.run { [weak self] in
                    guard let self, self.llmGeneration == generation else { return }
                    self.ggufState = .none
                }
            }
        }
    }

    /// 1分ごとに見て、llmIdleUnloadMinutes 分使わなければ .gguf を外す（録音中・清書中は外さない）。
    func startGgufIdleTimer() {
        ggufIdleTimer?.invalidate()
        ggufIdleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            onMain {
                guard let self, self.ggufState == .loaded, self.state == .idle, self.settings.llmIdleUnloadMinutes > 0,
                      let r = self.refiner else { return }
                let idle = ContinuousClock.now - self.lastLLMUse
                guard idle > .seconds(self.settings.llmIdleUnloadMinutes * 60) else { return }
                self.ggufState = .none
                Task { await r.setLlama(nil) }
                AppLog.write("gguf を外した（\(self.settings.llmIdleUnloadMinutes)分使わなかった）")
            }
        }
    }
}

/// 最初の途中経過が届いた時刻（メール返信モードの「最初の文字まで」の計測用）。
@MainActor final class FirstTime {
    private(set) var value: Duration?
    func mark(_ d: Duration) { if value == nil { value = d } }
}
