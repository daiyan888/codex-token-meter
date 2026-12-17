import Foundation
import Darwin

struct QuotaWindow: Codable, Equatable {
    let usedPercent: Double
    let windowDurationMins: Int?
    let resetsAt: TimeInterval?
    var remaining: Double { min(100,max(0,100-usedPercent)) }
    var label: String {
        guard let minutes = windowDurationMins, minutes > 0 else { return "套餐" }
        if minutes == 10080 { return "每周" }
        if minutes % 1440 == 0 { return "\(minutes/1440) 天" }
        if minutes % 60 == 0 { return "\(minutes/60) 小时" }
        return "\(minutes) 分钟"
    }
    var reset: Date? {
        guard let resetsAt, resetsAt > 0 else { return nil }
        return Date(timeIntervalSince1970:resetsAt)
    }
}

struct QuotaSnapshot: Codable {
    let windows:[QuotaWindow]
    let date:Date
    static func fromLog(_ limits:Object, at date:Date) -> QuotaSnapshot? {
        guard limits["limit_id"] as? String == "codex" else { return nil }
        let rows = ["primary","secondary"].compactMap { key -> QuotaWindow? in
            guard let value = limits[key] as? Object,
                  let percent = (value["used_percent"] as? NSNumber)?.doubleValue, (0...100).contains(percent) else { return nil }
            return QuotaWindow(usedPercent:percent,windowDurationMins:(value["window_minutes"] as? NSNumber)?.intValue,
                               resetsAt:(value["resets_at"] as? NSNumber)?.doubleValue)
        }
        return rows.isEmpty ? nil : QuotaSnapshot(windows:rows,date:date)
    }
}

enum QuotaError: Error {
    case loginRequired
    case missingCLI, unavailable, mismatch, timeout
}

enum QuotaReader {
    private struct Limits: Decodable {
        let limitId: String?
        let primary, secondary: QuotaWindow?
    }
    private struct Response: Decodable {
        let accountId: String?
        let rateLimits: Limits?
        let rateLimitsByLimitId: [String:Limits]?
    }

    static func decode(_ data:Data, account:String) throws -> [QuotaWindow] {
        let result = try JSONDecoder().decode(Response.self,from:data)
        guard account != Account.unknown, Account.key(result.accountId) == account else {
            throw QuotaError.mismatch
        }
        guard let limits = result.rateLimitsByLimitId?["codex"] ?? result.rateLimits,
              limits.limitId == nil || limits.limitId == "codex" else { throw QuotaError.unavailable }
        let windows = [limits.primary,limits.secondary].compactMap { $0 }
        guard !windows.isEmpty else { throw QuotaError.unavailable }
        return windows
    }

    // External auth is opt-in. Never decode or rotate CC Switch refresh tokens.
    private struct SavedLogin:Decodable {
        struct Token:Decodable {
            let account_id:String?
            let access_token:String?
        }
        let tokens:Token?
    }
    private struct Stash:Decodable { let logins:[String:SavedLogin] }
    private struct Managed:Decodable { let accounts:[String:SavedLogin.Token] }

    private static func externalLogin(_ account:String, home:URL) throws -> Data {
        guard UserDefaults.standard.bool(forKey:"useCCSwitchQuota") else { throw QuotaError.loginRequired }
        let directory = home.appendingPathComponent(".cc-switch")
        var entries = [SavedLogin.Token]()
        if let data = try? Data(contentsOf:directory.appendingPathComponent("codex_oauth_auth.json")),
           let managed = try? JSONDecoder().decode(Managed.self,from:data) {
            entries += managed.accounts.values
        }
        if let data = try? Data(contentsOf:directory.appendingPathComponent("codex-login-stash.json")),
           let stash = try? JSONDecoder().decode(Stash.self,from:data) {
            entries += stash.logins.values.compactMap { $0.tokens }
        }
        for entry in entries {
            guard let id = entry.account_id, Account.key(id) == account,
                  let token = entry.access_token, !token.isEmpty, token.utf8.count < 12000 else { continue }
            let params = ["type":"chatgptAuthTokens","accessToken":token,"chatgptAccountId":id]
            return try JSONSerialization.data(withJSONObject:["id":3,"method":"account/login/start","params":params])
        }
        throw QuotaError.loginRequired
    }

    // Isolate the external account from the running desktop and its managed auth file.
    static func read(account:String,localOnly:Bool = false) throws -> [QuotaWindow] {
        let fm = FileManager.default
        guard account != Account.unknown && account != Account.all else { throw QuotaError.loginRequired }
        let home = fm.homeDirectoryForCurrentUser
        let active = Account.profile(home:home.appendingPathComponent(".codex")).key
        let external = account != active
        if localOnly && external { throw QuotaError.mismatch }
        let login = external ? try externalLogin(account,home:home) : nil
        let paths = ["/Applications/ChatGPT.app","/Applications/Codex.app",
                     fm.homeDirectoryForCurrentUser.path+"/Applications/ChatGPT.app",
                     fm.homeDirectoryForCurrentUser.path+"/Applications/Codex.app"]
            .flatMap { [$0+"/Contents/Resources/codex-cli/bin/codex",$0+"/Contents/Resources/codex"] }
            + ["/opt/homebrew/bin/codex","/usr/local/bin/codex"]
        guard let path = paths.first(where:{ (!external || $0.hasPrefix("/Applications/")) && fm.isExecutableFile(atPath:$0) }) else { throw QuotaError.missingCLI }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath:path)
        process.arguments = ["app-server","--listen","stdio://"]
        process.currentDirectoryURL = fm.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let isolated = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if external {
            try fm.createDirectory(at:isolated,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            process.environment = ["CODEX_HOME":isolated.path,"HOME":isolated.path,"PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
            process.currentDirectoryURL = isolated
        }
        defer { if external { try? fm.removeItem(at:isolated) } }
        let request = """
        {"method":"initialize","id":1,"params":{"clientInfo":{"name":"token_meter","version":"1.0"},"capabilities":{"experimentalApi":true}}}
        {"method":"initialized"}

        """
        let read = Data("{\"method\":\"account/rateLimits/read\",\"id\":2}\n".utf8)
        var initial = Data(request.utf8)
        if let login {
            initial.append(login)
            initial.append(10)
        } else { initial.append(read) }
        try input.fileHandleForWriting.write(contentsOf:initial)
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            for _ in 0..<20 where process.isRunning { Thread.sleep(forTimeInterval:0.025) }
            if process.isRunning { process.terminate() }
        }
        let handle = output.fileHandleForReading
        var fd = pollfd(fd:handle.fileDescriptor,events:Int16(POLLIN),revents:0)
        var buffer = Data()
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while ProcessInfo.processInfo.systemUptime < deadline {
            let ready = poll(&fd,1,250)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw QuotaError.unavailable }
            let data = handle.availableData
            guard !data.isEmpty, buffer.count+data.count < 2_000_000 else { throw QuotaError.unavailable }
            buffer.append(data)
            while let end = buffer.firstIndex(of:10) {
                let line = buffer[..<end]
                buffer.removeFirst(line.count+1)
                guard let row = try? JSONSerialization.jsonObject(with:line) as? [String:Any],
                      let id = row["id"] as? Int else { continue }
                if external && row["method"] as? String == "account/chatgptAuthTokens/refresh" {
                    throw QuotaError.loginRequired
                }
                if external && id == 3 {
                    guard row["error"] == nil else { throw QuotaError.loginRequired }
                    try input.fileHandleForWriting.write(contentsOf:read)
                    continue
                }
                guard id == 2 else { continue }
                if external && row["error"] != nil { throw QuotaError.loginRequired }
                guard let result = row["result"] as? [String:Any] else { throw QuotaError.unavailable }
                return try decode(JSONSerialization.data(withJSONObject:result),account:account)
            }
        }
        throw QuotaError.timeout
    }
}
