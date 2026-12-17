import Foundation

// Stored with the usage snapshot, so replay replaces samples rather than appending them.
struct QuotaObservation: Codable, Equatable {
    let date:Date
    let key:Key
    let plan:String
    let reset:Double
    let used:Double
    let tokens:Int
    let weight:Double
    let assumedTier:Bool?
    // Optional for existing archives. Each value is the category's share in API dollars.
    let components:[Double]?

    init(date:Date,turn:String,model:String,usage:Usage,limits:Object?,rate:[Double]? = nil) {
        self.date = date
        key = Key(day:Log.day(date),model:model,turn:turn)
        tokens = usage.total
        if let rate, rate.count == 4, min(usage.cached,usage.output,usage.write) >= 0 {
            components = [Double(usage.uncachedInput)*rate[0],Double(usage.cached)*rate[1],
                          Double(usage.output)*rate[2],Double(usage.write)*rate[3]].map { $0/1e6 }
        } else { components = nil }
        plan = (limits?["plan_type"] as? String)?.lowercased() ?? ""
        let week = limits.flatMap { QuotaSnapshot.fromLog($0,at:date) }?.windows.first { $0.windowDurationMins == 10080 }
        reset = week?.resetsAt ?? 0
        used = week?.usedPercent ?? -1
        // Weight input, cache reads, cache writes and output separately via the model tariff.
        // Keep invalid samples as boundaries so their quota changes cannot leak into another model.
        assumedTier = usage.assumed > 0
        weight = Allowance.included(limits) && usage.unknown == 0 &&
            used >= 0 && used < 100 && reset > date.timeIntervalSince1970 ? usage.usd : 0
    }
}

struct WeeklyCalibration {
    private struct Group:Hashable {
        let account,plan,model:String
    }
    private struct Point {
        let id:String
        let group:Group
        let sample:QuotaObservation
    }
    private struct Coverage {
        var percent = 0.0
        var tokens = 0
        var dollars = 0.0
        var priced = 0
    }
    private(set) var reports = [String:QuotaAnalysis]()
    private var coverage = [String:[Key:Coverage]]()

    init(records:[String:UsageSnapshot],now:Date = Date(),monthlyFees:[String:Double] = [:]) {
        let cutoff = now.addingTimeInterval(-28*86400)
        var accounts = [String:[Point]]()
        for log in records.values {
            let owners = records[log.session]?.owners
            for sample in log.observations ?? [] where sample.date >= cutoff && sample.date <= now {
                let account = owners?[sample.key.turn] ?? log.account
                guard account != Account.unknown else { continue }
                let group = Group(account:account,plan:sample.plan,model:sample.key.model)
                accounts[account,default:[]].append(Point(id:log.id,group:group,sample:sample))
            }
        }
        for (account,points) in accounts {
            let ordered = points.sorted {
                if $0.sample.date == $1.sample.date { return $0.id < $1.id }
                return $0.sample.date < $1.sample.date
            }
            // Unpriced automated reviews are not training data. Keep them in the
            // timeline for the account-level quota cap, never bill them separately.
            let candidates = ordered.filter { $0.group.model != "codex-auto-review" }
            let histories = Self.learn(candidates)
            let rates = histories.compactMapValues { Fit.train($0) }
            let plan = ordered.last(where:{ monthlyFees[Subscription.key(account,$0.sample.plan)] != nil })?.sample.plan
                ?? ordered.last(where:{ !$0.sample.plan.isEmpty })?.sample.plan
            let results = histories.compactMap { group,history in
                group.plan == plan ? CalibrationResult(model:group.model,samples:history) : nil
            }
            reports[account] = QuotaAnalysis(samples:ordered.map(\.sample).filter { $0.plan == plan },results:results,now:now)
            // A cycle can contain several models. Bound their combined estimate by the
            // observed weekly change; never scale it up to fill usage from other clients.
            var cycle = [Point]()
            for p in ordered where p.sample.used >= 0 && p.sample.reset > 0 {
                if let first = cycle.first, abs(first.sample.reset - p.sample.reset) > 60 ||
                    first.group.plan != p.group.plan {
                    apply(cycle,rates:rates,fees:monthlyFees)
                    cycle.removeAll(keepingCapacity:true)
                }
                cycle.append(p)
            }
            apply(cycle,rates:rates,fees:monthlyFees)
        }
    }

    private mutating func apply(_ cycle:[Point],rates:[Group:Fit],fees:[String:Double]) {
        guard let first = cycle.first else { return }
        let fee = fees[Subscription.key(first.group.account,first.group.plan)]
        let monthly = fee.flatMap { Subscription.valid($0) ? $0 : nil }
        let delta = (cycle.map { $0.sample.used }.max() ?? first.sample.used) - first.sample.used
        let weights = cycle.reduce(0.0) { $0 + $1.sample.weight }
        guard weights > 0 else { return }
        // A model without enough intervals can share an observed cycle by tariff
        // weight. Keep this allocation out of the training set and backtests.
        let pooled = monthly != nil && delta >= 2 && cycle.count >= 5 ? delta / weights : 0
        let raw = cycle.map { p -> Double in
            guard p.sample.weight > 0 else { return 0 }
            return rates[p.group]?.predict(p.sample) ?? pooled*p.sample.weight
        }
        guard raw.contains(where:{ $0 > 0 }) else { return }
        let ceiling = delta >= 2 ? delta : min(100,delta+1)
        var adjusted = raw
        // A long day with heavy cache traffic can have much lower consumption
        // than its token count suggests. Limit each day's attribution separately.
        var start = 0
        var peak = first.sample.used
        while start < cycle.count {
            let day = cycle[start].sample.key.day
            let baseline = max(peak,cycle[start].sample.used)
            var end = start
            var tokens = 0, covered = 0
            var stable = true
            while end < cycle.count && cycle[end].sample.key.day == day {
                let sample = cycle[end].sample
                if sample.used < peak - 1 || (end > start && sample.used > peak + 2) { stable = false }
                peak = max(peak,sample.used)
                tokens += sample.tokens
                if raw[end] > 0 { covered += sample.tokens }
                end += 1
            }
            let predicted = raw[start..<end].reduce(0,+)
            let observed = peak - baseline
            // A well-observed day anchors total cost. Keep raw predictions for validation.
            let dense = monthly != nil && stable && end-start >= 50 && tokens > 0 &&
                Double(covered)/Double(tokens) >= 0.95 && cycle[end-1].sample.date.timeIntervalSince(cycle[start].sample.date) >= 3600
            if predicted > 0 && observed >= 2 {
                let dayScale = dense ? observed/predicted : min(1,observed/predicted)
                for i in start..<end { adjusted[i] *= dayScale }
            }
            start = end
        }
        let scale = min(1,ceiling/adjusted.reduce(0,+))
        for i in cycle.indices where adjusted[i] > 0 {
            let p = cycle[i]
            let percent = adjusted[i] * scale
            var part = coverage[p.id]?[p.sample.key] ?? Coverage()
            part.percent += percent
            part.tokens += p.sample.tokens
            if let monthly {
                part.dollars += percent/100 * monthly*12/52
                part.priced += p.sample.tokens
            }
            coverage[p.id,default:[:]][p.sample.key] = part
        }
    }

    // Use a high-water mark for small out-of-order readings. A larger rollback, a
    // discontinuity or a different account/model/plan starts a fresh interval.
    private static func learn(_ points:[Point]) -> [Group:[Interval]] {
        var history = [Group:[Interval]]()
        var previous:Point?
        var peak = 0.0
        var anchor:Double?
        var interval = Interval()
        for point in points {
            defer { previous = point }
            let q = point.sample
            guard let last = previous, last.group == point.group,
                  last.sample.weight > 0, q.weight > 0,
                  abs(last.sample.reset - q.reset) <= 60,
                  q.date.timeIntervalSince(last.sample.date) <= 1800,
                  q.used >= peak - 1, q.used <= peak + 2 else {
                anchor = nil
                peak = q.used
                interval = Interval()
                continue
            }
            interval.add(q)
            guard q.used > peak else { continue }
            peak = q.used
            if let base = anchor {
                // Several updates may land in a burst after a flat reading. Accumulate
                // the burst instead of charging each jump to one small request.
                let delta = peak - base
                if delta < 1 || (interval.count < 5 && delta < 2) { continue }
                if interval.count >= 5 && delta <= 2 {
                    interval.delta = delta
                    history[point.group,default:[]].append(interval)
                }
            }
            anchor = peak
            interval = Interval()
        }
        return history
    }

    func estimate(_ usage:Usage,log:UsageSnapshot,key:Key) -> Usage {
        var result = usage
        if let part = coverage[log.id]?[key], part.tokens <= usage.total {
            result.weeklyEstimate = part.percent
            result.coveredTokens = part.tokens
            if part.priced > 0 {
                result.subscriptionUSD = part.dollars
                result.subscriptionTokens = part.priced
            }
        }
        return result
    }
}

private struct Interval {
    var delta = 0.0
    var weight = 0.0
    var categories = [Double](repeating:0,count:4)
    var count = 0
    var complete = true
    var inferred = false
    var date = Date.distantPast
    mutating func add(_ sample:QuotaObservation) {
        inferred = inferred || sample.assumedTier == true
        weight += sample.weight
        date = sample.date
        count += 1
        guard let parts = sample.components, parts.count == 4 else { complete = false; return }
        for i in 0..<4 { categories[i] += parts[i] }
    }
}

// Learn nonnegative coefficients with shrinkage toward the pooled rate. Do not
// extrapolate a separate coefficient for inputs that have never been observed.
private struct Fit {
    let base:Double
    let rates:[Double]
    static func train(_ history:[Interval]) -> Self? {
        let recent = history.suffix(20)
        guard recent.count >= 3 else { return nil }
        let ratios = recent.map { $0.weight/$0.delta }.sorted()
        let median = ratios[ratios.count/2]
        let clean = recent.filter { (median/5...median*5).contains($0.weight/$0.delta) }
        guard clean.count >= 3 else { return nil }
        let base = clean.reduce(0) { $0+$1.delta } / clean.reduce(0) { $0+$1.weight }
        var rates = Array(repeating:base,count:4)
        let rows = clean.filter(\.complete)
        if rows.count >= 6 {
            let penalty = median * median * 0.5
            for _ in 0..<8 {
                for i in 0..<4 {
                    var numerator = penalty * base, denominator = penalty
                    for r in rows {
                        let x = r.categories[i]
                        var residual = r.delta
                        for j in 0..<4 where j != i { residual -= r.categories[j]*rates[j] }
                        numerator += x*residual
                        denominator += x*x
                    }
                    rates[i] = max(0,min(base*4,numerator/denominator))
                }
            }
        }
        return Fit(base:base,rates:rates)
    }
    func predict(_ sample:QuotaObservation) -> Double {
        guard sample.weight > 0 else { return 0 }
        return predict(sample.weight,sample.components)
    }
    func predict(_ weight:Double,_ parts:[Double]?) -> Double {
        guard let parts, parts.count == 4 else { return base*weight }
        return zip(parts,rates).reduce(0) { $0 + $1.0 * $1.1 }
    }
}

struct CalibrationResult {
    let model:String
    let intervals:Int
    let tests:Int
    let error:Double?
    let confidence:String
    fileprivate init(model:String,samples:[Interval]) {
        self.model = model
        intervals = samples.count
        var errors = [Double]()
        var days = Set<String>()
        // Never use the test interval or the subsequent weekly normalization to fit its prediction.
        for i in samples.indices.suffix(20) {
            guard let fit = Fit.train(Array(samples[max(0,i-20)..<i])) else { continue }
            let next = samples[i]
            let predicted = fit.predict(next.weight,next.complete ? next.categories : nil)
            errors.append(abs(predicted-next.delta))
            days.insert(Log.day(next.date))
        }
        tests = errors.count
        let mean = errors.reduce(0,+)/Double(max(1,errors.count))
        error = errors.isEmpty ? nil : mean
        if samples.suffix(20).contains(where:{ $0.inferred }) { confidence = tests == 0 ? "校准中" : "低" }
        else if tests >= 12 && days.count >= 3 && mean <= 0.25 { confidence = "高" }
        else if tests >= 5 && days.count >= 2 && mean <= 0.5 { confidence = "中" }
        else { confidence = tests == 0 ? "校准中" : "低" }
    }
}

struct QuotaAnalysis {
    struct Day {
        let date:Date
        let used:Double?
    }
    var days = [Day]()
    var results = [CalibrationResult]()
    var average:Double? {
        let values = days.compactMap(\.used)
        guard values.count >= 3 else { return nil }
        return values.reduce(0,+)/Double(values.count)
    }

    init() {}
    init(samples:[QuotaObservation],results:[CalibrationResult],now:Date) {
        self.results = results.sorted { $0.intervals > $1.intervals }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for:now)
        let valid = samples.filter { $0.used >= 0 && $0.reset > $0.date.timeIntervalSince1970 }
        let plan = valid.last?.plan
        let grouped = Dictionary(grouping:valid.filter { $0.plan == plan }) { calendar.startOfDay(for:$0.date) }
        for offset in -7 ... -1 {
            guard let date = calendar.date(byAdding:.day,value:offset,to:today) else { continue }
            let points = grouped[date] ?? []
            var change:Double?
            if let first = points.first, let last = points.last,
               last.date.timeIntervalSince(first.date) >= 3600,
               points.allSatisfy({ abs($0.reset-first.reset) <= 60 }) {
                var peak = first.used
                var consistent = true
                for p in points {
                    if p.used < peak - 1 { consistent = false; break }
                    peak = max(peak,p.used)
                }
                if consistent { change = peak-first.used }
            }
            days.append(Day(date:date,used:change))
        }
    }

    struct Forecast {
        let daysLeft:Double
        let remaining:Double
        let willRunOut:Bool
    }
    func forecast(week:QuotaWindow?,stamp:Date?,now:Date) -> Forecast? {
        guard let week, week.windowDurationMins == 10080,
              let stamp, (0...1800).contains(now.timeIntervalSince(stamp)),
              let reset = week.reset, reset > now, let average, average > 0 else { return nil }
        let untilReset = reset.timeIntervalSince(now)/86400
        let duration = week.remaining/average
        return Forecast(daysLeft:min(duration,untilReset),remaining:max(0,week.remaining-average*untilReset),
                        willRunOut:duration < untilReset)
    }
}


enum Subscription {
    static let storage = "subscriptionMonthlyUSDv1"
    static func key(_ account:String,_ plan:String) -> String {
        let raw = plan.lowercased().replacingOccurrences(of:" ",with:"")
        return account + "/" + (raw == "team" ? "business" : raw)
    }
    static func valid(_ monthly:Double) -> Bool { monthly.isFinite && monthly > 0 && monthly <= 100000 }
    static func load() -> [String:Double] {
        let data = UserDefaults.standard.dictionary(forKey:storage) ?? [:]
        return data.compactMapValues { ($0 as? NSNumber)?.doubleValue }.filter { valid($0.value) }
    }
}
