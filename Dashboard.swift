import SwiftUI

struct Dashboard: View {
    @ObservedObject var store: Store
    @ObservedObject var monitor: PriceMonitor
    private var s: Summary { store.data }
    private var tab: Int { store.tab }
    private let labels = ["会话","项目","模型","价格"]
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
        VStack(alignment:.leading,spacing:15) {
            controls
            if !store.ready { ProgressView("正在读取本机会话…") }
            if s.archiveErrors > 0 { Text("存档异常，部分历史可能缺失或尚未保存").foregroundStyle(.orange) }
            if s.errors > 0 { Text("有 \(s.errors) 处日志读取异常，统计可能不完整").foregroundStyle(.orange) }
            if let turn = s.latest {
                SessionSummary(current:s.turns[turn] ?? Usage(),
                               cumulative:s.sessions[turn.session] ?? Usage(),plan:store.plan)
            }
            HStack(spacing:0) {
                metric("今日",s.today)
                Divider().frame(height:46)
                metric("本月",s.month)
                Divider().frame(height:46)
                metric("全部",s.all)
            }.padding(.vertical,13).background(.background,in:RoundedRectangle(cornerRadius:15))
                .overlay(RoundedRectangle(cornerRadius:15).stroke(.primary.opacity(0.07)))
            tabs
            if tab == 3 { PricePanel(monitor:monitor) }
            else { records }
            HStack(spacing:5) {
                Image(systemName:"info.circle")
                Text(store.plan ? "套餐等价估算" : "API 原价估算")
                Text("· 含子代理")
                Spacer()
                if s.all.unknown > 0 { Text("* 未计价 "+s.all.unknown.formatted()+" tokens") }
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                .help(explanation)
        }.padding(.horizontal,20).padding(.vertical,16)
    }

    private var explanation:String {
        var text = "含子代理。速度未知的 "+s.all.assumed.formatted()+" tokens 按 Standard 估算。星号表示费用未覆盖全部用量。"
        if store.plan {
            let tokens = s.latest.flatMap { s.sessions[$0.session]?.eligibleTokens } ?? 0
            text += "\n符合条件的 6.3 Astra 标准用量按约 ⅓ 折算，其余保留原价。当前会话折算 "+tokens.formatted()+" tokens，非实际扣费。"
        }
        return text
    }

    private var controls: some View {
        HStack(spacing:10) {
            Image(systemName:"person.crop.circle.fill").font(.title2).foregroundStyle(.indigo)
            Picker("统计账号",selection:Binding(get:{ s.scope },set:{ store.selectAccount?($0) })) {
                Text("当前 · "+s.accountLabel(s.signedIn)).tag(Account.current)
                Divider()
                ForEach(s.accounts,id:\.self) { Text(s.accountLabel($0)).tag($0) }
                Divider()
                Text("全部账号").tag(Account.all)
            }.labelsHidden().pickerStyle(.menu).disabled(!store.ready).help("统计账号")
            Spacer(minLength:0)
            Picker("费用口径",selection:$store.plan) {
                Text("API 原价").tag(false)
                Text("套餐等价").tag(true)
            }.labelsHidden().pickerStyle(.segmented).fixedSize().help(explanation)
            Menu {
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
                Image(systemName:"ellipsis.circle").font(.title3)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("更多操作").accessibilityLabel("更多操作")
        }
    }

    private func metric(_ label:String,_ usage:Usage) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).foregroundStyle(.secondary)
            Text(usage.money(plan:store.plan)).font(.system(size:19,weight:.semibold,design:.rounded))
            Text(usage.count+" tokens").font(.caption).foregroundStyle(.secondary)
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,14)
    }

    private var tabs: some View {
        HStack(spacing:17) {
            ForEach(labels.indices,id:\.self) { i in
                Button {
                    store.tab = i
                } label: {
                    Text(labels[i]).font(.system(size:13,weight:.semibold))
                        .foregroundStyle(tab == i ? Color.indigo : Color.secondary)
                        .padding(.vertical,7)
                        .overlay(alignment:.bottom) {
                            if tab == i { Capsule().fill(Color.indigo).frame(height:2) }
                        }
                        .overlay(alignment:.topTrailing) {
                            if i == 3 && monitor.book.unread {
                                Circle().fill(.orange).frame(width:6,height:6).offset(x:6,y:3)
                            }
                        }
                }.buttonStyle(.plain)
            }
            Spacer(minLength:4)
            if tab != 3 {
                HStack(spacing:6) {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索"+labels[tab],text:$store.query).textFieldStyle(.plain)
                    if !store.query.isEmpty {
                        Button { store.query = "" } label: { Image(systemName:"xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal,9).frame(width:160,height:27)
                    .background(.primary.opacity(0.055),in:Capsule())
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
                            .foregroundStyle(.indigo).frame(width:30,height:30)
                            .background(.indigo.opacity(0.08),in:RoundedRectangle(cornerRadius:9))
                        VStack(alignment:.leading,spacing:4) {
                            Text(name(key)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            Text(usage.count+" tokens · 输入 "+Usage.compact(usage.input)+" · 输出 "+Usage.compact(usage.output))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        Spacer(minLength:0)
                        Text(usage.money(plan:store.plan)).monospacedDigit().fontWeight(.semibold).fixedSize()
                    }.padding(.horizontal,12).padding(.vertical,10)
                        .contentShape(Rectangle()).help(name(key)+" · "+String(key.suffix(6))+"\n"+usage.detail)
                    Divider().padding(.leading,52)
                }
            }
        }.id(tab).frame(minHeight:168,idealHeight:168,maxHeight:.infinity).background(.background,in:RoundedRectangle(cornerRadius:14))
            .clipShape(RoundedRectangle(cornerRadius:14))
    }
}

private struct SessionSummary: View {
    let current:Usage
    let cumulative:Usage
    let plan:Bool

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:18) {
                metric("会话累计",cumulative)
                Rectangle().fill(.white.opacity(0.28)).frame(width:1,height:53)
                metric("本轮",current)
            }
            HStack(spacing:8) {
                Text("本轮输入 "+current.uncachedInput.formatted())
                Spacer()
                Text("缓存 "+current.cacheTokens.formatted())
                Spacer()
                Text("输出 "+current.output.formatted())
            }.font(.caption).foregroundStyle(.white.opacity(0.92)).lineLimit(1).minimumScaleFactor(0.75)
        }.padding(17).foregroundStyle(.white)
            .background(LinearGradient(colors:[Color(red:0.17,green:0.31,blue:0.78),Color(red:0.36,green:0.25,blue:0.77)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:17))
    }

    private func metric(_ label:String,_ usage:Usage) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label).font(.caption).opacity(0.88)
            Text(usage.money(plan:plan)).font(.system(size:26,weight:.semibold,design:.rounded))
            Text(usage.count+" tokens").font(.callout).opacity(0.9)
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth:.infinity,alignment:.leading)
    }
}
