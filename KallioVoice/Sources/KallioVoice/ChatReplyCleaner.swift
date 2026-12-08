import Foundation

/// チャットモードで、話した文から用件以外（先頭の呼びかけ・宛先・挨拶、末尾の結び）を外す。LLM は使わない
/// （Apple のモデルは、言い換えを頼むと質問に答えたり、要点に無い数を作ったりした）。
/// 「レビューをよろしくお願いします」のように用件の一部になっている頼みごとは残す（文の頭から結びだけのときに外す）。
/// 「田中さんに確認します」のように「〇〇さんに」は用件のことがあるので外さない（「〇〇さんへ」「〇〇さん宛て」は外す）。
enum ChatReplyCleaner {
    /// 先頭の「田中さん、」「@tanaka 」など。後ろが「、」・空白・改行のときだけ（「田中さんの件」は残す）。
    private static let callOut = try! NSRegularExpression(
        pattern: "^(@[^\\s、,，]+|[^\\s、。,，!?！？\\n]{1,12}(さん|様|さま))([、，,]|\\s)+")
    /// 先頭の宛先「田中さんへ」「田中さん宛て」（「田中さんへの返事」は残す）。
    private static let address = try! NSRegularExpression(
        pattern: "^[^\\s、。,，!?！？\\n]{1,12}(さん|様|さま)(へ(?!の)|宛て?)[、，,]?\\s*")
    /// 先頭の挨拶。
    private static let greeting = try! NSRegularExpression(
        pattern: "^(お疲れ様です|お疲れさまです|おつかれさまです|お疲れ様でした|お疲れさまでした|お世話になっております|お世話になります|こんにちは|おはようございます)[。！!、,，]*\\s*")
    /// 末尾の結び（文の頭から始まるときだけ）。
    private static let closing = try! NSRegularExpression(
        pattern: "(^|(?<=[。！!？?\\n]))\\s*(以上(です)?[、,，。]?\\s*)?((引き続き|何卒|どうぞ|今後とも)[、,，]?)?(よろしく|宜しく)(お願い|おねがい)(いたし|致し|し)ます[。！!]*\\s*$")
    private static let ending = try! NSRegularExpression(
        pattern: "(^|(?<=[。！!？?\\n]))\\s*以上(です)?[。！!]*\\s*$")

    /// LLM が作ったチャットの返信を使ってよいか。だめなら話した文をそのまま使う。
    /// - やり取りの文（10文字以上）を書き写していない（話した用件にもある文は別）
    /// - 数字は、話した用件かやり取りにあるものだけ（新しい日時・数を作らない）
    /// - 話した用件より極端に長くない（答えや説明を足していない）
    static func accepts(_ reply: String, points: String, context: String) -> Bool {
        let r = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !r.isEmpty else { return false }
        let compact = { (s: String) in s.filter { !$0.isWhitespace } }
        let rc = compact(r), pc = compact(points)
        for line in context.components(separatedBy: "\n") {
            let l = compact(line)
            if l.count >= 10, rc.contains(l), !pc.contains(l) { return false }
        }
        let known = Set(numbers(points) + numbers(context))
        if numbers(r).contains(where: { !known.contains($0) }) { return false }
        return rc.count <= max(pc.count * 2 + 20, 40)
    }

    /// 数字の並び（全角は半角に、桁区切りは外す）。
    private static func numbers(_ s: String) -> [String] {
        let half = s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s
        let t = half.replacingOccurrences(of: ",", with: "")
        var out: [String] = [], cur = ""
        for ch in t {
            if ch.isASCII, ch.isNumber { cur.append(ch) } else if !cur.isEmpty { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func clean(_ s: String) -> String {
        let original = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var t = original
        var changed = true
        while changed {
            changed = false
            for re in [callOut, address, greeting] {
                let r = remove(re, from: t)
                if r != t { t = r; changed = true }
            }
        }
        changed = true
        while changed {
            changed = false
            for re in [closing, ending] {
                let r = remove(re, from: t)
                if r != t { t = r; changed = true }
            }
        }
        return t.isEmpty ? original : t
    }

    private static func remove(_ re: NSRegularExpression, from t: String) -> String {
        let ns = t as NSString
        let out = re.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
