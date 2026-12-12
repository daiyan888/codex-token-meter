import SwiftUI

final class PriceMonitor: ObservableObject {
    @Published var book: PriceBook
    @Published var status = ""
    @Published var busy = false
    private let url: URL
    private var timer: Timer?
    private let available: Bool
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
        VStack(alignment:.leading,spacing:6) {
            HStack {
                if let date = monitor.book.checked {
                    Text("上次检查 "+date.formatted(date:.abbreviated,time:.shortened))
                }
                Spacer()
                if monitor.book.unread { Button("标为已读") { monitor.acknowledge() } }
                Button("立即检查") { monitor.check() }.disabled(monitor.busy)
            }
            if !monitor.status.isEmpty { Text(monitor.status).foregroundStyle(.orange) }
            HStack {
                Text("对话 30 分钟 · 9–24 时每 2 小时").foregroundStyle(.secondary)
                Spacer()
                Link("官方 API 定价",destination:OfficialPrices.api)
                Link("Codex 优惠",destination:OfficialPrices.codex)
            }
            HStack {
                if let date = monitor.book.policyChecked {
                    Text("政策 "+date.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(.secondary)
                }
                Spacer()
                ForEach(PolicySource.allCases,id:\.rawValue) { source in
                    Link(source.label,destination:source.url)
                }
            }
            Text("每百万 tokens · 普通输入 / 缓存命中 / 输出 / 缓存写入").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment:.leading,spacing:6) {
                    if monitor.book.unread, let latest = monitor.book.versions.last {
                        Text("最近更新 · "+latest.effective.formatted()).bold().foregroundStyle(.teal)
                        ForEach(latest.changes,id:\.self) { Text($0).fixedSize(horizontal:false,vertical:true) }
                        Divider()
                    }
                    if let paragraphs = monitor.book.policies?[PolicySource.help.rawValue],
                       let policy = paragraphs.first(where:{ $0.contains("GPT-6.3 Astra") && $0.contains("included usage") }) {
                        DisclosureGroup("GPT-6.3 Astra 套餐额度原文") {
                            Text(policy).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                    if let latest = monitor.book.versions.last {
                        ForEach(latest.rates.keys.sorted(),id:\.self) { key in
                            HStack {
                                Text(key)
                                Spacer()
                                Text(formatRate(latest.rates[key] ?? [])).monospacedDigit()
                            }
                        }
                    }
                    Divider()
                    Text("变动记录 · 按检测时间生效").bold()
                    ForEach(monitor.book.versions.indices.reversed(),id:\.self) { index in
                        let entry = monitor.book.versions[index]
                        if !entry.changes.isEmpty && !(monitor.book.unread && index == monitor.book.versions.count - 1) {
                            Text(entry.effective.formatted()).bold()
                            ForEach(entry.changes,id:\.self) { Text($0).fixedSize(horizontal:false,vertical:true) }
                        }
                    }
                }.textSelection(.enabled)
            }.frame(minHeight:150,idealHeight:150,maxHeight:.infinity)
        }.font(.caption)
    }
}

struct PriceNotice: View {
    let changes:[String]
    let close:NSButton
    let details:NSButton
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Label("价格与优惠有更新",systemImage:"bell.fill").font(.headline)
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
        }.padding(14).frame(width:373).background(.regularMaterial,in:RoundedRectangle(cornerRadius:15))
    }
}
private struct NoticeAction: NSViewRepresentable {
    let button:NSButton
    func makeNSView(context:Context) -> NSButton { button }
    func updateNSView(_ view:NSButton,context:Context) {}
}
