import AppKit
import Carbon.HIToolbox

/// メール返信モードで、録音を始めた時点で選んでいる文（返信元のメール）を読む。
/// まずアクセシビリティで選択範囲の文字を読み、読めないアプリ（Outlook の本文など）では Cmd+C で取ってクリップボードを元に戻す。
/// パスワード欄では読まない。読んだ文は返信文を作るのにだけ使い、保存もログへの書き出しもしない（件数だけ）。
@MainActor
enum SelectionReader {
    struct Result { var text: String; var method: String }

    /// 返信の種類。チャットのアプリ（Teams・Slack・LINE など）ならチャット、それ以外はメール。
    enum ReplyKind: String { case email = "メール返信", chat = "チャット返信" }
    static let chatApps: Set<String> = [
        "com.microsoft.teams2", "com.microsoft.teams", "com.tinyspeck.slackmacgap", "jp.naver.line.mac",
        "com.hnc.Discord", "com.apple.MobileSMS", "com.facebook.archon", "jp.co.chatwork.chatwork", "com.google.Chat",
    ]
    static func replyKind(bundleID: String?) -> ReplyKind {
        bundleID.map { chatApps.contains($0) } == true ? .chat : .email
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
