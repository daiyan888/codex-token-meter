import Foundation
import SQLite3

func speed(_ name:String?) -> String? {
    switch name?.lowercased() {
    case "standard","default": return "standard"
    case "priority","fast": return "fast"
    case "ultrafast","ultra_fast": return "ultrafast"
    case "batch": return "batch"
    case nil,"","auto","unset": return nil
    default: return "unknown"
    }
}

// Only retain the thread/turn identifiers and service tier, never request text.
struct TierIndex {
    private var highWater: Int64 = 0
    private(set) var values = [String:String]()
    private let cache: URL?
    init(cache:URL?) {
        self.cache = cache
        if let cache, let data = try? Data(contentsOf:cache),
           let prior = try? JSONDecoder().decode([String:String].self,from:data) { values = prior }
    }

    mutating func refresh(home:URL) -> Set<String> {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(home.appendingPathComponent("logs_2.sqlite").path,&db,SQLITE_OPEN_READONLY,nil) == SQLITE_OK else { return [] }
        let sql = """
        SELECT id,thread_id,feedback_log_body FROM logs WHERE id > ? AND target='feedback_tags'
          AND thread_id IS NOT NULL AND instr(feedback_log_body,'"service_tier"') > 0 ORDER BY id
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt,1,highWater)
        var changed = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            highWater = sqlite3_column_int64(stmt,0)
            let thread = String(cString:sqlite3_column_text(stmt,1))
            let body = String(cString:sqlite3_column_text(stmt,2))
            guard let start = body.range(of:"tags_json="),
                  let tags = try? JSONSerialization.jsonObject(with:Data(body[start.upperBound...].utf8)) as? Object,
                  let tier = speed(tags["service_tier"] as? String),
                  let match = body[..<start.lowerBound].range(of:#"turn[._]id="?([a-fA-F0-9-]{36})"#,options:[.regularExpression,.backwards]) else { continue }
            let key = thread+"/"+body[match].suffix(36)
            if values[key] != tier {
                values[key] = tier
                changed.insert(thread)
            }
        }
        if !changed.isEmpty, let cache {
            do {
                try FileManager.default.createDirectory(at:cache.deletingLastPathComponent(),withIntermediateDirectories:true)
                try JSONEncoder().encode(values).write(to:cache,options:.atomic)
            } catch { NSLog("Token Meter: tier cache unavailable: %@",error.localizedDescription) }
        }
        return changed
    }
}
