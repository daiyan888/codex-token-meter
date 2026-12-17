import SwiftUI

final class PriceMonitor: ObservableObject {
    @Published var book: PriceBook
    @Published var status = ""
    @Published var busy = false
    private let url: URL
    private var timer: Timer?
    private let available: Bool
    @Published private(set) var posts = [TiboPost]()
    @Published private(set) var newsUnread = false
    var hasUpdates:Bool { book.unread || newsUnread }
    private var newsTimer:Timer?
    private func loadNews() {
        let file = url.deletingLastPathComponent().appendingPathComponent("tibo-news.json")
        guard let data = try? Data(contentsOf:file), let rows = try? TiboPost.read(data),
              !rows.isEmpty, rows != posts else { return }
        posts = rows
        let prefs = UserDefaults.standard
        let seen = Set(prefs.stringArray(forKey:"tiboSeen") ?? [])
        let fresh = rows.filter { !seen.contains($0.id) }
        newsUnread = prefs.bool(forKey:"tiboUnread") || !fresh.isEmpty
        prefs.set(newsUnread,forKey:"tiboUnread")
        prefs.set(rows.map(\.id),forKey:"tiboSeen")
        onUpdate?(book,false)
        if !fresh.isEmpty { onNotice?(fresh.map { "Tibo · "+$0.summary }) }
    }
    private var retryAfter = Date.distantPast
    private var retryNeeded = false
    var onNotice: (([String]) -> Void)?
    private func publish(_ next:PriceBook) throws {
        try next.save(url)
        let changes = next.changes(since:book)
        let changed = next.versions.last?.rates != book.versions.last?.rates
        book = next
        onUpdate?(next,changed)
        if !changes.isEmpty { onNotice?(changes) }
    }
    var onUpdate: ((PriceBook,Bool) -> Void)?

    init(seed:Prices, directory:URL) {
        url = directory.appendingPathComponent("prices-history.json")
        do {
            book = try PriceBook.load(url,seed:seed)
            available = true
        } catch {
            book = PriceBook(seed:seed)
            available = false
            status = "历史文件读取失败，保留原文件并使用内置价格"
        }
    }

    func start() {
        loadNews()
        newsTimer = Timer.scheduledTimer(withTimeInterval:30,repeats:true) { [weak self] _ in self?.loadNews() }
        checkIfDue()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(didWake(_:)),
                                                           name:NSWorkspace.didWakeNotification,object:nil)
    }
    private func schedule() {
        timer?.invalidate()
        let due = book.automaticCheck(at:Date(),retry:retryNeeded ? retryAfter : nil)
        let delay = min(60, max(1, due.timeIntervalSinceNow))
        timer = Timer.scheduledTimer(withTimeInterval:delay,repeats:false) { [weak self] _ in self?.checkIfDue() }
    }
    @objc private func didWake(_ note:Notification) { checkIfDue() }
    func conversationStarted(at date:Date) {
        if book.dueForConversation(at:date) { check() }
    }
    private func checkIfDue() {
        guard available, !busy else { return }
        var scheduled = book
        do {
            try scheduled.applyScheduled(at:Date())
            if scheduled.versions.count != book.versions.count {
                try publish(scheduled)
            }
        } catch { status = "计划变价保存失败" }
        let now = Date()
        guard book.automaticCheck(at:now,retry:retryNeeded ? retryAfter : nil) <= now else {
            schedule()
            return
        }
        check()
    }
    func check() {
        guard available, !busy else { return }
        busy = true
        status = "正在核对官方价格…"
        retryNeeded = true
        retryAfter = Date().addingTimeInterval(3600)
        Task { @MainActor in
            defer { busy = false; schedule() }
            async let policyRequest = PolicySource.fetch()
            async let priceRequest = try? OfficialPrices.fetch()
            let (policies,pricing) = await (policyRequest,priceRequest)
            var failures = PolicySource.allCases.filter { policies[$0.rawValue] == nil }.map { $0.label }
            do {
                var next = book
                let now = Date()
                try next.applyScheduled(at:now)
                if let (rates,offers) = pricing {
                    try next.apply(rates,offers:offers,at:now)
                    if offers == nil { failures.append("优惠页") }
                } else {
                    failures.append("API 价格")
                }
                next.recordPolicies(policies,at:now)
                try publish(next)
                retryNeeded = !failures.isEmpty
                if !retryNeeded { retryAfter = .distantPast }
                status = retryNeeded ? failures.joined(separator:"、")+"未更新，保留旧记录，白天自动重试" : ""
            } catch {
                status = "更新失败，沿用本地记录 · 白天自动重试"
                NSLog("Token Meter: price update failed: %@",error.localizedDescription)
            }
        }
    }
    func acknowledge() {
        newsUnread = false
        UserDefaults.standard.set(false,forKey:"tiboUnread")
        var next = book
        next.unread = false
        do {
            try publish(next)
        } catch { status = "无法保存已读状态" }
    }
}

struct PricePanel: View {
    @ObservedObject var monitor: PriceMonitor

    var body: some View {
        VStack(spacing:10) {
            HStack {
                Link("官方定价",destination:OfficialPrices.api).foregroundStyle(MeterStyle.action)
                Spacer()
                if let date = monitor.book.checked {
                    Text("检查于 "+date.formatted(date:.abbreviated,time:.shortened))
                        .foregroundStyle(MeterStyle.muted)
                }
                Button("立即检查") { monitor.check() }
                    .buttonStyle(.borderless).foregroundStyle(MeterStyle.action).disabled(monitor.busy)
                    .help("对话间隔 30 分钟检查，9–24 时每 2 小时定时检查")
            }
            if !monitor.status.isEmpty { Text(monitor.status).foregroundStyle(.orange) }
            VStack(spacing:0) {
                HStack(spacing:4) {
                    Text("模型 · 美元 / 百万 tokens").frame(maxWidth:.infinity,alignment:.leading)
                    ForEach(["输入","缓存命中","输出","缓存写入"],id:\.self) { label in
                        Text(label).frame(width:61,alignment:.trailing)
                    }
                }.foregroundStyle(MeterStyle.muted).font(.caption).padding(.horizontal,14).padding(.vertical,10)
                Divider()
                ScrollView {
                    LazyVStack(spacing:0) {
                        if let rates = monitor.book.versions.last?.rates {
                            ForEach(rates.keys.sorted(),id:\.self) { key in
                                HStack(spacing:4) {
                                    Text(key).frame(maxWidth:.infinity,alignment:.leading).help(key)
                                    ForEach(0..<4,id:\.self) { index in
                                        let values = rates[key] ?? []
                                        Text(values.indices.contains(index) ? String(format:"%.6g",values[index]) : "—")
                                            .monospacedDigit().frame(width:61,alignment:.trailing)
                                    }
                                }.lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal,14).padding(.vertical,9)
                                Divider().padding(.leading,14)
                            }
                        }
                    }.textSelection(.enabled)
                }
            }.background(MeterStyle.surface).clipShape(RoundedRectangle(cornerRadius:18))
        }.font(.system(size:12)).frame(minHeight:168,idealHeight:168,maxHeight:.infinity)
    }
}

struct MessagePanel: View {
    @ObservedObject var monitor:PriceMonitor
    @State private var filter = 0
    private struct Item:Identifiable {
        let id:String
        let date:Date
        let title:String
        let lines:[String]
        let link:URL?
    }
    private var items:[Item] {
        var rows = [Item]()
        if filter != 1 {
            for (index,version) in monitor.book.versions.enumerated() where !version.changes.isEmpty {
                let count = version.changes.count
                let title = version.changes.contains { $0.contains("套餐额度") } ? "套餐额度说明" : "价格与优惠变动"
                rows.append(Item(id:"version-\(index)",date:version.effective,title:"\(title) · \(count) 条",
                                 lines:version.changes,link:nil))
            }
        }
        if filter != 2 {
            for post in monitor.posts {
                rows.append(Item(id:post.id,date:Date(timeIntervalSince1970:Double(post.published)),
                                 title:"Tibo · X 动态",lines:[post.summary],link:post.link))
            }
        }
        return rows.sorted { $0.date > $1.date }
    }
    var body: some View {
        VStack(spacing:9) {
            HStack {
                Picker("消息来源",selection:$filter) {
                    Text("全部").tag(0)
                    Text("Tibo").tag(1)
                    Text("官方").tag(2)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                if monitor.hasUpdates { Button("全部已读") { monitor.acknowledge() } }
            }
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    if items.isEmpty { Text("暂无消息").foregroundStyle(.secondary) }
                    ForEach(items) { item in
                        VStack(alignment:.leading,spacing:6) {
                            HStack {
                                Image(systemName:item.link == nil ? "doc.text" : "bubble.left")
                                    .foregroundStyle(MeterStyle.action)
                                Text(item.title).font(.system(size:13,weight:.semibold))
                                Spacer()
                                Text(item.date.formatted(date:.abbreviated,time:.shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if let link = item.link {
                                Text(verbatim:item.lines[0]).fixedSize(horizontal:false,vertical:true)
                                Link("查看 X 原文 ↗",destination:link)
                            } else {
                                DisclosureGroup("查看变动明细") {
                                    ForEach(item.lines.indices,id:\.self) { i in
                                        Text(verbatim:item.lines[i]).frame(maxWidth:.infinity,alignment:.leading)
                                            .fixedSize(horizontal:false,vertical:true).padding(.vertical,3)
                                    }
                                }
                            }
                        }.padding(15).meterCard()
                    }
                    if filter != 1 {
                        DisclosureGroup("官方说明与当前优惠") {
                            ForEach(PolicySource.allCases,id:\.rawValue) { source in
                                Link(source.label,destination:source.url)
                            }
                            Link("Codex 优惠",destination:OfficialPrices.codex)
                            ForEach(monitor.book.promotions,id:\.self) { Text($0).fixedSize(horizontal:false,vertical:true) }
                            if let policy = monitor.book.policies?[PolicySource.help.rawValue]?.first(where:{
                                $0.contains("GPT-6.3 Astra") && $0.contains("included usage")
                            }) { Text(policy).fixedSize(horizontal:false,vertical:true) }
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
            }.frame(minHeight:150,idealHeight:150,maxHeight:.infinity)
        }.font(.callout)
    }
}

struct PriceNotice: View {
    let changes:[String]
    let close:NSButton
    let details:NSButton
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Label("价格与额度动态",systemImage:"bell.fill").font(.headline)
                Spacer()
                Text("\(changes.count) 项").foregroundStyle(.secondary)
            }
            ForEach(Array(changes.prefix(2).enumerated()),id:\.offset) { _,line in
                Text(line).font(.caption).lineLimit(3).fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Spacer()
                NoticeAction(button:close).fixedSize()
                NoticeAction(button:details).fixedSize()
            }
        }.padding(14).frame(width:373).notificationSurface()
    }
}
private struct NoticeAction: NSViewRepresentable {
    let button:NSButton
    func makeNSView(context:Context) -> NSButton { button }
    func updateNSView(_ view:NSButton,context:Context) {}
}
