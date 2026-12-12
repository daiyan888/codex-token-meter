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
    var equivalentUSD: Double { (usd - eligibleUSD) + eligibleUSD / 3 }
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
             eligibleTokens:a.eligibleTokens+b.eligibleTokens,eligibleUSD:a.eligibleUSD+b.eligibleUSD)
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
    var signedIn = Account.unknown
    var scope = Account.current
    var accounts = [String]()
    var plans = [String:String]()
    var archiveErrors = 0
    func accountLabel(_ key:String) -> String {
        let label = Account.label(key)
        return plans[key].map { label+" · "+$0 } ?? label
    }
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
                }
            case "task_complete":
                if primary { completed[root ?? turn] = stamp }
            case "token_count":
                guard let info = p["info"] as? Object,
                      let t = info["total_token_usage"] as? Object else { return }
                guard let input = t["input_tokens"] as? Int, let output = t["output_tokens"] as? Int,
                      let date = Self.parser.date(from:stamp) ?? ISO8601DateFormatter().date(from:stamp)
                else { errors += 1; return }
                if let raw = (p["rate_limits"] as? Object)?["plan_type"] as? String {
                    plan = ["pro":"Pro","promax":"Pro Max","plus":"Plus","business":"Business",
                            "team":"Team","enterprise":"Enterprise","free":"Free"][raw] ?? raw
                    planDate = date
                }
                let now = Usage(input:input, cached:t["cached_input_tokens"] as? Int ?? 0,
                                output:output, write:t["cache_write_input_tokens"] as? Int ?? 0)
                let name = info["model"] as? String ?? model
                let tier = speed(info["service_tier"] as? String) ?? speed(p["service_tier"] as? String)
                    ?? contextSpeed ?? prices.modes[id+"/"+localTurn]
                let mode = tier ?? "standard"
                let keyName = mode == "standard" ? name : name+" · "+mode
                var change = now.delta(from:last,price:prices.rate(keyName,at:date))
                if tier == nil { change.assumed = change.total }
                if change.unknown == 0, Allowance.eligible(model:name,tier:tier,date:date,limits:p["rate_limits"] as? Object) {
                    change.eligibleTokens = change.total
                    change.eligibleUSD = change.usd
                }
                last = now
                if change.total > 0 {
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
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { return false }
            let scope = String(cString:sqlite3_column_text(statement,0))
            if account != Account.unknown, let bytes = sqlite3_column_text(statement,3),
               let mapping = try? JSONSerialization.jsonObject(with:Data(String(cString:bytes).utf8)) as? Object {
                let owners = mapping.keys.compactMap { (try? JSONDecoder().decode([String].self,from:Data($0.utf8)))?.first }
                if !owners.isEmpty && !owners.contains(where:{ Account.key($0) == account }) { continue }
            }
            let raw = String(cString:sqlite3_column_text(statement,1))
            // Sidebar navigation wraps the same route in an object with row metadata.
            let saved = try? JSONSerialization.jsonObject(with:Data(raw.utf8),options:.fragmentsAllowed)
            guard let route = (saved as? String) ?? ((saved as? Object)?["route"] as? String) else { continue }
            routes[scope] = route
            if let bytes = sqlite3_column_text(statement,2),
               let times = try? JSONDecoder().decode([String:Int64].self,from:Data(String(cString:bytes).utf8)) {
                activity[scope] = times.values.max()
            }
        }
        guard !routes.isEmpty else { return false }
        let changed = routes.keys.filter { routes[$0] != previous[$0] }
        if !changed.isEmpty || owner.flatMap({ routes[$0] }) == nil {
            let candidates = changed.isEmpty ? Array(routes.keys) : changed
            owner = candidates.max { activity[$0,default:0] < activity[$1,default:0] }
        }
        previous = routes
        guard let owner, let route = routes[owner] else { return false }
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
    private var scope = Account.current
    let archive: UsageArchive
    func selectAccount(_ value:String) {
        scope = value
        needsScan = true
    }
    private var nextScan = 0.0
    func poll() -> Summary? {
        let account = Account.signedIn(home:home)
        if signedIn != account {
            if signedIn != nil { scope = Account.current }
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
            logs = logs.filter { !changed.contains($0.value.id) }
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
                    archive.capture(log)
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
        s.signedIn = signedIn ?? Account.signedIn(home:home)
        s.scope = scope
        let owner = scope == Account.current ? s.signedIn : scope
        let records = archive.records.values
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
        let visible = records.filter { owner == Account.all || $0.account == owner }
        let visibleRoots = Set(visible.filter(\.primary).map(\.session))
        var selected = owner == s.signedIn || owner == Account.all ? route.session : nil
        if let id = selected, let root = archive.records[id], root.account != s.signedIn { selected = nil }
        for log in logs.values {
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
        for log in records {
            for (key,time) in log.completed { done.append((Turn(session:log.session,id:key),time)) }
        }
        for log in visible {
            let id = log.session
            let project = projects[id] ?? log.project
            if s.titles[id] == nil { s.titles[id] = (project as NSString).lastPathComponent }
            for (key,u) in log.buckets {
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
            if fresh, date >= startup, archive.records[turn.session]?.account == s.signedIn {
                s.alerts.append(turn)
            }
        }
        if let selected, s.latest == nil {
            s.latest = Turn(session:selected,id:"")
        }
        return s
    }
}
