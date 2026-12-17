import SwiftUI

// Semantic colors adapt without changing the system's appearance setting.
enum MeterStyle {
    private static func pair(_ light:Int,_ dark:Int) -> NSColor {
        NSColor(name:nil) { appearance in
            let rgb = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed:CGFloat(rgb >> 16)/255,green:CGFloat(rgb >> 8 & 255)/255,
                           blue:CGFloat(rgb & 255)/255,alpha:1)
        }
    }
    static let canvas = pair(0xf5f5f7,0x101012)
    static let surface = Color(nsColor:pair(0xffffff,0x1d1d1f))
    static let ink = Color(nsColor:pair(0x1d1d1f,0xf5f5f7))
    static let action = Color(nsColor:pair(0x0066cc,0x2997ff))
    static let muted = Color(nsColor:pair(0x636368,0xb0b0b5))
}
extension View {
    func meterCard() -> some View {
        background(MeterStyle.surface,in:RoundedRectangle(cornerRadius:18,style:.continuous))
    }
}

struct Dashboard: View {
    @ObservedObject var store: Store
    @ObservedObject var monitor: PriceMonitor
    @AppStorage("useCCSwitchQuota") private var useCCSwitchQuota = false
    private var s: Summary { store.data }
    private var tab: Int { store.tab }
    private let labels = ["会话","项目","模型","价格","消息","额度分析"]
    private var rows:[String:Usage] {
        switch tab {
        case 0: return s.sessions
        case 1: return s.projects
        default: return s.models
        }
    }
    private func name(_ key:String) -> String {
        tab == 0 ? (s.titles[key] ?? "会话") : key
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            controls
            if store.ready && s.quotaKey != Account.all && s.quotaKey != Account.unknown {
                QuotaStrip(monitor:store.quota)
            }
            if !store.ready { ProgressView("正在读取本机会话…") }
            if s.archiveErrors > 0 { Text("存档异常，部分历史可能缺失或尚未保存").foregroundStyle(.orange) }
            if s.errors > 0 { Text("有 \(s.errors) 处日志读取异常，统计可能不完整").foregroundStyle(.orange) }
            if let turn = s.latest {
                SessionSummary(current:s.turns[turn] ?? Usage(),
                               cumulative:s.sessions[turn.session] ?? Usage(),showWeek:s.quotaKey != Account.all && s.quotaKey != Account.unknown)
            }
            HStack(spacing:0) {
                metric("今日",s.today)
                Divider().frame(height:36)
                metric("本月",s.month)
                Divider().frame(height:36)
                metric("全部",s.all)
            }.padding(.vertical,12).meterCard()
            tabs
            if tab == 3 { PricePanel(monitor:monitor) }
            else if tab == 4 { MessagePanel(monitor:monitor) }
            else if tab == 5 {
                AnalysisPanel(report:s.analysis,monitor:store.quota,
                              selected:s.quotaKey != Account.all && s.quotaKey != Account.unknown)
            } else { records }
            HStack(spacing:5) {
                Image(systemName:"info.circle")
                Text(s.all.subscriptionUSD == nil ? "套餐等价参考" : "订阅成本估算")
                Text("· 含子代理")
                Spacer()
                if s.all.partialCost { Text("* 仅含已分摊部分") }
                else if s.all.unknown > 0 { Text("* 未计价 "+s.all.unknown.formatted()+" tokens") }
            }.font(.system(size:11)).foregroundStyle(MeterStyle.muted).lineLimit(1).minimumScaleFactor(0.8)
                .help(explanation)
        }.padding(.horizontal,20).padding(.top,10).padding(.bottom,14)
            .foregroundStyle(MeterStyle.ink).tint(MeterStyle.action)
            .background(Color(nsColor:MeterStyle.canvas))
            .onChange(of:useCCSwitchQuota) { _,_ in
                if s.scope != Account.current { store.quota.resetAuthorization() }
            }
    }

    private var explanation:String {
        var text = "含子代理。速度未知的 "+s.all.assumed.formatted()+" tokens 按 Standard 估算。星号表示费用未覆盖全部用量。"
        let tokens = s.latest.flatMap { s.sessions[$0.session]?.eligibleTokens } ?? 0
        text += "\n符合条件的 6.3 Astra 标准用量按约 ⅓ 折算，其余保留原价。当前会话折算 "+tokens.formatted()+" tokens，非实际扣费。"
        text += "\n周额度按最近 28 天的用量与官方周额度变化估算，累计可跨周。百分比后的 * 表示仅覆盖部分用量。"
        let fee = s.plans[s.quotaKey].flatMap { s.monthlyFees[Subscription.key(s.quotaKey,$0)] }
        let budget = fee.map { String(format:"月费 $%.2f · 每周 $%.2f",$0,$0*12/52) } ?? "各账号和套餐单独设置月费"
        return budget + "\n按月费 × 12 ÷ 52 × 周额度占比分摊，非实际扣款。* 表示仅计入已覆盖部分。未能分摊的单项标注参考，不混入已分摊金额。\n今日 " + s.today.costHelp + "\n原套餐等价说明 · " + text
    }

    private var controls: some View {
        HStack(spacing:10) {
            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:36,height:36).accessibilityHidden(true)
            Picker("统计账号",selection:Binding(get:{ s.scope },set:{ store.selectAccount?($0) })) {
                Text("当前 · "+store.accountLabel(s.signedIn)).tag(Account.current)
                Divider()
                ForEach(s.accounts.filter { $0 != s.signedIn },id:\.self) { Text(store.accountLabel($0)).tag($0) }
                Divider()
                Text("全部账号").tag(Account.all)
            }.labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).font(.system(size:14,weight:.semibold)).disabled(!store.ready).help("统计账号")
            Spacer(minLength:0)
            Menu {
                Button("设置订阅月费…") { store.editMonthlyFee() }
                    .disabled(!store.ready || s.plans[s.quotaKey] == nil || s.quotaKey == Account.unknown)
                Button("设置账号昵称…") { store.renameAccount() }
                    .disabled(!store.ready || s.scope == Account.all || s.scope == Account.unknown ||
                              (s.scope == Account.current && s.signedIn == Account.unknown))
                Button("显示用量浮窗") { store.showReceipt?() }.disabled(!store.ready)
                Toggle("使用 CC Switch 已有授权查询额度",isOn:$useCCSwitchQuota)
                Toggle("对话结束提示",isOn:$store.notices)
                Button("立即检查价格") { monitor.check() }.disabled(monitor.busy)
                Button("费用计算说明") {
                    let alert = NSAlert()
                    alert.messageText = "费用计算说明"
                    alert.informativeText = explanation
                    alert.runModal()
                }
                Divider()
                Button("退出 Codex Token Meter") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: {
                Image(systemName:"ellipsis").font(.system(size:15,weight:.bold)).frame(width:30,height:30).background(MeterStyle.surface,in:Circle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("更多操作").accessibilityLabel("更多操作")
        }
    }

    private func metric(_ label:String,_ usage:Usage) -> some View {
        VStack(spacing:3) {
            Text(label).font(.system(size:12)).foregroundStyle(MeterStyle.muted)
            Text(usage.money).help(usage.costHelp).font(.system(size:20,weight:.semibold))
            Text(usage.count+" tokens").font(.system(size:11)).foregroundStyle(MeterStyle.muted)
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth:.infinity).padding(.horizontal,10)
    }

    private var tabs: some View {
        HStack(spacing:13) {
            ForEach(labels.indices,id:\.self) { i in
                Button {
                    store.tab = i
                } label: {
                    Text(labels[i]).font(.system(size:13,weight:.semibold))
                        .foregroundStyle(tab == i ? MeterStyle.action : MeterStyle.muted)
                        .padding(.vertical,7)
                        .overlay(alignment:.bottom) {
                            if tab == i { Capsule().fill(MeterStyle.action).frame(height:2) }
                        }
                        .overlay(alignment:.topTrailing) {
                            if i == 4 && monitor.hasUpdates {
                                Circle().fill(.orange).frame(width:6,height:6).offset(x:6,y:3)
                            }
                        }
                }.buttonStyle(.plain)
            }
            Spacer(minLength:4)
            if tab < 3 {
                HStack(spacing:6) {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索"+labels[tab],text:$store.query).textFieldStyle(.plain)
                    if !store.query.isEmpty {
                        Button { store.query = "" } label: { Image(systemName:"xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal,9).frame(minWidth:105,idealWidth:145,maxWidth:160,minHeight:27,maxHeight:27)
                    .background(MeterStyle.surface,in:Capsule())
            }
        }
    }

    private var records: some View {
        let list = rows.filter { store.query.isEmpty || name($0.key).localizedCaseInsensitiveContains(store.query)
            || $0.key.localizedCaseInsensitiveContains(store.query) }.sorted { $0.value.total > $1.value.total }
        return ScrollView {
            LazyVStack(spacing:0) {
                if list.isEmpty {
                    Text(store.query.isEmpty ? "暂无用量记录" : "没有匹配的记录")
                        .foregroundStyle(.secondary).padding(.top,64)
                }
                ForEach(list,id:\.key) { key, usage in
                    HStack(spacing:10) {
                        Image(systemName:["bubble.left","folder","cpu","tag"][tab])
                            .foregroundStyle(MeterStyle.action).frame(width:30,height:30)
                            .background(MeterStyle.action.opacity(0.075),in:Circle())
                        VStack(alignment:.leading,spacing:4) {
                            Text(name(key)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            Text(usage.count+" tokens · 输入 "+Usage.compact(usage.input)+" · 输出 "+Usage.compact(usage.output))
                                .font(.system(size:11)).foregroundStyle(MeterStyle.muted).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        Spacer(minLength:0)
                        VStack(alignment:.trailing,spacing:4) {
                            Text(usage.money).help(usage.costHelp).monospacedDigit().fontWeight(.semibold).fixedSize()
                            if s.quotaKey != Account.all && s.quotaKey != Account.unknown {
                                Text("周额度 "+usage.weeklyLabel).font(.system(size:11)).foregroundStyle(MeterStyle.muted)
                                    .fixedSize().help(usage.weeklyHelp)
                            }
                        }
                    }.padding(.horizontal,16).padding(.vertical,11)
                        .contentShape(Rectangle()).help(name(key)+" · "+String(key.suffix(6))+"\n"+usage.detail)
                    Divider().padding(.leading,56)
                }
            }
        }.id(tab).frame(minHeight:168,idealHeight:168,maxHeight:.infinity).background(MeterStyle.surface).clipShape(RoundedRectangle(cornerRadius:18))
    }
}

private struct SessionSummary: View {
    let current:Usage
    let cumulative:Usage
    let showWeek:Bool

    var body: some View {
        VStack(spacing:16) {
            HStack(spacing:0) {
                metric("会话累计",cumulative)
                Divider().frame(height:58)
                metric("本轮",current)
            }
            HStack(spacing:10) {
                detail("本轮输入",current.uncachedInput)
                Spacer(minLength:0)
                detail("缓存",current.cacheTokens)
                Spacer(minLength:0)
                detail("输出",current.output)
            }.padding(.horizontal,16).padding(.vertical,9)
                .background(Color(nsColor:MeterStyle.canvas),in:Capsule())
        }.padding(16).meterCard()
    }

    private func detail(_ title:String,_ amount:Int) -> some View {
        HStack(spacing:5) {
            Text(title).foregroundStyle(MeterStyle.muted)
            Text(amount.formatted()).fontWeight(.medium).monospacedDigit()
        }.font(.system(size:12)).lineLimit(1).minimumScaleFactor(0.75)
    }

    private func metric(_ label:String,_ usage:Usage) -> some View {
        VStack(spacing:3) {
            HStack(spacing:6) {
                Text(label).font(.system(size:13,weight:.medium)).foregroundStyle(MeterStyle.muted)
                if showWeek {
                    Text("周额度 "+usage.weeklyLabel).font(.system(size:11)).foregroundStyle(MeterStyle.action)
                        .help(usage.weeklyHelp)
                }
            }
            Text(usage.money).help(usage.costHelp).font(.system(size:33,weight:.semibold)).tracking(-1.1).monospacedDigit().frame(height:40)
            Text(usage.count+" tokens").font(.system(size:12)).foregroundStyle(MeterStyle.muted)
        }.lineLimit(1).minimumScaleFactor(0.55).frame(maxWidth:.infinity).padding(.horizontal,9)
    }
}

final class QuotaMonitor: ObservableObject {
    @Published private(set) var windows = [QuotaWindow]()
    @Published private(set) var busy = false
    @Published private(set) var timestamp: Date?
    @Published private(set) var message = ""
    var onCheck:((String,QuotaSnapshot) -> Void)?
    private var account = Account.unknown
    private var attempted = Date.distantPast
    private var generation = 0
    private let cacheKey = "quotaSnapshotsV1"
    private var snapshots = (UserDefaults.standard.data(forKey:"quotaSnapshotsV1").flatMap {
        try? JSONDecoder().decode([String:QuotaSnapshot].self,from:$0)
    }) ?? [:]

    func record(_ updates:[String:QuotaSnapshot]) {
        var changed = false
        for (key,snapshot) in updates where snapshot.date > (snapshots[key]?.date ?? .distantPast) {
            snapshots[key] = snapshot
            changed = true
            if account == key { restore() }
        }
        if changed, let data = try? JSONEncoder().encode(snapshots) {
            UserDefaults.standard.set(data,forKey:cacheKey)
        }
    }

    private func restore() {
        windows = snapshots[account]?.windows ?? []
        timestamp = snapshots[account]?.date
        message = windows.isEmpty ? "" : "上次记录"
    }

    func select(_ key:String) {
        guard key != account else { return }
        generation += 1
        account = key
        restore()
        busy = false
        attempted = .distantPast
    }

    func resetAuthorization() {
        generation += 1
        busy = false
        restore()
        refresh()
    }

    func refresh(interval:TimeInterval = 0,localOnly:Bool = false) {
        guard account != Account.unknown, account != Account.all, !busy else { return }
        let now = Date()
        if message.isEmpty && windows.contains(where:{ ($0.reset ?? .distantFuture) <= now }) {
            message = "上次记录"
            attempted = .distantPast
        }
        guard now.timeIntervalSince(attempted) >= interval else { return }
        let key = account, request = generation
        attempted = now
        busy = true
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result = Result { try QuotaReader.read(account:key,localOnly:localOnly) }
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.generation else { return }
                self.busy = false
                switch result {
                case .success(let rows):
                    guard rows.allSatisfy({ ($0.reset ?? .distantFuture) > Date() }) else {
                        self.message = "等待额度重置"
                        return
                    }
                    let snapshot = QuotaSnapshot(windows:rows,date:Date())
                    self.record([key:snapshot])
                    self.onCheck?(key,snapshot)
                    self.message = ""
                case .failure(let error):
                    if case QuotaError.loginRequired = error {
                        self.message = self.windows.isEmpty ? "需在 Codex 登录此账号" : "上次记录 · 需重新登录"
                    } else if case QuotaError.mismatch = error {
                        self.windows = []
                        self.timestamp = nil
                        self.message = "请确认 Codex 登录账号"
                    } else if case QuotaError.missingCLI = error {
                        self.message = "未找到 Codex CLI"
                    } else {
                        self.message = self.windows.isEmpty ? "暂时无法获取" : "上次结果"
                    }
                }
            }
        }
    }
}

private struct QuotaStrip: View {
    @ObservedObject var monitor:QuotaMonitor
    var body: some View {
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:10) {
                if monitor.windows.isEmpty {
                    Text("官方额度").fontWeight(.semibold)
                }
                ForEach(Array(monitor.windows.enumerated()),id:\.offset) { _,window in
                    row(window)
                }
            }
            Spacer(minLength:0)
            VStack(alignment:.trailing,spacing:3) {
                if !monitor.message.isEmpty { Text(monitor.message) }
                if let date = monitor.timestamp {
                    Text(date.formatted(date:.numeric,time:.shortened)+" 更新")
                }
            }.font(.caption).foregroundStyle(MeterStyle.muted)
            if monitor.busy { ProgressView().controlSize(.small).frame(width:28) }
            else {
                Button { monitor.refresh() } label: {
                    Image(systemName:"arrow.clockwise").font(.system(size:13,weight:.medium))
                        .foregroundStyle(MeterStyle.action).frame(width:28,height:28)
                        .background(MeterStyle.action.opacity(0.09),in:Circle())
                }.buttonStyle(.plain).help("刷新所选账号的官方额度").accessibilityLabel("刷新官方额度")
            }
        }.lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal,16).padding(.vertical,12).meterCard()
    }

    private func row(_ window:QuotaWindow) -> some View {
        let expired = (window.reset ?? .distantFuture) <= Date()
        let color = expired ? MeterStyle.muted : (window.remaining <= 10 ? Color.orange : MeterStyle.action)
        return HStack(spacing:12) {
            ZStack {
                Circle().stroke(color.opacity(0.14),lineWidth:4)
                Circle().trim(from:0,to:window.remaining/100)
                    .stroke(color,style:StrokeStyle(lineWidth:4,lineCap:.round)).rotationEffect(.degrees(-90))
                Image(systemName:"bolt.fill").font(.system(size:15)).foregroundStyle(color)
            }.frame(width:34,height:34).padding(2).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text(window.label+"额度"+(expired ? " · 上期剩余" : "剩余")).fontWeight(.medium)
                    Text(window.remaining.formatted(.number.precision(.fractionLength(0...1)))+"%")
                        .font(.system(size:17,weight:.semibold)).monospacedDigit().foregroundStyle(color)
                }
                if let date = window.reset {
                    Text(expired ? "已过重置时间" : date.formatted(.dateTime.month().day().hour().minute())+" 重置")
                        .font(.system(size:12)).foregroundStyle(MeterStyle.muted).help(date.formatted(date:.complete,time:.complete))
                } else { Text("重置时间未知").font(.caption).foregroundStyle(MeterStyle.muted) }
            }
        }.help("官方额度")
    }
}

private struct AnalysisPanel: View {
    let report:QuotaAnalysis
    @ObservedObject var monitor:QuotaMonitor
    let selected:Bool

    private func percent(_ value:Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))+"%"
    }

    var body: some View {
        ScrollView {
            if selected {
                VStack(alignment:.leading,spacing:14) {
                    TimelineView(.periodic(from:.now,by:60)) { context in
                        VStack(alignment:.leading,spacing:14) {
                            devices(now:context.date)
                            Divider()
                            prediction(now:context.date)
                        }
                    }
                    Divider()
                    trend
                    Divider()
                    validation
                }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
            } else {
                Text("请选择一个账号查看额度分析").foregroundStyle(MeterStyle.muted).padding(.top,58)
            }
        }.frame(maxWidth:.infinity,minHeight:168,idealHeight:230,maxHeight:.infinity).meterCard()
    }

    @ViewBuilder private func devices(now:Date) -> some View {
        if let d = report.devices, d.latest.reset > now.timeIntervalSince1970 {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text("本周消耗归属").fontWeight(.semibold)
                    Spacer()
                    Text(d.latest.date.formatted(.dateTime.month().day().hour().minute())+" 记录")
                        .foregroundStyle(MeterStyle.muted).font(.caption)
                }
                HStack(spacing:0) {
                    stat("账号已用",percent(d.latest.used),MeterStyle.ink)
                    stat("本机估算",d.local > 0 ? percent(d.local) : "—",MeterStyle.action)
                    stat("疑似外部",d.external > 0 ? percent(d.external) : "未检出",.orange)
                    stat("未归属",percent(d.unresolved),MeterStyle.muted)
                }
                GeometryReader { proxy in
                    HStack(spacing:0) {
                        MeterStyle.action.frame(width:proxy.size.width*d.local/100)
                        Color.orange.frame(width:proxy.size.width*d.external/100)
                        MeterStyle.muted.opacity(0.55).frame(width:proxy.size.width*d.unresolved/100)
                        Spacer(minLength:0)
                    }
                }.frame(height:6).background(MeterStyle.muted.opacity(0.12)).clipShape(Capsule())
                Text(d.cost > 0 ? String(format:"本机已估算成本 $%.3f",d.cost) : "本机成本暂缺，等待可用样本")
                    .monospacedDigit().fontWeight(.medium)
                Text("仅将本机空闲且延迟复核后仍存在的增量列为疑似外部。并发、记录缺失和无法判断的差额留在未归属，不计入本机成本。")
                    .font(.caption).foregroundStyle(MeterStyle.muted).fixedSize(horizontal:false,vertical:true)
            }
        } else {
            Text("等待本周官方额度记录").foregroundStyle(MeterStyle.muted)
        }
    }

    private func stat(_ label:String,_ value:String,_ tint:Color) -> some View {
        VStack(spacing:4) {
            Text(label).font(.caption).foregroundStyle(MeterStyle.muted)
            Text(value).font(.system(size:16,weight:.semibold)).foregroundStyle(tint).monospacedDigit()
        }.lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth:.infinity)
    }

    private func prediction(now:Date) -> some View {
        let week = monitor.windows.first { $0.windowDurationMins == 10080 }
        let forecast = report.forecast(week:week,stamp:monitor.timestamp,now:now)
        let yesterday = report.days.last?.used
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("重置前用量预测").fontWeight(.semibold)
                Spacer()
                Text("昨日消耗 "+(yesterday.map(percent) ?? "暂无数据"))
                    .font(.caption).foregroundStyle(MeterStyle.muted)
            }
            if let f = forecast {
                HStack {
                    Image(systemName:f.willRunOut ? "exclamationmark.circle" : "checkmark.circle")
                    Text(f.willRunOut ? "预计提前用尽，可考虑切换账号" : "预计可用到重置")
                    Spacer()
                    Text("预计剩余 "+percent(f.remaining)).monospacedDigit()
                }.foregroundStyle(f.willRunOut ? Color.orange : MeterStyle.action)
                let hours = Int(ceil(f.daysLeft*24))
                Text("按有效日均值推算，预计还能用约 \(hours/24) 天 \(hours%24) 小时")
                    .font(.caption).foregroundStyle(MeterStyle.muted)
            } else {
                Text(report.average == nil ? "数据积累中，至少需要 3 天有效记录" :
                     report.average == 0 ? "近期未观察到额度下降，暂不预测" : "等待更新官方周额度")
                    .foregroundStyle(MeterStyle.muted)
            }
        }
    }

    private var trend:some View {
        let values = report.days.compactMap(\.used)
        let peak = max(1,values.max() ?? 0)
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("近 7 天周额度消耗").fontWeight(.semibold)
                Spacer()
                Text("日均 "+(report.average.map(percent) ?? "—")+" · 有效 \(values.count) 天")
                    .font(.caption).foregroundStyle(MeterStyle.muted)
            }
            HStack(alignment:.bottom,spacing:6) {
                ForEach(report.days,id:\.date) { day in
                    VStack(spacing:4) {
                        Text(day.used.map(percent) ?? "—").monospacedDigit()
                        Capsule().fill(MeterStyle.action.opacity(day.used == nil ? 0.1 : 0.8))
                            .frame(width:18,height:max(2,40*(day.used ?? 0)/peak))
                        Text(day.date.formatted(.dateTime.month(.twoDigits).day())).foregroundStyle(MeterStyle.muted)
                    }.frame(maxWidth:.infinity)
                }
            }.font(.caption).lineLimit(1).minimumScaleFactor(0.7)
            Text("按每天首次到最高读数计算，可能漏掉未记录的消耗。跨重置或记录不足的日期不计入均值。")
                .font(.caption).foregroundStyle(MeterStyle.muted).fixedSize(horizontal:false,vertical:true)
        }
    }

    private var validation:some View {
        VStack(alignment:.leading,spacing:9) {
            Text("模型校准可信度").fontWeight(.semibold)
            if report.results.isEmpty { Text("正在积累连续用量记录").foregroundStyle(MeterStyle.muted) }
            ForEach(report.results,id:\.model) { row in
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text(row.model).lineLimit(1)
                        Spacer()
                        Text(row.confidence).foregroundStyle(row.confidence == "低" ? Color.orange : MeterStyle.action)
                    }
                    Text("\(row.intervals) 段记录 · 回测 \(row.tests) 次" +
                         (row.error.map { String(format:" · 平均绝对误差 %.2f 个百分点",$0) } ?? ""))
                        .font(.caption).foregroundStyle(MeterStyle.muted)
                }
            }
            Text("每次用之前的记录预测下一段，与官方变化比较。并发任务、其他设备和额度更新延迟会影响精度。")
                .font(.caption).foregroundStyle(MeterStyle.muted).fixedSize(horizontal:false,vertical:true)
        }
    }
}
