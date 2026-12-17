import Foundation
import SQLite3

struct Prices: Decodable {
    var rates: Rates
    var history = [PriceVersion]()
    var modes = [String:String]()
    enum CodingKeys: String, CodingKey { case rates }

    func rate(_ key:String, at date:Date) -> [Double]? {
        let table = history.last(where:{ $0.effective <= date })?.rates ?? rates
        return table[key]
    }
}

struct Usage: Codable, Equatable {
    var input = 0, cached = 0, output = 0, write = 0, unknown = 0
    var usd = 0.0
    var assumed = 0
    var eligibleTokens = 0
    var eligibleUSD = 0.0
    var weeklyEstimate: Double?
    var coveredTokens: Int?
    var weeklyLabel: String {
        guard let weeklyEstimate else { return total > 0 ? "校准中" : "—" }
        let value = weeklyEstimate < 0.01 ? "<0.01%" : String(format:"≈%.2f%%",weeklyEstimate)
        return value + ((coveredTokens ?? 0) < total ? "*" : "")
    }
    var weeklyHelp: String {
        "按账号、套餐、模型和速度估算，合计可跨周。并发或其他设备会影响精度。\n覆盖 " +
        (coveredTokens ?? 0).formatted() + " / " + total.formatted() + " tokens。* 仅含已校准部分。"
    }
    // Only derived summaries carry subscription costs. Never add tariff equivalents to them.
    var subscriptionUSD: Double?
    var subscriptionTokens: Int?
    var originalUSD: Double { (usd - eligibleUSD) + eligibleUSD / 3 }
    var equivalentUSD: Double { subscriptionUSD ?? originalUSD }
    var partialCost: Bool { subscriptionUSD != nil && (subscriptionTokens ?? 0) < total }
    var costHelp: String {
        let base = String(format:"原套餐等价 $%.3f",originalUSD)
        guard subscriptionUSD != nil else { return "未分摊，沿用" + base }
        return "订阅成本估算 · 已覆盖 " + (subscriptionTokens ?? 0).formatted() + " / " +
            total.formatted() + " tokens\n" + base + " · 不代表实际扣款"
    }
    var cacheTokens: Int { cached + write }
    var uncachedInput: Int { max(0,input - cacheTokens) }
    var compactInput: String { Self.compact(uncachedInput) + "+" + Self.compact(cacheTokens) }
    static func compact(_ tokens: Int) -> String {
        guard tokens >= 1000 else { return String(tokens) }
        let units = ["", "K", "M", "B", "T"]
        var value = Double(tokens)
        var index = 0
        while value >= 999.95 && index < units.count - 1 {
            value /= 1000
            index += 1
        }
        let rounded = (value * 10).rounded() / 10
        return (rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)) + units[index]
    }
    var total: Int { input + output }
    static func + (a: Self, b: Self) -> Self {
        Self(input:a.input+b.input, cached:a.cached+b.cached, output:a.output+b.output,
             write:a.write+b.write, unknown:a.unknown+b.unknown, usd:a.usd+b.usd, assumed:a.assumed+b.assumed,
             eligibleTokens:a.eligibleTokens+b.eligibleTokens,eligibleUSD:a.eligibleUSD+b.eligibleUSD,
             weeklyEstimate:a.weeklyEstimate == nil && b.weeklyEstimate == nil ? nil : (a.weeklyEstimate ?? 0)+(b.weeklyEstimate ?? 0),
             coveredTokens:a.coveredTokens == nil && b.coveredTokens == nil ? nil : (a.coveredTokens ?? 0)+(b.coveredTokens ?? 0),
             subscriptionUSD:a.subscriptionUSD == nil && b.subscriptionUSD == nil ? nil : (a.subscriptionUSD ?? 0)+(b.subscriptionUSD ?? 0),
             subscriptionTokens:a.subscriptionTokens == nil && b.subscriptionTokens == nil ? nil : (a.subscriptionTokens ?? 0)+(b.subscriptionTokens ?? 0))
    }
    func delta(from old: Self, price: [Double]?) -> Self {
        let base = total < old.total ? Self() : old
        var u = Self(input:input-base.input, cached:cached-base.cached,
                     output:output-base.output, write:write-base.write)
        guard let p = price, p.count == 4 else { u.unknown = u.total; return u }
        u.usd = (Double(u.uncachedInput)*p[0] + Double(u.cached)*p[1]
                 + Double(u.output)*p[2] + Double(u.write)*p[3])/1e6
        return u
    }
}

struct Key: Hashable, Codable {
    let day, model, turn: String
}
struct Turn: Hashable {
    let session, id: String
}
struct Summary {
    var analysis = QuotaAnalysis()
    var monthlyFees = [String:Double]()
    var signedIn = Account.unknown
    var displayName:String?
    var scope = Account.current
    var accounts = [String]()
    var plans = [String:String]()
    var quotas = [String:QuotaSnapshot]()
    var quotaKey:String { scope == Account.current ? signedIn : scope }
    var archiveErrors = 0
    var today = Usage(), month = Usage(), all = Usage()
    var sessions = [String:Usage](), projects = [String:Usage](), models = [String:Usage]()
    var turns = [Turn:Usage](), titles = [String:String]()
    var latest: Turn?
    var alerts = [Turn]()
    var conversationStarted: Date?
    var errors = 0
}

typealias Object = [String:Any]
final class Log {
    var offset: UInt64 = 0
    var inode: UInt64 = 0
    var id = "", session = "", project = "", model = "未知", turn = ""
    var primary = false
    var account = Account.unknown
    var plan: String?
    var planDate: Date?
    var localTurn = ""
    var contextSpeed: String?
    var last = Usage()
    var buckets = [Key:Usage]()
    var latestUsage: (turn: String, date: Date)?
    var completed = [String:String]()
    var composerStart: Date?
    var starts = [String:Date]()
    var dates = [String:Date]()
    var turnPlans = [String:String]()
    var observations = [QuotaObservation]()
    var quotas = [String:QuotaSnapshot]()
    var errors = 0
    static let parser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions.insert(.withFractionalSeconds)
        return f
    }()
    static func day(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year,.month,.day], from:date)
        return String(format:"%04d-%02d-%02d",parts.year!,parts.month!,parts.day!)
    }
    func consume(_ line: Data, prices: Prices) {
        // Avoid decoding message bodies and tool results.
        let head = String(decoding:line.prefix(160),as:UTF8.self)
        guard line.count <= 512 || head.contains("session_meta") || head.contains("turn_context") ||
              head.contains("token_count") || head.contains("task_started") ||
              head.contains("task_complete") else { return }
        guard let row = try? JSONSerialization.jsonObject(with:line) as? Object,
              let p = row["payload"] as? Object, let stamp = row["timestamp"] as? String
        else { errors += 1; return }
        let root = p["root_turn_id"] as? String ?? p["turn_id"] as? String
        switch row["type"] as? String {
        case "session_meta":
            // Forked transcripts can replay parent metadata after their own header.
            guard id.isEmpty else { return }
            id = p["id"] as? String ?? ""
            account = Account.key(p["creator_account_id"] as? String)
            session = p["session_id"] as? String ?? id
            primary = id == session && (p["source"] as? Object)?["subagent"] == nil
            project = p["cwd"] as? String ?? "未知"
        case "turn_context":
            localTurn = p["turn_id"] as? String ?? localTurn
            contextSpeed = speed(p["service_tier"] as? String)
            model = p["model"] as? String ?? "未知"
            turn = root ?? turn
        case "event_msg":
            switch p["type"] as? String {
            case "task_started":
                turn = root ?? ""
                localTurn = p["turn_id"] as? String ?? turn
                contextSpeed = nil
                if primary, let attribution = p["turn_attribution"] as? Object,
                   attribution["turn_trigger"] as? String == "composer",
                   let date = Self.parser.date(from:stamp) ?? ISO8601DateFormatter().date(from:stamp) {
                    composerStart = date
                    if !turn.isEmpty { starts[turn] = date }
                }
            case "task_complete":
                if primary { completed[root ?? turn] = stamp }
            case "token_count":
                guard let info = p["info"] as? Object,
                      let t = info["total_token_usage"] as? Object else { return }
                guard let input = t["input_tokens"] as? Int, let output = t["output_tokens"] as? Int,
                      let date = Self.parser.date(from:stamp) ?? ISO8601DateFormatter().date(from:stamp)
                else { errors += 1; return }
                if primary, let limits = p["rate_limits"] as? Object,
                   let snapshot = QuotaSnapshot.fromLog(limits,at:date) {
                    quotas[turn] = snapshot
                }
                if let raw = (p["rate_limits"] as? Object)?["plan_type"] as? String {
                    plan = ["pro":"Pro","promax":"Pro Max","plus":"Plus","business":"Business",
                            "team":"Team","enterprise":"Enterprise","free":"Free"][raw] ?? raw
                    planDate = date
                    turnPlans[turn] = plan
                }
                let now = Usage(input:input, cached:t["cached_input_tokens"] as? Int ?? 0,
                                output:output, write:t["cache_write_input_tokens"] as? Int ?? 0)
                let name = info["model"] as? String ?? model
                let tier = speed(info["service_tier"] as? String) ?? speed(p["service_tier"] as? String)
                    ?? contextSpeed ?? prices.modes[id+"/"+localTurn]
                let inherited = !primary && !turn.isEmpty && !session.isEmpty ? prices.modes[session+"/"+turn] : nil
                let resolved = tier ?? inherited
                let mode = resolved ?? "standard"
                let keyName = mode == "standard" ? name : name+" · "+mode
                let rate = prices.rate(keyName,at:date)
                var change = now.delta(from:last,price:rate)
                if resolved == nil { change.assumed = change.total }
                if change.unknown == 0, Allowance.eligible(model:name,tier:resolved,date:date,limits:p["rate_limits"] as? Object) {
                    change.eligibleTokens = change.total
                    change.eligibleUSD = change.usd
                }
                last = now
                if change.total > 0 {
                    if date >= Date().addingTimeInterval(-28*86400) {
                        observations.append(QuotaObservation(date:date,turn:turn,model:keyName,
                            usage:change,limits:p["rate_limits"] as? Object,rate:rate))
                    }
                    dates[turn] = date
                    latestUsage = (turn, date)
                    let key = Key(day:Self.day(date), model:keyName, turn:turn)
                    buckets[key] = buckets[key,default:Usage()] + change
                }
            default: break
            }
        default: break
        }
    }
    func read(_ url: URL, prices: Prices) throws {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        try file.seek(toOffset:offset)
        var pending = Data()
        while let chunk = try file.read(upToCount:512*1024), !chunk.isEmpty {
            pending.append(chunk)
            while let end = pending.firstIndex(of:10) {
                consume(pending[..<end],prices:prices)
                offset += UInt64(end-pending.startIndex+1)
                pending.removeFirst(end-pending.startIndex+1)
            }
        }
    }
}

// Codex can retain a separate last route for each signed-in account.
struct DesktopRoute {
    private var previous = [String:String]()
    private var owner: String?
    private var lastActivity:Int64 = 0
    private(set) var session: String?

    mutating func refresh(home: URL, account:String = Account.unknown) -> Bool {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let path = home.appendingPathComponent(".codex-global-state.sqlite").path
        guard sqlite3_open_v2(path,&db,SQLITE_OPEN_READONLY,nil) == SQLITE_OK else { return false }
        let query = """
            SELECT r.scope, r.value, a.value, w.value FROM settings r
            LEFT JOIN settings w ON w.scope=r.scope AND w.key='settings-workspace-owner-v1'
            LEFT JOIN settings a ON a.scope = r.scope AND a.key = 'thread-user-activity-times-v1'
            WHERE r.key = 'desktop-last-route-v1' AND r.scope LIKE 'electron-owner-atoms:%'
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db,query,-1,&statement,nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        var routes = [String:String]()
        var activity = [String:Int64]()
        var recent = [String:String]()
        var mapped = Set<String>()
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { return false }
            let scope = String(cString:sqlite3_column_text(statement,0))
            if account != Account.unknown, let bytes = sqlite3_column_text(statement,3),
               let mapping = try? JSONSerialization.jsonObject(with:Data(String(cString:bytes).utf8)) as? Object {
                let owners = mapping.keys.compactMap { (try? JSONDecoder().decode([String].self,from:Data($0.utf8)))?.first }
                if !owners.isEmpty {
                    guard owners.contains(where:{ Account.key($0) == account }) else { continue }
                    mapped.insert(scope)
                }
            }
            let raw = String(cString:sqlite3_column_text(statement,1))
            // Sidebar navigation wraps the same route in an object with row metadata.
            let saved = try? JSONSerialization.jsonObject(with:Data(raw.utf8),options:.fragmentsAllowed)
            guard let route = (saved as? String) ?? ((saved as? Object)?["route"] as? String) else { continue }
            routes[scope] = route
            if let bytes = sqlite3_column_text(statement,2),
               let times = try? JSONDecoder().decode([String:Int64].self,from:Data(String(cString:bytes).utf8)) {
                activity[scope] = times.values.max()
                if let key = times.max(by:{ $0.value < $1.value })?.key,
                   let parts = try? JSONDecoder().decode([String].self,from:Data(key.utf8)),
                   parts.count == 2, parts[0] == "local", let id = UUID(uuidString:parts[1]) {
                    recent[scope] = id.uuidString.lowercased()
                }
            }
        }
        guard !routes.isEmpty else { return false }
        let changed = routes.keys.filter { routes[$0] != previous[$0] }
        if !changed.isEmpty || owner.flatMap({ routes[$0] }) == nil {
            let candidates = changed.isEmpty ? Array(routes.keys) : changed
            owner = candidates.max { activity[$0,default:0] < activity[$1,default:0] }
        }
        let cold = previous.isEmpty
        previous = routes
        guard let owner, let route = routes[owner] else { return false }
        // A restored desktop can keep the former route while the composer is already active elsewhere.
        let activityTime = activity[owner,default:0]
        defer { lastActivity = activityTime }
        if ((cold && !mapped.contains(owner)) || changed.isEmpty), activityTime > lastActivity, let id = recent[owner] {
            guard id != session else { return false }
            session = id
            return true
        }
        guard cold || !changed.isEmpty else { return false }
        let parts = route.split(whereSeparator:{ "/?#".contains($0) })
        guard parts.count >= 2, parts[0] == "local",
              let id = UUID(uuidString:String(parts[1]))?.uuidString.lowercased(),
              id != session else { return false }
        session = id
        return true
    }
}

final class Meter {
    let home: URL
    var prices: Prices
    var tierIndex: TierIndex
    private var needsScan = false
    func apply(_ versions:[PriceVersion]) {
        prices.history = versions
        logs.removeAll()
        needsScan = true
    }
    var logs = [String:Log]()
    var seen = Set<Turn>()
    let startup: Date
    private var lastConversation: Date
    private var route = DesktopRoute()
    private var signedIn: String?
    private var displayName:String?
    private var loginSince = Date.distantFuture
    private var scope = Account.current
    let archive: UsageArchive
    func desktopRestarted() {
        route = DesktopRoute()
        needsScan = true
    }
    private var readings = [String:[WeekReading]]()
    private static let readingKey = "accountWeeklyChecksV3"
    func restoreReadings(defaults:UserDefaults = .standard) {
        if let data = defaults.data(forKey:Self.readingKey),
           let saved = try? JSONDecoder().decode([String:[WeekReading]].self,from:data) {
            readings = saved
        }
    }
    func recordCheck(account:String,snapshot:QuotaSnapshot,defaults:UserDefaults = .standard) {
        guard account != Account.unknown, account != Account.all,
              let week = snapshot.windows.first(where:{ $0.windowDurationMins == 10080 }),
              let reset = week.resetsAt, reset > snapshot.date.timeIntervalSince1970,
              (0...100).contains(week.usedPercent),
              snapshot.date > (readings[account]?.last?.date ?? .distantPast) else { return }
        let point = WeekReading(date:snapshot.date,reset:reset,used:week.usedPercent)
        let cutoff = snapshot.date.addingTimeInterval(-8*86400)
        readings = readings.compactMapValues { rows in
            let recent = rows.filter { $0.date >= cutoff }
            return recent.isEmpty ? nil : recent
        }
        var rows = readings[account] ?? []
        if let last = rows.last, point.date.timeIntervalSince(last.date) < 60,
           point.used == last.used, abs(point.reset-last.reset) <= 60 { return }
        rows.append(point)
        readings[account] = rows
        if let data = try? JSONEncoder().encode(readings) {
            defaults.set(data,forKey:Self.readingKey)
        }
        needsScan = true
    }
    var monthlyFees = [String:Double]() { didSet { needsScan = true } }
    func selectAccount(_ value:String) {
        scope = value
        needsScan = true
    }
    private var nextScan = 0.0
    func poll() -> Summary? {
        let profile = Account.profile(home:home)
        let account = profile.key
        if displayName != profile.name {
            displayName = profile.name
            needsScan = true
        }
        if signedIn != account {
            if signedIn != nil { scope = Account.current }
            // Never transfer the entire session when a different account resumes it.
            let login = home.appendingPathComponent("auth.json")
            loginSince = (try? login.resourceValues(forKeys:[.contentModificationDateKey]))?.contentModificationDate ?? Date()
            signedIn = account
            route = DesktopRoute()
            needsScan = true
        }
        let switched = route.refresh(home:home,account:account)
        let now = ProcessInfo.processInfo.systemUptime
        guard switched || needsScan || now >= nextScan else { return nil }
        let changed = tierIndex.refresh(home:home)
        if !changed.isEmpty {
            prices.modes = tierIndex.values
            logs = logs.filter { !changed.contains($0.value.id) && !changed.contains($0.value.session) }
        }
        nextScan = now + 2.8
        defer { needsScan = false }
        return scan(force:switched || needsScan || !changed.isEmpty)
    }
    private var previousArchiveErrors = 0
    var previousDay = "", previousErrors = -1
    init(home:URL, prices:Prices, startup:Date = Date(), tierCache:URL? = nil, archiveDirectory:URL? = nil) {
        archive = UsageArchive(directory:archiveDirectory)
        self.home = home; self.prices = prices; self.startup = startup
        lastConversation = startup
        tierIndex = TierIndex(cache:tierCache)
        self.prices.modes = tierIndex.values
    }
    func scan(force:Bool = false) -> Summary? {
        let fm = FileManager.default
        var errors = 0, changed = force
        var paths = Set<String>()
        let root = home.appendingPathComponent("sessions")
        let files = fm.enumerator(at:root,includingPropertiesForKeys:[.fileSizeKey],
            errorHandler:{ _,_ in errors += 1; return true })
        if files == nil { errors += 1 }
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "jsonl" else { continue }
            let path = url.path
            paths.insert(path)
            do {
                let attrs = try fm.attributesOfItem(atPath:path)
                let size = attrs[.size] as! UInt64, inode = attrs[.systemFileNumber] as! UInt64
                var log = logs[path] ?? Log()
                if log.offset > size || log.inode != inode { log = Log(); log.inode = inode }
                if log.offset != size || logs[path] !== log {
                    changed = true
                    try autoreleasepool { try log.read(url,prices:prices) }
                    logs[path] = log
                    archive.capture(log,login:signedIn ?? Account.unknown,since:loginSince)
                }
                errors += log.errors
            } catch { errors += 1 }
        }
        if errors == 0 && paths.count != logs.count {
            logs = logs.filter { paths.contains($0.key) }
            changed = true
        }
        let archiveErrors = archive.flush()
        if archiveErrors != previousArchiveErrors { changed = true; previousArchiveErrors = archiveErrors }
        let day = Log.day(Date())
        guard changed || day != previousDay || errors != previousErrors else { return nil }
        previousDay = day; previousErrors = errors
        var s = Summary()
        s.errors = errors
        s.archiveErrors = archiveErrors
        s.signedIn = signedIn ?? Account.profile(home:home).key
        s.displayName = displayName
        s.scope = scope
        let owner = scope == Account.current ? s.signedIn : scope
        let records = archive.records.values.flatMap { $0.parts(root:archive.records[$0.session]) }
        var accounts = Set(records.map(\.account))
        if s.signedIn != Account.unknown { accounts.insert(s.signedIn) }
        s.accounts = accounts.sorted()
        var planTimes = [String:Date]()
        for entry in records {
            if let plan = entry.plan, let time = entry.planDate, time > planTimes[entry.account,default:.distantPast] {
                s.plans[entry.account] = plan
                planTimes[entry.account] = time
            }
        }
        // Background tasks can retain a thread creator from another login.
        // Keep the selected billing profile stable without repricing mismatched events.
        for key in s.accounts {
            let configured = ["Pro","Pro Max","Plus","Business"].filter { monthlyFees[Subscription.key(key,$0)] != nil }
            if configured.count == 1 && ["Pro","Pro Max"].contains(s.plans[key] ?? "") &&
                ["Pro","Pro Max"].contains(configured[0]) { s.plans[key] = configured[0] }
        }
        let visible = records.filter { owner == Account.all || $0.account == owner }
        let visibleRoots = Set(visible.filter(\.primary).map(\.session))
        var selected = owner == s.signedIn || owner == Account.all ? route.session : nil
        if let id = selected, let root = archive.records[id], root.account != s.signedIn, root.owners?.values.contains(s.signedIn) != true { selected = nil }
        for log in logs.values {
            for (turn,snapshot) in log.quotas {
                let key = archive.records[log.session]?.owners?[turn] ?? log.account
                if let plan = log.turnPlans[turn], let expected = s.plans[key], plan != expected,
                   monthlyFees[Subscription.key(key,expected)] != nil,
                   monthlyFees[Subscription.key(key,plan)] == nil { continue }
                if key != Account.unknown && snapshot.date > (s.quotas[key]?.date ?? .distantPast) {
                    s.quotas[key] = snapshot
                }
            }
            if let date = log.composerStart, date > lastConversation {
                lastConversation = date
                s.conversationStarted = date
            }
        }
        if let data = try? Data(contentsOf:home.appendingPathComponent("session_index.jsonl")) {
            for line in data.split(separator:10) {
                if let row = try? JSONSerialization.jsonObject(with:line) as? Object,
                   let id = row["id"] as? String, let name = row["thread_name"] as? String, visibleRoots.contains(id) {
                    s.titles[id] = name
                }
            }
        }
        var projects = [String:String]()
        for log in visible where log.primary { projects[log.session] = log.project }
        var latestDate = Date.distantPast
        var done = [(Turn,String)]()
        for log in archive.records.values {
            for (key,time) in log.completed { done.append((Turn(session:log.session,id:key),time)) }
        }
        s.monthlyFees = monthlyFees
        let calibration = WeeklyCalibration(records:archive.records,monthlyFees:monthlyFees,readings:readings,
                                            reliableLogs:errors == 0 && archiveErrors == 0)
        s.analysis = calibration.reports[owner] ?? QuotaAnalysis()
        for log in visible {
            let id = log.session
            let project = projects[id] ?? log.project
            if s.titles[id] == nil { s.titles[id] = (project as NSString).lastPathComponent }
            for (key,raw) in log.buckets {
                let u = calibration.estimate(raw,log:log,key:key)
                let turn = Turn(session:id,id:key.turn)
                s.all = s.all + u
                if key.day == day { s.today = s.today + u }
                if key.day.prefix(7) == day.prefix(7) { s.month = s.month + u }
                s.sessions[id] = s.sessions[id,default:Usage()] + u
                s.projects[project] = s.projects[project,default:Usage()] + u
                s.models[key.model] = s.models[key.model,default:Usage()] + u
                s.turns[turn] = s.turns[turn,default:Usage()] + u
            }
            guard selected == nil || selected == id else { continue }
            if let date = log.latestDate, let turn = log.latestTurn, date > latestDate,
               log.primary || !visibleRoots.contains(id) {
                latestDate = date
                s.latest = Turn(session:id,id:turn)
            }
        }
        for (turn,time) in done.sorted(by:{$0.1 < $1.1}) {
            let fresh = seen.insert(turn).inserted
            guard visibleRoots.contains(turn.session), s.turns[turn] != nil,
                  selected == nil || selected == turn.session,
                  let date = Log.parser.date(from:time) ?? ISO8601DateFormatter().date(from:time) else { continue }
            if date > latestDate {
                latestDate = date
                s.latest = turn
            }
            if fresh, date >= startup, let root = archive.records[turn.session],
               (root.owners?[turn.id] ?? root.account) == s.signedIn {
                s.alerts.append(turn)
            }
        }
        if let selected, s.latest == nil {
            s.latest = Turn(session:selected,id:"")
        }
        return s
    }
}
