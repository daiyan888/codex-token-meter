import Foundation
import SQLite3

func checkPricing(seed:Prices, directory:URL) throws {
    let url = directory.appendingPathComponent("history.json")
    var book = PriceBook(seed:seed)
    let name = "gpt-6.3-astra"
    let date = ISO8601DateFormatter().date(from:"2026-12-11T00:00:00Z")!
    var rates = seed.rates
    rates[name] = [4,0.2,20,5]
    rates["gpt-6.2-sol"] = [3,0.1,12,4]
    rates["gpt-sample"] = [1,0.1,5,1.25]
    try book.apply(rates,offers:["test offer"],at:date)
    precondition(book.unread && book.versions.count == 2)
    for label in ["涨价","降价","新增","优惠"] {
        precondition(book.versions.last!.changes.contains { $0.hasPrefix(label) })
    }
    precondition(book.nextCheck == date.addingTimeInterval(7200))
    precondition(book.changes(since:PriceBook(seed:seed)).count == 4)
    let previous = book
    book.unread = false
    try book.apply(rates,offers:["test offer"],at:date.addingTimeInterval(1))
    precondition(!book.unread && book.versions.count == 2)
    precondition(book.changes(since:previous).isEmpty)
    try book.save(url)
    let restored = try PriceBook.load(url,seed:seed)
    precondition(restored.nextCheck == date.addingTimeInterval(7201))
    var prices = seed
    prices.history = restored.versions
    precondition(prices.rate(name,at:date.addingTimeInterval(-1))?[0] == 8)
    precondition(prices.rate(name,at:date)?[0] == 4)
    precondition(prices.rate("gpt-sample",at:date.addingTimeInterval(-1)) == nil)
    precondition((try? book.apply([name:[1,2]],offers:nil,at:date.addingTimeInterval(2))) == nil)
    precondition(book.versions.count == 2)
    precondition((try? OfficialPrices.parse("<html>unavailable</html>")) == nil)
    func table(_ tier:String,_ model:String) -> String {
        let json = #"{"tier":[0,"\#(tier)"],"rows":[1,[[1,[[0,"\#(model)"],[0,8],[0,0.4],[0,10],[0,40]]]]]}"#
        return "props=\""+json.replacingOccurrences(of:"\"",with:"&quot;")+"\""
    }
    let html = table("standard",name)+table("fast",name)+table("batch","gpt-6.2-sol")+table("ultrafast","gpt-6.2-sol")
    let parsed = try OfficialPrices.parse(html)
    precondition(parsed[name] == [8,0.4,40,10])
    precondition((try? OfficialPrices.parse(html+html)) == nil)
    precondition(OfficialPrices.offers("<p>Promotional pricing</p>") == ["Promotional pricing"])

    var schedule = PriceBook(seed:seed)
    let notice = "Promotional Ultrafast pricing for GPT-6.2 Astra and Sol ends February 28, 2027 (Pacific time). Starting March 1, Ultrafast costs 6× the Standard rate for these models."
    try schedule.apply(seed.rates,offers:[notice],at:date)
    try schedule.applyScheduled(at:PriceBook.ultraEnd.addingTimeInterval(3600))
    precondition(schedule.versions.last?.effective == PriceBook.ultraEnd)
    precondition(schedule.versions.last?.rates["gpt-6.2-astra · ultrafast"]?[0] == 48)
    precondition(schedule.versions.last?.rates["gpt-6.2-sol · ultrafast"]?[0] == 12)
    precondition(schedule.checked == date)
    let id = UUID().uuidString.lowercased()
    let turn = UUID().uuidString.lowercased()
    var db: OpaquePointer?
    precondition(sqlite3_open(directory.appendingPathComponent("logs_2.sqlite").path,&db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    let sql = """
        CREATE TABLE logs(id INTEGER PRIMARY KEY,thread_id TEXT,target TEXT,feedback_log_body TEXT);
        INSERT INTO logs VALUES(1,'\(id)','feedback_tags','run_sampling_request{turn_id=\(turn)} tags_json={"service_tier":"priority"}');
        """
    precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)
    let cache = directory.appendingPathComponent("tiers.json")
    var tiers = TierIndex(cache:cache)
    precondition(tiers.refresh(home:directory) == [id])
    precondition(tiers.refresh(home:directory).isEmpty)
    prices.modes = TierIndex(cache:cache).values
    let log = Log()
    log.id = id
    log.model = name
    log.localTurn = turn
    func record(_ count:Int,_ mode:String?) {
        var info:Object = ["total_token_usage":["input_tokens":count,"output_tokens":0]]
        info["service_tier"] = mode
        let row:Object = ["timestamp":"2026-12-11T12:00:00.000Z","type":"event_msg",
                          "payload":["type":"token_count","info":info]]
        log.consume(try! JSONSerialization.data(withJSONObject:row),prices:prices)
    }
    record(1000000,nil)
    record(2000000,"standard")
    record(3000000,"batch")
    record(4000000,"unrecognized")
    log.localTurn = "missing"
    record(5000000,nil)
    let total = log.buckets.values.reduce(Usage(),+)
    precondition(total.usd == 16+4+4+4 && total.assumed == 1000000 && total.unknown == 1000000)
    log.session = id
    log.id = "child"
    log.turn = turn
    record(6000000,nil)
    record(7000000,"standard")
    let inherited = log.buckets.values.reduce(Usage(),+)
    precondition(inherited.usd == total.usd+16+4 && inherited.assumed == total.assumed)
}

func checkAllowance(_ seed: Prices) {
    let limits: Object = ["limit_id":"codex","plan_type":"promax","primary":["used_percent":42],
                          "credits":["has_credits":false,"unlimited":false],"rate_limit_reached_type":NSNull()]
    let log = Log()
    log.model = "gpt-6.3-astra"
    func record(_ count:Int,_ tier:String?,_ overrides:Object = [:]) {
        var info:Object = ["total_token_usage":["input_tokens":count*1000000,"output_tokens":0]]
        info["service_tier"] = tier
        let payload:Object = ["type":"token_count","info":info,"rate_limits":limits.merging(overrides){ _,new in new }]
        let row:Object = ["type":"event_msg","timestamp":"2026-12-12T12:00:00.000Z","payload":payload]
        log.consume(try! JSONSerialization.data(withJSONObject:row),prices:seed)
    }
    record(1,"default")
    record(2,"fast")
    record(3,nil)
    record(4,"standard",["credits":["has_credits":true,"unlimited":false]])
    record(5,"standard",["primary":["used_percent":100]])
    record(6,"standard",["plan_type":"enterprise"])
    record(7,"standard",["plan_type":"plus"])
    record(8,"standard",["plan_type":"business"])
    log.model = "gpt-6.2-astra"
    record(9,"standard")
    let result = log.buckets.values.reduce(Usage(),+)
    precondition(result.eligibleTokens == 4000000 && result.total == 9000000)
    precondition(result.usd == 80 && abs(result.equivalentUSD - 176.0/3) < 0.00001)
    precondition(!Allowance.eligible(model:"gpt-6.3-astra",tier:"standard",date:.distantPast,limits:limits))

    var funded = limits
    funded["credits"] = ["has_credits":true,"unlimited":false]
    precondition(Allowance.included(funded))
    funded["secondary"] = ["used_percent":100]
    precondition(!Allowance.included(funded))
    funded["secondary"] = nil
    funded["spend_control_reached"] = true
    precondition(!Allowance.included(funded))
    funded["spend_control_reached"] = false
    funded["plan_type"] = "business"
    precondition(!Allowance.included(funded))

    let page = "<html><p>GPT-6.3 Astra included usage 3×</p></html>"
    let entries = PolicySource.help.extract(page)!
    precondition(PolicySource.help.extract("<html>Blocked</html>") == nil)
    var book = PriceBook(seed:seed)
    book.recordPolicies(["help":entries],at:Date())
    let baseline = book
    book.recordPolicies([:],at:Date())
    book.recordPolicies(["help":entries],at:Date())
    precondition(book.changes(since:baseline).isEmpty && !book.unread)
    book.recordPolicies(["help":["GPT-6.3 Astra included usage 2×"]],at:Date())
    precondition(book.changes(since:baseline).count == 2 && book.unread)
    precondition(book.versions.last?.rates == seed.rates)
}

func checkSchedule(_ prices:Prices) {
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = TimeZone(identifier:"Asia/Shanghai")!
    func time(_ clock:String,day:Int = 13) -> Date {
        ISO8601DateFormatter().date(from:"2026-12-\(day)T\(clock)+08:00")!
    }
    var book = PriceBook(seed:prices)
    let morning = time("09:00:00")
    precondition(book.automaticCheck(at:time("00:00:00"),retry:nil,calendar:calendar) == morning)
    precondition(book.dueForConversation(at:time("00:00:01")))
    book.checked = time("23:45:00",day:12)
    book.policyChecked = book.checked
    precondition(!book.dueForConversation(at:time("00:14:59")))
    precondition(book.dueForConversation(at:time("00:15:00")))
    precondition(book.automaticCheck(at:time("08:59:59"),retry:nil,calendar:calendar) == morning)
    precondition(book.automaticCheck(at:morning,retry:nil,calendar:calendar) == morning)
    precondition(book.automaticCheck(at:time("02:00:00"),retry:time("01:00:00"),calendar:calendar) == morning)
    book.checked = time("08:51:00")
    book.policyChecked = book.checked
    precondition(book.automaticCheck(at:morning,retry:nil,calendar:calendar) == time("10:51:00"))
    precondition(book.automaticCheck(at:time("23:59:59"),retry:nil,calendar:calendar) == time("23:59:59"))
    book.checked = time("22:00:00")
    book.policyChecked = book.checked
    precondition(book.automaticCheck(at:time("23:00:00"),retry:nil,calendar:calendar) == time("09:00:00",day:14))
}
