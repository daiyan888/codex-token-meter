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

    // Decode only the workspace identifier. No credentials are used or retained.
    private struct Login: Decodable {
        struct Identity: Decodable { let account_id:String? }
        let tokens:Identity?
    }
    static func signedIn(home:URL) -> String {
        guard let data = try? Data(contentsOf:home.appendingPathComponent("auth.json")),
              let login = try? JSONDecoder().decode(Login.self,from:data) else { return unknown }
        return key(login.tokens?.account_id)
    }
}

// One complete snapshot per source thread. A replay replaces it instead of adding deltas twice.
struct UsageSnapshot: Codable, Equatable {
    let id, session, account, project: String
    let primary: Bool
    let buckets: [Key:Usage]
    let latestTurn: String?
    let latestDate: Date?
    let completed: [String:String]
    let plan: String?
    let planDate: Date?

    init(_ log:Log) {
        id = log.id
        session = log.session
        account = log.account
        project = log.project
        primary = log.primary
        buckets = log.buckets
        latestTurn = log.latestUsage?.turn
        latestDate = log.latestUsage?.date
        completed = log.completed
        plan = log.plan
        planDate = log.planDate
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

    func capture(_ log:Log) {
        guard !log.id.isEmpty, !log.buckets.isEmpty else { return }
        let snapshot = UsageSnapshot(log)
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
