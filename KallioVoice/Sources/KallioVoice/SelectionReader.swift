import AppKit
import Carbon.HIToolbox

/// メール返信で、録音を始めた時点で選んでいる文（返信元のメール）を読む。選んでいなければ、前面の窓を文字認識して読む
/// （ScreenOCR.readFrontWindow。チャットはいつも画面から）。
/// まずアクセシビリティで選択範囲の文字を読み、読めないアプリ（Outlook の本文など）では Cmd+C で取ってクリップボードを元に戻す。
/// パスワード欄では読まない。読んだ文は返信文を作るのにだけ使い、保存もログへの書き出しもしない（件数だけ）。
@MainActor
enum SelectionReader {
    struct Result: Sendable {
        var text: String
        /// 読み方：アクセシビリティ・Cmd+C（選んでいた文）、画面（前面の窓の文字認識）、テスト・画面（テスト）。
        var method: String
        /// 選んでいた文か（貼る前に選択を解除して、選んでいた文を残す）。
        var isSelection: Bool { method == "アクセシビリティ" || method == "Cmd+C" }
        /// 画面の文字認識か（ボタンやメニューの文字、読み違いが混ざる）。
        var isScreen: Bool { method.hasPrefix("画面") }
    }

    static func selectedText() async -> Result? {
        if PasteHelper.focusIsSecure() { return nil }
        if let t = axSelectedText(), !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Result(text: t, method: "アクセシビリティ")
        }
        if let t = await copySelection(), !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Result(text: t, method: "Cmd+C")
        }
        return nil
    }

    private static func axSelectedText() -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let el = ref, CFGetTypeID(el) == AXUIElementGetTypeID() else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el as! AXUIElement, kAXSelectedTextAttribute as CFString, &v) == .success else { return nil }
        return v as? String
    }

    /// Cmd+C を送り、クリップボードが変わるのを最大300ms待って読む。終わったらクリップボードを元に戻す。
    private static func copySelection() async -> String? {
        let pb = NSPasteboard.general
        let saved = PasteHelper.snapshot(pb)
        let before = pb.changeCount
        let src = CGEventSource(stateID: .combinedSessionState)
        let c = CGKeyCode(kVK_ANSI_C)
        let down = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        let until = ContinuousClock.now + .milliseconds(300)
        while pb.changeCount == before, ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(10)) }
        guard pb.changeCount != before else { return nil }  // 何も選ばれていない
        let text = pb.string(forType: .string)
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
        return text
    }
}
