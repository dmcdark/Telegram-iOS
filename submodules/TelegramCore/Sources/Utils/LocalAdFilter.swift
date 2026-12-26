import Foundation

public enum LocalAdFilter {
    private static let accounts: Set<String> = ["tg78", "df78", "kf78", "kf3v", "tg3v", "jufuylbot"]
    private static let domains = ["78.com", "3v.com", "3v33.com"]
    private static let keywords = [
        ["百家乐", "百家樂"], ["捕鱼返水", "捕魚返水"], ["加拿大28"],
        ["六合彩"], ["满赔率", "滿賠率"], ["放心赢", "放心贏"]
    ]

    private static func isKnownLink(_ link: String) -> Bool {
        let value = link.lowercased()
        guard value.contains("78") || value.contains("3v") || value.contains("jufuylbot") else {
            return false
        }
        if value.hasPrefix("@") {
            return accounts.contains(String(value.dropFirst()))
        }
        let url = value.contains("://") ? value : "https://" + value
        guard let components = URLComponents(string: url), let host = components.host else {
            return false
        }
        if domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return true
        }
        if host == "t.me" || host == "telegram.me" || host == "www.t.me" {
            if let name = components.path.split(separator: "/").first {
                return accounts.contains(String(name))
            }
        } else if components.scheme == "tg", host == "resolve", let name = components.queryItems?.first(where: { $0.name == "domain" })?.value {
            return accounts.contains(name)
        }
        return false
    }

    public static func shouldHide(_ original: EngineRawMessage) -> Bool {
        guard let channel = original.peers[original.id.peerId] as? TelegramChannel, case .broadcast = channel.info else {
            return false
        }
        let message = original.withAppliedEphemeralReplacementMessage()
        var text = message.text
        var hasLink = false
        for attribute in message.attributes {
            if let entities = attribute as? TextEntitiesMessageAttribute {
                for entity in entities.entities {
                    switch entity.type {
                    case let .TextUrl(url):
                        if isKnownLink(url) {
                            return true
                        }
                        hasLink = true
                    case .Url, .Mention:
                        if entity.range.lowerBound >= 0, entity.range.upperBound <= message.text.utf16.count,
                           let range = Range(NSRange(entity.range), in: message.text), isKnownLink(String(message.text[range])) {
                            return true
                        }
                        hasLink = true
                    default:
                        break
                    }
                }
            } else if let markup = attribute as? ReplyMarkupMessageAttribute {
                for row in markup.rows {
                    for button in row.buttons {
                        text += "\n" + button.title
                        switch button.action {
                        case let .url(url), let .urlAuth(url, _), let .openWebView(url, _):
                            if isKnownLink(url) {
                                return true
                            }
                            hasLink = true
                        case let .copyText(payload):
                            if isKnownLink(payload) {
                                return true
                            }
                            text += "\n" + payload
                        default:
                            break
                        }
                    }
                }
            }
        }

        if text.contains("枫叶机场") || text.contains("楓葉機場") {
            let hasAdTag = text.range(of: #"(?i)#ad(?![\p{L}\p{N}_])"#, options: .regularExpression) != nil
            let hasOffer = text.range(of: #"(?i)1\s*元\s*100\s*g(?![a-z0-9])"#, options: .regularExpression) != nil
            if hasAdTag || (hasOffer && (text.contains("返佣") || text.contains("返傭"))) {
                return true
            }
        }

        // Captions and button labels can contain plain text without a URL entity.
        if text.contains("78") || text.contains("3v") || text.contains("3V") || text.contains("j") || text.contains("J") {
            let lower = text.lowercased()
            for domain in domains where lower.contains(domain) {
                let pattern = #"(?<![a-z0-9_-])"# + NSRegularExpression.escapedPattern(for: domain) + #"(?![a-z0-9_-]|\.[a-z0-9])"#
                if lower.range(of: pattern, options: .regularExpression) != nil {
                    return true
                }
            }
            for name in accounts where lower.contains(name) {
                if lower.range(of: #"(?<![a-z0-9_.-])(?:@|(?:t|telegram)\.me/)"# + name + #"(?![a-z0-9_])"#, options: .regularExpression) != nil {
                    return true
                }
            }
        }
        guard hasLink || text.contains("://") || (text.contains("/") && text.range(of: #"(?i)(?<![a-z0-9_.-])(?:t|telegram)\.me/[a-z0-9_+]"#, options: .regularExpression) != nil) else {
            return false
        }
        return keywords.lazy.filter { variants in
            variants.contains { text.contains($0) }
        }.prefix(2).count == 2
    }

    public static func visibleEntries(_ entries: [EngineRawMessageHistoryEntry]) -> [EngineRawMessageHistoryEntry] {
        var hiddenIds = Set<EngineMessage.Id>()
        var hiddenAlbums = Set<Int64>()
        for entry in entries where shouldHide(entry.message) {
            hiddenIds.insert(entry.message.id)
            if let key = entry.message.groupingKey {
                hiddenAlbums.insert(key)
            }
        }
        guard !hiddenIds.isEmpty else {
            return entries
        }
        return entries.filter { entry in
            !hiddenIds.contains(entry.message.id) && !(entry.message.groupingKey.map(hiddenAlbums.contains) ?? false)
        }
    }
}
