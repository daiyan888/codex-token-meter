import Foundation
import SQLite3
@main struct Tests {
    static func main() throws {
        let prices = try JSONDecoder().decode(Prices.self,from:Data(contentsOf:URL(fileURLWithPath:"prices.json")))
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:dir) }
        let root = dir.appendingPathComponent("sessions")
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        let meter = Meter(home:dir,prices:prices,startup:.distantPast)
        func line(_ type:String,_ payload:String) -> String {
            "{\"timestamp\":\"2026-12-10T12:00:00.000Z\",\"type\":\"\(type)\",\"payload\":{\(payload)}}\n"
        }
        func usage(_ input:Int) -> String {
            line("event_msg","\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":\(input),\"cached_input_tokens\":25000,\"output_tokens\":2000}}")
        }
        let file = root.appendingPathComponent("main.jsonl")
        let head = line("session_meta",#""id":"A","cwd":"/tmp/project""#)
            + line("turn_context",#""model":"gpt-6.3-astra","turn_id":"1""#)
        let end = line("event_msg",#""type":"task_complete","turn_id":"1""#)
        let start = head+usage(32000)+usage(32000)
        try (start+end.prefix(11)).write(to:file,atomically:false,encoding:.utf8)
        let first = meter.scan()!
        precondition(first.alerts.isEmpty && first.all.total == 34000 && abs(first.all.usd-0.146)<1e-8)
        let handle = try FileHandle(forWritingTo:file)
        try handle.seekToEnd()
        try handle.write(contentsOf:Data(end.dropFirst(11).utf8))
        let child = line("session_meta",#""id":"B","session_id":"A""#)
            + line("turn_context",#""root_turn_id":"1","model":"unknown""#)+usage(32000)+end
        try child.write(to:root.appendingPathComponent("child.jsonl"),atomically:false,encoding:.utf8)
        let second = meter.scan()!
        precondition(second.alerts.count == 1 && second.turns[second.latest!]!.total == 68000 && second.all.unknown == 34000)
        precondition(meter.scan() == nil)
        let next = line("turn_context",#""turn_id":"2","model":"gpt-6.2-sol""#)+usage(33000)
        try handle.write(contentsOf:Data(next.utf8))
        let third = meter.scan()!
        precondition(third.alerts.isEmpty && third.all.total == 69000 && third.models["gpt-6.2-sol"]!.total == 1000)
        let active = Turn(session:"A",id:"2")
        precondition(third.latest == active && third.turns[active]?.total == 1000)
        try handle.write(contentsOf:Data(usage(33500).utf8))
        let fourth = meter.scan()!
        precondition(fourth.latest == active && fourth.alerts.isEmpty)
        precondition(fourth.turns[active]?.total == 1500 && fourth.sessions["A"]?.total == 69500)
        let breakdown = Usage(input:32000,cached:25000,output:2000,write:1000)
        precondition(breakdown.uncachedInput == 6000 && breakdown.cacheTokens == 26000)
        precondition(breakdown.uncachedInput + breakdown.cacheTokens + breakdown.output == breakdown.total)
        precondition(Usage(input:32000,cached:25000).compactInput == "7K+25K")
        precondition(Usage.compact(999) == "999" && Usage.compact(12500) == "12.5K")
        precondition(Usage.compact(999999) == "1M" && Usage.compact(0) == "0")
        // Only the test database is writable. Changing pages must work without a new usage event.
        var db: OpaquePointer?
        let path = dir.appendingPathComponent(".codex-global-state.sqlite").path
        precondition(sqlite3_open(path,&db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func execute(_ sql:String) {
            precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)
        }
        execute("CREATE TABLE settings(scope TEXT,key TEXT,value TEXT,PRIMARY KEY(scope,key))")
        func select(_ id:String, owner:String = "active") {
            execute("INSERT OR REPLACE INTO settings VALUES('electron-owner-atoms:\(owner)','desktop-last-route-v1','\"/local/\(id)\"')")
        }
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased()
        select(b,owner:"old")
        select(a)
        execute("INSERT INTO settings VALUES('electron-owner-atoms:active','thread-user-activity-times-v1','{\"test\":42}')")
        for (id,input) in [(a,32000),(b,45000)] {
            let data = head.replacingOccurrences(of:"\"A\"",with:"\""+id+"\"")+usage(input)+end
            try data.write(to:root.appendingPathComponent(id+".jsonl"),atomically:false,encoding:.utf8)
        }
        let viewer = Meter(home:dir,prices:prices,startup:.distantPast)
        let one = viewer.poll()!
        precondition(one.latest?.session == a && one.alerts.count == 1)
        select(b)
        let two = viewer.poll()!
        precondition(two.latest?.session == b && two.sessions[b]?.total == 47000 && two.alerts.isEmpty)
        precondition(two.all.total == one.all.total)
        try handle.write(contentsOf:Data(usage(40000).utf8))
        let background = viewer.scan()!
        precondition(background.latest?.session == b && background.all.total > two.all.total)
        select(a)
        precondition(viewer.poll()?.latest?.session == a)
        func sidebar(_ id:String) {
            let value = #"{"route":"/local/\#(id)","row":{"sidebarThreadLocationId":"local"}}"#
            execute("UPDATE settings SET value='\(value)' WHERE scope='electron-owner-atoms:active' AND key='desktop-last-route-v1'")
        }
        for id in [b,a,b,a] {
            sidebar(id)
            guard let page = viewer.poll(), page.latest?.session == id,
                  page.turns[page.latest!]?.total == (id == a ? 34000 : 47000) else {
                print("FAIL: sidebar route ignored"); exit(1)
            }
        }
        var cold = DesktopRoute()
        precondition(cold.refresh(home:dir) && cold.session == a)
        select(b)
        precondition(viewer.poll()?.latest?.session == b)
        select(UUID().uuidString)
        let empty = viewer.poll()!
        precondition(empty.latest?.id == "" && empty.turns[empty.latest!] == nil)
        let times = #"{"[\"local\",\"\#(a)\"]":99}"#
        execute("UPDATE settings SET value='\(times)' WHERE key='thread-user-activity-times-v1'")
        var resumedRoute = DesktopRoute()
        precondition(resumedRoute.refresh(home:dir) && resumedRoute.session == a)
        precondition(!resumedRoute.refresh(home:dir) && resumedRoute.session == a)
        sidebar(b)
        precondition(resumedRoute.refresh(home:dir) && resumedRoute.session == b)
        let news = Data(#"[{"id":"2131602423676641488","summary":"额度重置","published":1},{"id":"2131602423676641488","summary":"重复","published":1},{"id":"bad/path","summary":"忽略","published":2}]"#.utf8)
        let posts = try TiboPost.read(news)
        precondition(posts.count == 1 && posts[0].link.host == "x.com")
        try checkQuota()
        try checkCalibration()
        let suite = "meter.checks."+UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let sampled = Meter(home:dir,prices:prices)
        let stamp = Date()
        for i in 0...2 {
            let window = QuotaWindow(usedPercent:i == 0 ? 8 : 12,windowDurationMins:10080,resetsAt:stamp.timeIntervalSince1970+3600)
            let snapshot = QuotaSnapshot(windows:[window],date:stamp.addingTimeInterval(Double(i-2)*600))
            sampled.recordCheck(account:"example",snapshot:snapshot,defaults:defaults)
        }
        let reopened = Meter(home:dir,prices:prices)
        reopened.restoreReadings(defaults:defaults)
        reopened.selectAccount("example")
        precondition(reopened.scan(force:true)?.analysis.devices?.external == 4)
        reopened.selectAccount("another")
        precondition(reopened.scan(force:true)?.analysis.devices == nil)
        checkAnalysis()
        try checkPricing(seed:prices,directory:dir)
        checkAllowance(prices)
        checkSchedule(prices)
        try checkAccounts(prices:prices,dir:dir)
        let startEvent = line("event_msg",#""type":"task_started","turn_id":"T","turn_attribution":{"turn_trigger":"composer"}"#)
        let baseline = Meter(home:dir,prices:prices,startup:.distantPast)
        _ = baseline.poll()
        try handle.write(contentsOf:Data(startEvent.replacingOccurrences(of:"composer",with:"exec").utf8))
        precondition(baseline.scan()?.conversationStarted == nil)
        try handle.write(contentsOf:Data(startEvent.utf8))
        precondition(baseline.scan()?.conversationStarted != nil)
        baseline.apply([])
        precondition(baseline.poll()?.conversationStarted == nil)
        let restarted = Meter(home:dir,prices:prices)
        precondition(restarted.poll()?.conversationStarted == nil)
        print("PASS")
        if CommandLine.arguments.contains("--local") {
            let cache = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Codex Token Meter/turn-speeds.json")
            let copy = dir.appendingPathComponent("tiers-copy.json")
            if fm.fileExists(atPath:cache.path) { try fm.copyItem(at:cache,to:copy) }
            let local = Meter(home:fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),prices:prices,tierCache:copy)
            let s = local.poll()!
            print("analysis",s.analysis.results,s.analysis.days.compactMap(\.used))
            print("today",s.today.equivalentUSD,s.today.weeklyLabel,s.today.weeklyHelp)
            print("current plan",s.plans[s.signedIn] ?? "unknown")
            print("eligible",s.all.eligibleTokens,"API",s.all.usd,"plan",s.all.equivalentUSD)
            if let t = s.latest, let u = s.sessions[t.session] { print("selected",u.total,u.eligibleTokens,u.usd,u.equivalentUSD) }
            print("logs",local.logs.count,"errors",s.errors,"alerts",s.alerts.count,"total",s.all.total,"today",s.today.total,"priced",s.all.total-s.all.unknown)
            for (key,v) in s.models { print(key,v.total) }
            print("latest",s.latest?.session.suffix(6) ?? "",s.latest.flatMap { s.turns[$0]?.total } ?? 0)
        }
    }
}

func checkAccounts(prices:Prices,dir:URL) throws {
    let fm = FileManager.default
    let home = dir.appendingPathComponent("account-test")
    let root = home.appendingPathComponent("sessions")
    let snapshots = home.appendingPathComponent("snapshots")
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    func login(_ key:String) throws {
        try Data(#"{"tokens":{"account_id":"\#(key)"}}"#.utf8).write(to:home.appendingPathComponent("auth.json"),options:.atomic)
    }
    func write(_ id:String,_ session:String,_ account:String,_ input:Int,_ plan:String) throws {
        let lines = [
            #"{"timestamp":"2026-12-12T13:00:00.000Z","type":"session_meta","payload":{"id":"\#(id)","session_id":"\#(session)","creator_account_id":"\#(account)","cwd":"/test"}}"#,
            #"{"timestamp":"2026-12-12T13:00:00.000Z","type":"turn_context","payload":{"turn_id":"t","root_turn_id":"t","model":"gpt-6.3-astra","service_tier":"default"}}"#,
            #"{"timestamp":"2026-12-12T13:01:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"plan_type":"\#(plan)","limit_id":"codex","primary":{"used_percent":23},"rate_limit_reached_type":null,"credits":{"has_credits":false,"unlimited":false}},"info":{"total_token_usage":{"input_tokens":\#(input),"output_tokens":0}}}}"#
        ]
        try Data((lines.joined(separator:"\n")+"\n").utf8).write(to:root.appendingPathComponent(id+".jsonl"),options:.atomic)
    }
    try login("first")
    try write("a","a","first",3000000,"pro")
    try write("child","a","second",1000000,"enterprise")
    try write("b","b","second",2000000,"enterprise")
    let meter = Meter(home:home,prices:prices,archiveDirectory:snapshots)
    let first = meter.poll()!
    precondition(first.accounts.count == 2 && first.signedIn == Account.key("first"))
    precondition(first.all.total == 3000000 && first.all.equivalentUSD == 8 && first.sessions["b"] == nil)
    func profile(_ id:String, _ name:String) throws -> Summary? {
        let claims = #"{"name":"\#(name)","https://api.openai.com/auth":{"chatgpt_account_id":"\#(id)"}}"#
        let encoded = Data(claims.utf8).base64EncodedString().replacingOccurrences(of:"=",with:"")
        let fixture = #"{"tokens":{"account_id":"first","id_token":"test.\#(encoded).test"}}"#
        try Data(fixture.utf8).write(to:home.appendingPathComponent("auth.json"),options:.atomic)
        return meter.poll()
    }
    let named = try profile("first","小林")
    precondition(named?.displayName == "小林" && named?.all == first.all)
    let mismatch = try profile("other","小林")
    precondition(mismatch?.displayName == nil && mismatch?.signedIn == first.signedIn)
    try login("first")
    meter.selectAccount(Account.key("second"))
    let other = meter.poll()!
    precondition(other.sessions["a"]?.total == 1000000 && other.projects["/test"]?.total == 3000000)
    precondition(other.all.equivalentUSD == 24 && other.plans[Account.key("second")] == "Enterprise")
    meter.selectAccount(Account.all)
    let all = meter.poll()!
    precondition(all.all.total == 6000000 && all.sessions["a"]?.total == 4000000 && all.all.equivalentUSD == 32)
    try login("second")
    let second = meter.poll()!
    precondition(second.scope == Account.current && second.all == other.all)
    try login("empty")
    precondition(meter.poll()!.all.total == 0)
    try login("first")
    try fm.removeItem(at:root)
    let restored = Meter(home:home,prices:prices,archiveDirectory:snapshots)
    let fromDisk = restored.poll()!
    precondition(fromDisk.all == first.all && fromDisk.archiveErrors == 0)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    try write("a","a","first",3000000,"pro")
    precondition(restored.scan()!.all == first.all)
    try write("a","a","first",4000000,"pro")
    precondition(restored.scan()!.all.total == 4000000)
    restored.selectAccount(Account.all)
    precondition(restored.poll()!.all.total == 7000000)

    // Account B continues A's thread. Only the new turn moves, including after a replay.
    try login("second")
    let switched = Meter(home:home,prices:prices,startup:.distantPast,archiveDirectory:snapshots)
    _ = switched.poll()
    func appendTurn(_ id:String,_ total:Int,_ plan:String) throws {
        let stamp = Log.parser.string(from:Date().addingTimeInterval(1))
        let events = [
            #"{"type":"task_started","turn_id":"\#(id)","turn_attribution":{"turn_trigger":"composer"}}"#,
            #"{"type":"token_count","rate_limits":{"plan_type":"\#(plan)"},"info":{"total_token_usage":{"input_tokens":\#(total),"output_tokens":0}}}"#,
            #"{"type":"task_complete","turn_id":"\#(id)"}"#
        ]
        let file = try FileHandle(forWritingTo:root.appendingPathComponent("a.jsonl"))
        defer { try? file.close() }
        try file.seekToEnd()
        for payload in events {
            let line = #"{"timestamp":"\#(stamp)","type":"event_msg","payload":\#(payload)}"#
            try file.write(contentsOf:Data((line+"\n").utf8))
        }
    }
    try appendTurn("continued",4000123,"plus")
    let resumed = switched.scan()!
    precondition(resumed.alerts == [Turn(session:"a",id:"continued")])
    precondition(resumed.all.total == 3000123 && resumed.plans[Account.key("second")] == "Plus")
    precondition(resumed.plans[Account.key("first")] == "Pro")
    switched.apply([])
    let replay = switched.poll()!
    switched.desktopRestarted()
    let reopened = switched.poll()!
    precondition(reopened.all == resumed.all && reopened.alerts.isEmpty && reopened.latest == resumed.latest)
    precondition(replay.all == resumed.all && replay.alerts.isEmpty)
    try login("first")
    precondition(switched.poll()!.all.total == 4000000)
    try appendTurn("returned",4000133,"pro")
    let returned = switched.scan()!
    precondition(returned.all.total == 4000010 && returned.alerts.count == 1)
    let reboot = Meter(home:home,prices:prices,archiveDirectory:snapshots)
    precondition(reboot.poll()!.all.total == 4000010)
    reboot.selectAccount(Account.all)
    precondition(reboot.poll()!.all.total == 7000133)
}

func checkQuota() throws {
    var selected = Summary()
    selected.signedIn = Account.key("first")
    precondition(selected.quotaKey == selected.signedIn)
    selected.scope = Account.key("second")
    precondition(selected.quotaKey == selected.scope)
    selected.scope = Account.all
    precondition(selected.quotaKey == Account.all)
    let limits:Object = ["limit_id":"codex","primary":["used_percent":25.0,"window_minutes":300,"resets_at":1797901316.0]]
    let snapshot = QuotaSnapshot.fromLog(limits,at:Date())!
    let stored = try JSONDecoder().decode(QuotaSnapshot.self,from:JSONEncoder().encode(snapshot))
    precondition(stored.windows.first?.remaining == 75 && stored.windows.first?.label == "5 小时")
    precondition(QuotaSnapshot.fromLog(["limit_id":"other"],at:Date()) == nil)
    let key = Account.key("test")
    let data = Data(#"{"accountId":"test","rateLimits":{"limitId":"other","primary":{"usedPercent":95}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1797901316},"secondary":{"usedPercent":100,"windowDurationMins":10080}}}}"#.utf8)
    let windows = try QuotaReader.decode(data,account:key)
    precondition(windows.count == 2 && windows[0].remaining == 75 && windows[0].label == "5 小时")
    precondition(windows[0].reset?.timeIntervalSince1970 == 1797901316)
    precondition(windows[1].remaining == 0 && windows[1].label == "每周" && windows[1].reset == nil)
    let weekly = Data(#"{"accountId":"test","rateLimits":{"limitId":"codex","primary":{"usedPercent":0,"windowDurationMins":10080}}}"#.utf8)
    let only = try QuotaReader.decode(weekly,account:key)
    precondition(only.count == 1 && only[0].remaining == 100)
    for invalid in [Data(),Data("{}".utf8),Data(#"{"accountId":"test","rateLimits":{}}"#.utf8)] {
        precondition((try? QuotaReader.decode(invalid,account:key)) == nil)
    }
    precondition((try? QuotaReader.decode(data,account:Account.key("other"))) == nil)
}

func checkCalibration() throws {
    let now = Date(timeIntervalSince1970:1800000000)
    func fixture(_ id:String,_ account:String,_ count:Int, split:String = "") -> UsageSnapshot {
        let log = Log()
        log.id = id
        log.session = id
        log.account = account
        log.primary = true
        for i in 0..<count {
            let second = i >= 11
            let date = now.addingTimeInterval(Double(i-100) - (split == "gap" && !second ? 3600 : 0))
            let reset = now.timeIntervalSince1970 + (second && split == "reset" ? 604800 : 3600)
            let limits:Object = ["limit_id":"codex","plan_type":second && split == "plan" ? "plus":"pro",
                "primary":["used_percent":i/5,"window_minutes":10080,"resets_at":reset] as Object,
                "credits":["has_credits":true,"unlimited":false],"rate_limit_reached_type":NSNull()]
            let u = Usage(input:1000,usd:0.1)
            let point = QuotaObservation(date:date,turn:second && split == "account" ? "other":"t",
                model:second && split == "model" ? "b":"a",usage:u,limits:limits,rate:[100,1,10,0])
            log.observations.append(point)
            log.buckets[point.key] = log.buckets[point.key,default:Usage()] + u
        }
        return UsageSnapshot(log,owners:["other":"another"])
    }
    func estimate(_ snapshot:UsageSnapshot,_ model:WeeklyCalibration) -> Usage {
        snapshot.buckets.reduce(Usage()) { $0 + model.estimate($1.value,log:snapshot,key:$1.key) }
    }
    let full = fixture("main","a",21)
    let stored = try PropertyListDecoder().decode(UsageSnapshot.self,from:PropertyListEncoder().encode(full))
    precondition(stored == full)
    let long = fixture("long","a",51)
    let validation = WeeklyCalibration(records:["long":long],now:now).reports["a"]!.results[0]
    precondition(validation.tests == 6 && validation.error! < 0.00001 && validation.confidence == "低")
    var dense = long
    dense.observations = (0..<51).map { i in
        let used = i < 30 ? i/5 : 6+(i-30)/2
        let window:Object = ["window_minutes":10080,"used_percent":used,"resets_at":now.timeIntervalSince1970+3600]
        let limits:Object = ["limit_id":"codex","plan_type":"pro","primary":window,
            "credits":["has_credits":false,"unlimited":false],"rate_limit_reached_type":NSNull()]
        let date = Calendar.current.startOfDay(for:now).addingTimeInterval(Double(i)*80-86400)
        return QuotaObservation(date:date,turn:"t",model:"a",usage:Usage(input:1000,usd:0.1),limits:limits)
    }
    dense.buckets = [dense.observations!.first!.key:Usage(input:51000,usd:5.1)]
    let daily = WeeklyCalibration(records:["long":dense],now:now,monthlyFees:["a/pro":200])
    // A 16-point account change must not force 16 points onto this machine.
    let local = estimate(dense,daily)
    precondition(abs((local.weeklyEstimate ?? 0)-10.2) < 1e-8)
    precondition(abs(local.equivalentUSD - 200.0*12/52*0.102) < 1e-8)
    let attribution = daily.reports["a"]!.devices!
    precondition(attribution.latest.used == 16 && abs(attribution.unresolved-5.8) < 1e-8)
    precondition(attribution.external == 0 && abs(attribution.cost-local.equivalentUSD) < 1e-8)
    let other = fixture("other","b",11)
    let model = WeeklyCalibration(records:["main":stored,"other":other],now:now)
    let usage = estimate(full,model)
    precondition(abs((usage.weeklyEstimate ?? 0)-4) < 0.00001 && usage.coveredTokens == 21000)
    precondition(estimate(other,model).weeklyEstimate == nil)
    let paid = WeeklyCalibration(records:["main":stored,"other":other],now:now,
                                 monthlyFees:["a/pro":500,"b/pro":200])
    let first = estimate(full,paid), second = estimate(other,paid)
    precondition(abs(first.equivalentUSD - 500.0*12/52*0.04) < 1e-8)
    precondition(second.subscriptionUSD == nil && second.weeklyEstimate == nil)
    precondition(paid.reports["b"]!.devices!.unresolved == 2)
    precondition(abs(first.originalUSD - 2.1) < 1e-8 && first.subscriptionTokens == first.total)
    precondition((first+second).equivalentUSD == first.equivalentUSD)
    let pricedB = fixture("other","b",21)
    let both = WeeklyCalibration(records:["main":stored,"other":pricedB],now:now,monthlyFees:["a/pro":500,"b/pro":200])
    let billed = estimate(pricedB,both)
    precondition(abs(billed.equivalentUSD - 200.0*12/52*0.04) < 1e-8)
    precondition(abs((first+billed).equivalentUSD-first.equivalentUSD-billed.equivalentUSD) < 1e-8)
    let partialCost = first + Usage(input:1000,usd:8)
    precondition(partialCost.equivalentUSD == first.equivalentUSD && partialCost.partialCost)
    let wrong = WeeklyCalibration(records:["main":full],now:now,monthlyFees:["a/promax":500,"a/pro":-2])
    precondition(estimate(full,wrong).subscriptionUSD == nil && usage.subscriptionUSD == nil)
    precondition(Subscription.key("a","Pro Max") == "a/promax")
    let concurrent = fixture("other","a",21)
    let shared = WeeklyCalibration(records:["main":full,"other":concurrent],now:now,monthlyFees:["a/pro":500])
    let combined = estimate(full,shared) + estimate(concurrent,shared)
    precondition(abs(combined.equivalentUSD-first.equivalentUSD) < 1e-8)
    let reset = fixture("main","a",21,split:"reset")
    let split = WeeklyCalibration(records:["main":reset],now:now,monthlyFees:["a/pro":500])
    precondition(estimate(reset,split).subscriptionUSD == nil)
    precondition(split.reports["a"]!.devices!.external == 0)
    func reading(_ seconds:Double,_ used:Double,_ shift:Double = 0) -> WeekReading {
        WeekReading(date:now.addingTimeInterval(seconds),reset:now.timeIntervalSince1970+3600+shift,used:used)
    }
    let idle = [reading(600,4),reading(1200,9),reading(1800,9)]
    func check(_ checks:[WeekReading],valid:Bool = true) -> DeviceSplit {
        WeeklyCalibration(records:["main":stored,"other":pricedB],now:now.addingTimeInterval(2000),
            monthlyFees:["a/pro":500],readings:["a":checks],reliableLogs:valid).reports["a"]!.devices!
    }
    let idleResult = check(idle)
    precondition(idleResult.external == 5 && abs(idleResult.local-4) < 1e-8)
    precondition(abs(idleResult.cost-first.equivalentUSD) < 1e-8)
    precondition(check(Array(idle.prefix(2))).external == 0)
    precondition(check(idle,valid:false).external == 0)
    precondition(check([reading(0,4),reading(600,9),reading(1200,9)]).external == 0)
    precondition(check([reading(600,4),reading(1200,9),reading(1800,4)]).external == 0)
    precondition(check([reading(600,4),reading(1200,9,604800),reading(1800,9,604800)]).external == 0)
    let gap = [reading(-3600,0),reading(600,4),reading(1200,4)]
    precondition(check(gap).external == 0)
    let only = WeeklyCalibration(records:[:],now:now.addingTimeInterval(2000),readings:["other":idle])
    let remote = only.reports["other"]!.devices!
    precondition(remote.local == 0 && remote.cost == 0 && remote.external == 5 && remote.unresolved == 4)
    precondition(only.reports["a"] == nil)
    precondition((usage + Usage(input:1)).weeklyLabel.hasSuffix("*"))
    for split in ["gap","reset","plan","account","model"] {
        let partial = fixture("main","a",21,split:split)
        precondition(estimate(partial,WeeklyCalibration(records:["main":partial],now:now)).weeklyEstimate == nil)
    }
    precondition(estimate(full,WeeklyCalibration(records:["main":full],now:now.addingTimeInterval(29*86400))).weeklyEstimate == nil)
}

func checkAnalysis() {
    let calendar = Calendar.current
    let now = calendar.startOfDay(for:Date()).addingTimeInterval(36000)
    let reset = now.addingTimeInterval(2*86400).timeIntervalSince1970
    func point(_ days:Int,_ hour:Int,_ percent:Int,_ shift:Double = 0) -> QuotaObservation {
        let date = calendar.date(byAdding:.day,value:-days,to:now)!.addingTimeInterval(Double(hour)*3600)
        let window:Object = ["window_minutes":10080,"resets_at":reset+shift,"used_percent":percent]
        return QuotaObservation(date:date,turn:"t",model:"test",usage:Usage(input:100),
            limits:["limit_id":"codex","primary":window,"plan_type":"pro"])
    }
    let sparse = [point(6,0,0),point(5,0,35),point(5,2,1,86400),point(4,0,20),point(4,2,10)]
    let recent = [point(3,0,10),point(3,2,20),point(2,0,20),point(2,2,30),
                  point(1,0,30),point(1,2,40),point(1,3,39),point(0,0,50)]
    let analysis = QuotaAnalysis(samples:sparse+recent,results:[],now:now)
    precondition(analysis.days.count == 7 && analysis.days.compactMap(\.used) == [10,10,10])
    precondition(analysis.average == 10 && QuotaAnalysis(samples:sparse,results:[],now:now).average == nil)
    let week = QuotaWindow(usedPercent:50,windowDurationMins:10080,resetsAt:reset)
    let ok = analysis.forecast(week:week,stamp:now,now:now)!
    precondition(ok.remaining == 30 && !ok.willRunOut && ok.daysLeft == 2)
    let low = QuotaWindow(usedPercent:95,windowDurationMins:10080,resetsAt:reset)
    let warning = analysis.forecast(week:low,stamp:now,now:now)!
    precondition(warning.remaining == 0 && warning.willRunOut && warning.daysLeft == 0.5)
    precondition(analysis.forecast(week:week,stamp:now.addingTimeInterval(-1900),now:now) == nil)
    precondition(analysis.forecast(week:week,stamp:now,now:now.addingTimeInterval(3*86400)) == nil)
    precondition(analysis.forecast(week:nil,stamp:now,now:now) == nil)
}
