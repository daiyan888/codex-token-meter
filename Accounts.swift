import Foundation
import CryptoKit

enum Account {
    static let unknown = "unknown"
    static let current = "current"
    static let all = "all"

    static func key(_ value:String?) -> String {
        guard let value, !value.isEmpty else { return unknown }
        return SHA256.hash(data:Data(value.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    static func label(_ key:String) -> String {
        key == unknown ? "未识别账号" : "账号 "+key.prefix(6).uppercased()
    }

    private struct Login: Decodable {
        struct Identity: Decodable { let account_id:String?, id_token:String? }
        let tokens:Identity?
    }

    // Unverified display metadata only. Never use the name or claims for accounting.
    private static func displayName(_ token:String?, matching id:String) -> String? {
        guard let token else { return nil }
        let parts = token.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count == 3 else { return nil }
        var base64 = parts[1].replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        base64 += String(repeating:"=",count:(4-base64.count%4)%4)
        guard let data = Data(base64Encoded:base64),
              let payload = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let identity = payload["https://api.openai.com/auth"] as? [String:Any],
              identity["chatgpt_account_id"] as? String == id,
              let name = (payload["name"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines),
              !name.isEmpty, !name.contains("@"), name.rangeOfCharacter(from:.controlCharacters) == nil
        else { return nil }
        return String(name.prefix(32))
    }

    static func profile(home:URL) -> (key:String,name:String?) {
        guard let data = try? Data(contentsOf:home.appendingPathComponent("auth.json")),
              let login = try? JSONDecoder().decode(Login.self,from:data),
              let id = login.tokens?.account_id, !id.isEmpty else { return (unknown,nil) }
        return (key(id),displayName(login.tokens?.id_token,matching:id))
    }
}

// One complete snapshot per source thread. A replay replaces it instead of adding deltas twice.
struct UsageSnapshot: Codable, Equatable {
    let id, session, project: String
    var account:String
    // Optional for archives created before per-turn account tracking.
    var owners:[String:String]?
    var dates:[String:Date]?
    var turnPlans:[String:String]?
    var observations:[QuotaObservation]?
    let primary: Bool
    var buckets: [Key:Usage]
    var latestTurn: String?
    var latestDate: Date?
    let completed: [String:String]
    var plan: String?
    var planDate: Date?

    init(_ log:Log, owners:[String:String]) {
        self.owners = owners.isEmpty ? nil : owners
        dates = log.dates
        turnPlans = log.turnPlans
        id = log.id
        session = log.session
        account = log.account
        project = log.project
        observations = log.observations.isEmpty ? nil : log.observations
        primary = log.primary
        buckets = log.buckets
        latestTurn = log.latestUsage?.turn
        latestDate = log.latestUsage?.date
        completed = log.completed
        plan = log.plan
        planDate = log.planDate
    }
    // Project shared threads into disjoint views, retaining a single snapshot on disk.
    func parts(root:UsageSnapshot?) -> [UsageSnapshot] {
        guard let owners = root?.owners, !owners.isEmpty else { return [self] }
        let groups = Dictionary(grouping:buckets.keys) { owners[$0.turn] ?? account }
        return groups.map { owner,keys in
            var part = self
            part.account = owner
            part.buckets = Dictionary(uniqueKeysWithValues:keys.map { ($0,buckets[$0]!) })
            let turns = Set(keys.map(\.turn))
            let times = dates?.filter { turns.contains($0.key) } ?? [:]
            let recent = times.max { $0.value < $1.value }
            part.latestTurn = recent?.key
            part.latestDate = recent?.value
            let rated = times.filter { turnPlans?[$0.key] != nil }.max { $0.value < $1.value }
            part.plan = rated.flatMap { turnPlans?[$0.key] }
            part.planDate = rated?.value
            return part
        }
    }
    var total:Int { buckets.values.reduce(0) { $0 + $1.total } }
}

final class UsageArchive {
    private let directory:URL?
    private(set) var records = [String:UsageSnapshot]()
    private(set) var errors = 0
    private var pending = Set<String>()

    init(directory:URL?) {
        self.directory = directory
        guard let directory else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            for url in try fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil) where url.pathExtension == "plist" {
                do {
                    let entry = try PropertyListDecoder().decode(UsageSnapshot.self,from:Data(contentsOf:url))
                    guard url.deletingPathExtension().lastPathComponent == Account.key(entry.id) else { errors += 1; continue }
                    records[entry.id] = entry
                } catch { errors += 1 }
            }
        } catch { errors += 1 }
    }

    func capture(_ log:Log, login:String, since:Date) {
        guard !log.id.isEmpty, !log.buckets.isEmpty else { return }
        var owners = records[log.id]?.owners ?? [:]
        if log.primary && login != Account.unknown && login != log.account {
            for (turn,start) in log.starts where start >= since && owners[turn] == nil {
                owners[turn] = login
            }
        }
        let snapshot = UsageSnapshot(log,owners:owners)
        if let previous = records[log.id] {
            guard previous != snapshot, snapshot.total >= previous.total else { return }
        }
        records[log.id] = snapshot
        if directory != nil { pending.insert(log.id) }
    }

    func flush() -> Int {
        guard let directory else { return 0 }
        for id in pending {
            do {
                let data = try PropertyListEncoder().encode(records[id]!)
                try data.write(to:directory.appendingPathComponent(Account.key(id)+".plist"),options:.atomic)
                pending.remove(id)
            } catch { continue }
        }
        return errors + pending.count
    }
}
