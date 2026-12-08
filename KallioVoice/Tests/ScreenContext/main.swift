// ScreenContext（画面の文字認識の行から本文の列を取り出す）の単体テスト。scripts/test-phonetic.sh で実行する。
import CoreGraphics
import Foundation

func L(_ t: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 200) -> ScreenContext.Line {
    ScreenContext.Line(text: t, frame: CGRect(x: x, y: y, width: w, height: 16))
}
var ng = 0
func check(_ name: String, _ got: String, _ expect: String) {
    if got == expect { print("OK   \(name)") } else { print("NG   \(name)\n  結果: \(got.replacingOccurrences(of: "\n", with: "⏎"))\n  期待: \(expect.replacingOccurrences(of: "\n", with: "⏎"))"); ng += 1 }
}
// メール：左のメニュー（短い行）と本文（長い行）。本文の列から右（日時）だけを残す。
let mail = [L("受信トレイ 12", 20, 80), L("スター付き", 20, 110), L("送信済み", 20, 140), L("下書き 3", 20, 170),
            L("見積書の件", 300, 40), L("鈴木 花子", 300, 80, 80), L("12月8日 11:02", 900, 80, 120),
            L("お疲れさまです。鈴木です。", 300, 120), L("見積書を添付します。金額は 480,000円です。", 301, 150, 400),
            L("12月15日までにご返信ください。", 299, 180, 300)]
check("メール", ScreenContext.text(mail, windowWidth: 1440),
      "見積書の件\n鈴木 花子 12月8日 11:02\nお疲れさまです。鈴木です。\n見積書を添付します。金額は 480,000円です。\n12月15日までにご返信ください。")
// チャット：左のメニュー、一覧（相手と最後の発言）、やり取り。やり取りの列の方が文字が多い。
let chat = [L("アクティビティ", 10, 20), L("チャット", 10, 50),
            L("高橋 直人", 100, 60), L("資料ありがとうございます", 100, 80),
            L("小林 大輔", 400, 80, 70), L("9:30", 480, 80, 40), L("西中さん、MID サーバーは誰が用意しますか？", 400, 100, 400),
            L("高橋 直人", 400, 130, 70), L("9:40", 480, 130, 40), L("ありがとうございます。終わったら Discovery の設定に進みましょう", 400, 150, 500)]
check("チャット", ScreenContext.text(chat, windowWidth: 1440),
      "小林 大輔 9:30\n西中さん、MID サーバーは誰が用意しますか？\n高橋 直人 9:40\nありがとうございます。終わったら Discovery の設定に進みましょう")
// 列が1つだけ
check("1列", ScreenContext.text([L("こんにちは", 50, 10), L("よろしく", 52, 30)], windowWidth: 800), "こんにちは\nよろしく")
check("空", ScreenContext.text([], windowWidth: 800), "")
print(ng == 0 ? "すべて合格" : "不合格 \(ng)件")
exit(ng == 0 ? 0 : 1)
