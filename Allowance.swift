import Foundation

enum Allowance {
    // Release timestamp from the official news feed, in UTC.
    static let launch = ISO8601DateFormatter().date(from:"2026-12-11T19:00:00Z")!

    static func eligible(model:String, tier:String?, date:Date, limits:Object?) -> Bool {
        model == "gpt-6.3-astra" && tier == "standard" && date >= launch && included(limits)
    }

    static func included(_ limits:Object?) -> Bool {
        guard
              let limits, limits["limit_id"] as? String == "codex",
              let plan = limits["plan_type"] as? String,
              ["plus","pro","promax","business","team"].contains(plan.lowercased()),
              let credits = limits["credits"] as? Object,
              let hasCredits = credits["has_credits"] as? Bool, credits["unlimited"] as? Bool == false,
              !hasCredits || ["plus","pro","promax"].contains(plan.lowercased()),
              limits["rate_limit_reached_type"] is NSNull,
              limits["spend_control_reached"] as? Bool != true,
              let primary = limits["primary"] as? Object else { return false }
        let windows = [primary,limits["secondary"] as? Object,limits["individual_limit"] as? Object]
        return windows.compactMap { $0 }.allSatisfy {
            guard let percent = ($0["used_percent"] as? NSNumber)?.doubleValue else { return false }
            return (0..<100).contains(percent)
        }
    }
}

enum PolicySource: String, CaseIterable {
    case launch, help, news
    var label:String {
        switch self {
        case .launch: return "Astra 发布公告"
        case .help: return "套餐额度说明"
        case .news: return "模型发布动态"
        }
    }
    var url: URL {
        switch self {
        case .launch: return URL(string:"https://openai.com/index/introducing-gpt-6-3-astra/")!
        case .help: return URL(string:"https://help.openai.com/en/articles/20001275-chatgpt-work-and-codex")!
        case .news: return URL(string:"https://openai.com/news/rss.xml")!
        }
    }

    func extract(_ page:String) -> [String]? {
        if self == .news {
            guard page.contains("<rss"),page.contains("</rss>") else { return nil }
            let links = page.components(separatedBy:"<link>").dropFirst().compactMap { part -> String? in
                guard let end = part.range(of:"</link>") else { return nil }
                let value = String(part[..<end.lowerBound])
                guard value.range(of:#"^https://openai\.com/index/(introducing-|launching-)?gpt-[a-z0-9-]+/?$"#,options:.regularExpression) != nil else { return nil }
                return value
            }
            return links.isEmpty ? nil : Array(links.prefix(10))
        }
        guard page.contains("</html>"),page.contains("GPT") else { return nil }
        let paragraphs = page.components(separatedBy:"</p>").compactMap { part -> String? in
            guard let tag = part.range(of:#"<p(?:\s[^>]*)?>"#,options:[.regularExpression,.backwards]) else { return nil }
            let text = part[tag.upperBound...].replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
                .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
                .replacingOccurrences(of:"‑",with:"-").trimmingCharacters(in:.whitespacesAndNewlines)
            guard text.count < 1400,
                  text.range(of:"usage|allowance|credits|limits|pricing|discount",options:[.regularExpression,.caseInsensitive]) != nil,
                  text.range(of:"GPT-|Astra|Sol|Codex|Plus|Pro plan|Business",options:[.regularExpression,.caseInsensitive]) != nil else { return nil }
            return text
        }
        return paragraphs.isEmpty ? nil : Set(paragraphs).sorted()
    }

    static func fetch() async -> [String:[String]] {
        await withTaskGroup(of:(String,[String]?).self) { group in
            for source in allCases {
                group.addTask {
                    guard let page = try? await OfficialPrices.download(source.url) else { return (source.rawValue,nil) }
                    return (source.rawValue,source.extract(page))
                }
            }
            var result = [String:[String]]()
            for await (key,value) in group { result[key] = value }
            return result
        }
    }
}

extension PriceBook {
    mutating func recordPolicies(_ incoming:[String:[String]], at date:Date) {
        var saved = policies ?? [:]
        var changes = [String]()
        for source in PolicySource.allCases {
            guard let entries = incoming[source.rawValue], !entries.isEmpty else { continue }
            if let prior = saved[source.rawValue] {
                let additions = entries.filter { !prior.contains($0) }
                changes += additions.map { source.label+"更新  "+$0 }
                if source != .news {
                    changes += prior.filter { !entries.contains($0) }.map { source.label+"移除原文  "+$0 }
                }
            }
            saved[source.rawValue] = entries
        }
        policies = saved
        if incoming.count == PolicySource.allCases.count { policyChecked = date }
        if !changes.isEmpty, let last = versions.last {
            versions.append(PriceVersion(effective:date,rates:last.rates,changes:changes))
            unread = true
        }
    }
}
