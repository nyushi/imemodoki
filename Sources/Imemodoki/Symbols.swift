enum Symbols {
    static let normal = [
        "[": "「", "]": "」", "(": "（", ")": "）", "{": "｛", "}": "｝",
        "/": "・", ":": "：", ";": "；", "<": "＜", ">": "＞", "~": "〜"
    ]
    private static let special = [
        "h": "←", "j": "↓", "k": "↑", "l": "→",
        ",": "‥", ".": "…", "/": "・", "-": "〜", "[": "『", "]": "』",
        "(": "（", ")": "）", " ": "　", "¥": "￥"
    ]
    static func prefixed(_ key: String) -> String? {
        if let value = special[key] { return value }
        guard key.utf8.count == 1, let n = key.utf8.first, (33...126).contains(n),
              !(65...90).contains(n), !(97...122).contains(n) else { return nil }
        return String(UnicodeScalar(Int(n) + 0xFEE0)!)
    }
}
