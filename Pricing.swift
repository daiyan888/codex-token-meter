import Foundation

typealias Rates = [String:[Double]]

struct PriceVersion: Codable {
    let effective: Date
    let rates: Rates
    let changes: [String]
}

struct PriceBook: Codable {
    var versions: [PriceVersion]
    var checked: Date?
    var policies: [String:[String]]?
    var policyChecked: Date?
    var nextCheck: Date { checked?.addingTimeInterval(2 * 3600) ?? .distantPast }
    func dueForConversation(at start:Date) -> Bool {
        guard let checked else { return true }
        return start.timeIntervalSince(checked) >= 30 * 60
    }

    func automaticCheck(at now:Date, retry:Date?, calendar:Calendar = .current) -> Date {
        let policyDue = policyChecked?.addingTimeInterval(2 * 3600) ?? .distantPast
        let due = max(now, retry ?? min(nextCheck,policyDue))
        if calendar.component(.hour,from:due) >= 9 { return due }
        return calendar.date(bySettingHour:9,minute:0,second:0,of:due) ?? due.addingTimeInterval(3600)
    }

    func changes(since previous:PriceBook) -> [String] {
        versions.dropFirst(previous.versions.count).flatMap { $0.changes }
    }
    var promotions: [String] = []
    var unread = false

    init(seed: Prices) {
        versions = [PriceVersion(effective:Date(timeIntervalSince1970:0),rates:seed.rates,changes:[])]
    }

    static func load(_ url: URL, seed: Prices) throws -> Self {
        if !FileManager.default.fileExists(atPath:url.path) { return Self(seed:seed) }
        let book = try JSONDecoder().decode(Self.self,from:Data(contentsOf:url))
        guard !book.versions.isEmpty, book.versions.allSatisfy({ !$0.rates.isEmpty && $0.rates.values.allSatisfy(validRate) })
        else { throw PriceError.invalid }
        return book
    }

    func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(self).write(to:url,options:.atomic)
    }

    // The public API notice states March 1 at midnight Pacific, before daylight saving.
    static let ultraEnd = ISO8601DateFormatter().date(from:"2027-03-01T08:00:00Z")!
    static func hasUltraNotice(_ offers:[String]) -> Bool {
        offers.contains { $0.contains("GPT-6.2 Astra and Sol") && $0.contains("February 28, 2027")
            && $0.contains("Starting March 1, Ultrafast costs 6×") }
    }
    mutating func applyScheduled(at date:Date) throws {
        guard date >= Self.ultraEnd, let old = versions.last, old.effective < Self.ultraEnd,
              Self.hasUltraNotice(promotions) else { return }
        let lastCheck = checked
        try apply(old.rates,offers:nil,at:Self.ultraEnd)
        checked = lastCheck
    }

    mutating func apply(_ input: Rates, offers:[String]?, at date:Date) throws {
        var incoming = input
        if date >= Self.ultraEnd && Self.hasUltraNotice(offers ?? promotions) {
            for model in ["gpt-6.2-astra","gpt-6.2-sol"] {
                let key = model+" · ultrafast"
                if let base = incoming[model], let ultra = incoming[key], ultra.count == base.count, zip(ultra,base).allSatisfy({ abs($0 - $1 * 3) < 1e-8 }) {
                    incoming[key] = base.map { $0 * 6 }
                }
            }
        }
        guard let old = versions.last, date >= old.effective, !incoming.isEmpty,
              incoming.values.allSatisfy(validRate) else { throw PriceError.invalid }
        var changes = [String]()
        for key in incoming.keys.sorted() {
            guard let next = incoming[key], next != old.rates[key] else { continue }
            if let prior = old.rates[key] {
                let up = zip(prior,next).contains { $0 < $1 }
                let down = zip(prior,next).contains { $0 > $1 }
                let kind = up && down ? "调价" : (up ? "涨价" : "降价")
                changes.append("\(kind) \(key)  \(formatRate(prior)) → \(formatRate(next))")
            } else {
                changes.append("新增 \(key)  \(formatRate(next))")
            }
        }
        if let offers {
            changes += offers.filter { !promotions.contains($0) }.map { "优惠信息更新  "+$0 }
            changes += promotions.filter { !offers.contains($0) }.map { "官网不再列出  "+$0 }
            promotions = offers
        }
        if !changes.isEmpty {
            versions.append(PriceVersion(effective:date,rates:old.rates.merging(incoming){ _,new in new },changes:changes))
            unread = true
        }
        checked = date
    }
}

func formatRate(_ p:[Double]) -> String {
    p.map { String(format:"$%.6g",$0) }.joined(separator:" / ")
}

private func validRate(_ p:[Double]) -> Bool {
    p.count == 4 && p.allSatisfy { $0.isFinite && $0 > 0 && $0 < 100000 } &&
        p[1] <= p[0] && p[2] >= p[0] && p[3] >= p[0]
}

enum PriceError: Error { case invalid, unavailable }

enum OfficialPrices {
    static let api = URL(string:"https://developers.openai.com/api/docs/pricing")!
    static let codex = URL(string:"https://learn.chatgpt.com/docs/pricing")!

    static func download(_ url:URL) async throws -> String {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 35
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration:configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data,response) = try await session.data(from:url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url?.scheme == "https", response.url?.host == url.host,
              data.count < 8_000_000, let page = String(data:data,encoding:.utf8)
        else { throw PriceError.unavailable }
        return page
    }

    // The official pricing tables embed Astro tuples [type, value].
    static func parse(_ page:String) throws -> Rates {
        var result = Rates()
        let tiers = ["standard","fast","ultrafast","batch"]
        let pattern = try NSRegularExpression(pattern:#"props="([^"]*?&quot;tier&quot;[^"]*)""#)
        for match in pattern.matches(in:page,range:NSRange(page.startIndex...,in:page)) {
            guard let range = Range(match.range(at:1),in:page) else { continue }
            let raw = page[range].replacingOccurrences(of:"&quot;",with:"\"")
            guard let table = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? Object,
                  let tier = (table["tier"] as? [Any])?.last as? String, tiers.contains(tier),
                  let rows = (table["rows"] as? [Any])?.last as? [[Any]] else { continue }
            for row in rows {
                guard let cells = row.last as? [[Any]], let model = cells.first?.last as? String,
                      model.range(of:#"^gpt-[a-z0-9.-]+$"#,options:.regularExpression) != nil,
                      cells.count == 5 else { continue }
                let values = cells.dropFirst().compactMap { $0.last as? Double }
                guard values.count == 4 else { throw PriceError.invalid }
                let rate = [values[0],values[1],values[3],values[2]]
                let key = tier == "standard" ? model : model+" · "+tier
                guard validRate(rate), result[key] == nil else { throw PriceError.invalid }
                result[key] = rate
            }
        }
        guard result["gpt-6.3-astra"] != nil, result["gpt-6.3-astra · fast"] != nil,
              result["gpt-6.2-sol · batch"] != nil, result["gpt-6.2-sol · ultrafast"] != nil
        else { throw PriceError.invalid }
        return result
    }

    static func offers(_ html:String) -> [String] {
        let paragraphs = html.components(separatedBy:"<p>").dropFirst()
        return paragraphs.compactMap { part in
            guard let end = part.range(of:"</p>") else { return nil }
            let text = part[..<end.lowerBound].replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
                .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
            guard text.count < 800, text.range(of:"promotional|discount|below Standard|Standard rate through|limited.time|% off",options:[.caseInsensitive,.regularExpression]) != nil else { return nil }
            return text
        }
    }
}

extension OfficialPrices {
    static func fetch() async throws -> (Rates,[String]?) {
        async let codexPage = try? download(codex)
        let page = try await download(api)
        let rates = try parse(page)
        guard let second = await codexPage, second.contains("GPT-6") else { return (rates,nil) }
        return (rates,Set(offers(page)+offers(second)).sorted())
    }
}
