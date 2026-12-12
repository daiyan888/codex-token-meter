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
            let local = Meter(home:fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),prices:prices)
            let s = local.poll()!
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
}
