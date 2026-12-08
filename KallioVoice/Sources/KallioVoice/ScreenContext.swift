import CoreGraphics
import Foundation

/// メール返信・チャットで、前面の窓を文字認識した行から、返信元（開いているメールの本文・チャットのやり取り）を取り出す。
/// Foundation だけ（単体テスト Tests/ScreenContext）。
///
/// 画面には左のメニュー（受信トレイ・チャンネル一覧）や一覧（メールの件名・チャットの相手）も写るので、
/// 行の左端がそろう「列」に分け、文字の最も多い列（本文・やり取り）から右だけを残す。
/// 左の列は一覧で、本文の列より文字が少ないことが多い（Gmail・Outlook・Slack・Teams・Discord の Web 版で確かめた）。
enum ScreenContext {
    struct Line: Sendable, Equatable {
        var text: String
        /// 窓の中の位置（左上が原点、ポイント）。
        var frame: CGRect
    }

    /// 返信元の文。本文の列だけを、上から順に、同じ高さの行は左から空白でつないで返す。
    static func text(_ lines: [Line], windowWidth: CGFloat) -> String {
        rows(mainColumn(lines, windowWidth: windowWidth)).joined(separator: "\n")
    }

    /// 本文の列（文字の最も多い列）とその右にある行。
    static func mainColumn(_ lines: [Line], windowWidth: CGFloat) -> [Line] {
        let left = cropLeft(lines, windowWidth: windowWidth)
        return lines.filter { $0.frame.minX >= left && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// 本文の列の左端（少し余白をとる）。ここから右を切り出してもう一度読む
    /// （窓全体を読むと、本文の行頭・行末の文字を落とすことがあった。切り出すと落とさない）。
    static func cropLeft(_ lines: [Line], windowWidth: CGFloat) -> CGFloat {
        let lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return 0 }
        let tol = max(12, windowWidth * 0.012)
        // 左端の位置で列に分ける（近い左端は同じ列）。
        var columns: [(left: CGFloat, chars: Int)] = []
        for l in lines.sorted(by: { $0.frame.minX < $1.frame.minX }) {
            if let last = columns.last, l.frame.minX - last.left <= tol {
                columns[columns.count - 1].chars += l.text.count
            } else {
                columns.append((l.frame.minX, l.text.count))
            }
        }
        // 文字の最も多い列。同じくらい（1割以内）なら右の列（本文は一覧より右にある）。
        var best = columns[0]
        for c in columns.dropFirst() where Double(c.chars) >= Double(best.chars) * 0.9 { best = c }
        return max(0, best.left - tol)
    }

    /// 上から順に並べ、縦の中心が近い行（同じ高さ）は左から空白でつなぐ。
    static func rows(_ lines: [Line]) -> [String] {
        var out: [(y: CGFloat, h: CGFloat, items: [Line])] = []
        for l in lines.sorted(by: { $0.frame.midY < $1.frame.midY }) {
            if let last = out.last, abs(l.frame.midY - last.y) <= max(4, min(l.frame.height, last.h) * 0.5) {
                out[out.count - 1].items.append(l)
            } else {
                out.append((l.frame.midY, l.frame.height, [l]))
            }
        }
        return out.map { $0.items.sorted { $0.frame.minX < $1.frame.minX }.map(\.text).joined(separator: " ") }
    }
}
