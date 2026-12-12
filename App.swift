import AppKit
import SwiftUI

extension Usage {
    var count: String { total.formatted() }
    func money(plan: Bool) -> String {
        if unknown > 0 && unknown == total { return "未计价" }
        return String(format:"$%.3f",plan ? equivalentUSD : usd) + (unknown > 0 ? "*" : "")
    }
    var detail: String {
        "输入 \(input.formatted())（含缓存命中 \(cached.formatted())） · 输出 \(output.formatted())"
    }
}
final class Store: ObservableObject {
    @Published var data = Summary()
    @Published var ready = false
    var selectAccount: ((String) -> Void)?
    var onModeChange: (() -> Void)?
    @Published var plan = UserDefaults.standard.bool(forKey:"planEstimate") {
        didSet {
            if !CommandLine.arguments.contains("--smoke-test") {
                UserDefaults.standard.set(plan,forKey:"planEstimate")
            }
            onModeChange?()
        }
    }
    @Published var tab = 0
    @Published var query = ""
    @Published var notices = UserDefaults.standard.object(forKey:"alerts") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notices,forKey:"alerts") }
    }
}
struct Receipt: View {
    let title: String, current: Usage, cumulative: Usage
    let plan: Bool
    init(s: Summary, turn: Turn, plan:Bool) {
        self.plan = plan
        title = s.titles[turn.session] ?? "Codex"
        current = s.turns[turn] ?? Usage()
        cumulative = s.sessions[turn.session] ?? Usage()
    }
    var floating = false
    var body: some View {
        if floating {
            VStack(spacing:7) {
                tableRow("",nil).font(.system(size:11)).foregroundStyle(.secondary)
                Divider()
                tableRow("本轮",current)
                tableRow("会话累计",cumulative)
            }
            .font(.system(size:12)).monospacedDigit()
            .padding(.horizontal,14).padding(.vertical,11)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:15))
        } else {
            VStack(alignment:.leading,spacing:9) {
                Label(title,systemImage:"checkmark.circle.fill")
                    .font(.headline).foregroundStyle(.teal).lineLimit(1)
                row("本轮",current)
                row("会话累计",cumulative)
                Text(current.detail).font(.caption).foregroundStyle(.secondary)
            }.padding(14).background(.regularMaterial,in:RoundedRectangle(cornerRadius:15))
        }
    }
    private func tableRow(_ label:String, _ usage:Usage?) -> some View {
        HStack(spacing:8) {
            Text(label).frame(width:50,alignment:.leading)
            Text(usage?.compactInput ?? "输入")
                .frame(width:95,alignment:.trailing)
                .help(usage.map { "普通输入 \($0.uncachedInput.formatted()) + 缓存 \($0.cacheTokens.formatted())" } ?? "普通输入 + 缓存")
            Text(usage.map { Usage.compact($0.output) } ?? "输出")
                .frame(width:44,alignment:.trailing)
                .help(usage?.output.formatted() ?? "输出")
            Text(usage.map { Usage.compact($0.total) } ?? "总计").fontWeight(.semibold)
                .frame(width:47,alignment:.trailing)
                .help(usage?.count ?? "总计")
            Text(usage?.money(plan:plan) ?? (plan ? "套餐≈" : "API"))
                .fontWeight(.medium).frame(maxWidth:.infinity,alignment:.trailing)
        }.lineLimit(1).minimumScaleFactor(0.72)
    }
    func row(_ name:String,_ u:Usage) -> some View {
        HStack {
            Text(name).frame(width:60,alignment:.leading)
            Spacer()
            Text(u.count+" tokens")
            Spacer()
            Text(u.money(plan:plan)).bold()
        }.font(.system(size:12)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
    }
}
struct Dashboard: View {
    @ObservedObject var store: Store
    @ObservedObject var monitor: PriceMonitor
    var tab: Int { store.tab }
    var query: String { store.query }
    var s: Summary { store.data }
    var rows:[String:Usage] { tab == 0 ? s.sessions : (tab == 1 ? s.projects : s.models) }
    func name(_ key:String) -> String {
        if tab == 0 { return (s.titles[key] ?? "会话")+" · "+key.suffix(6) }
        return key
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("Codex 用量",systemImage:"chart.bar.fill").font(.title2.bold())
                Spacer()
                Toggle("结束提示",isOn:$store.notices).toggleStyle(.switch).controlSize(.small)
            }
            Picker("统计账号",selection:Binding(get:{ s.scope },set:{ store.selectAccount?($0) })) {
                Text("当前 · "+s.accountLabel(s.signedIn)).tag(Account.current)
                Divider()
                ForEach(s.accounts,id:\.self) { account in
                    Text(s.accountLabel(account)).tag(account)
                }
                Divider()
                Text("全部账号").tag(Account.all)
            }.pickerStyle(.menu).disabled(!store.ready)
            if s.archiveErrors > 0 {
                Text("用量存档异常，部分历史可能缺失或尚未保存").foregroundStyle(.orange)
            }
            Picker("费用口径",selection:$store.plan) {
                Text("API 原价").tag(false)
                Text("套餐等价 ≈").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if store.plan {
                Text("仅符合条件的 6.3 Astra 标准用量按约 ⅓ 折算，其余保留原价。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("当前会话折算 \(s.latest.flatMap { s.sessions[$0.session]?.eligibleTokens }.map { $0.formatted() } ?? "0") tokens · 非实际扣费")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !store.ready { ProgressView("正在读取本机会话…") }
            if s.errors > 0 { Text("有 \(s.errors) 处日志读取异常，统计可能不完整").foregroundStyle(.orange) }
            if let t = s.latest { Receipt(s:s,turn:t,plan:store.plan) }
            HStack(spacing:8) {
                card("今日",s.today)
                card("本月",s.month)
                card("全部",s.all)
            }
            Picker("",selection:$store.tab) {
                Text("会话").tag(0)
                Text("项目").tag(1)
                Text("模型").tag(2)
                Text(monitor.book.unread ? "价格 •" : "价格").tag(3)
            }.pickerStyle(.segmented).labelsHidden()
            if tab == 3 {
                PricePanel(monitor:monitor)
            } else {
                TextField("搜索全部记录",text:$store.query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(rows.keys.filter { query.isEmpty || name($0).localizedCaseInsensitiveContains(query) }
                            .sorted { rows[$0]!.total > rows[$1]!.total },id:\.self) { key in
                            if let u = rows[key] {
                                VStack(alignment:.leading,spacing:5) {
                                    HStack {
                                        Text(name(key)).lineLimit(1).truncationMode(.middle).help(key)
                                        Spacer()
                                        Text(u.money(plan:store.plan)).bold().fixedSize()
                                    }
                                    Text(u.count+" tokens · "+u.detail).font(.caption).foregroundStyle(.secondary)
                                }.padding(.vertical,8)
                                Divider()
                            }
                        }
                    }
                }.frame(height:205)
            }
            Text("含子代理 · 速度未知按 Standard 估算 "+s.all.assumed.formatted()+" tokens")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if s.all.unknown > 0 { Text("* 未计价 \(s.all.unknown.formatted()) tokens").font(.caption).foregroundStyle(.orange) }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }
        }.padding(16).frame(width:465)
    }
    func card(_ label:String,_ u:Usage) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).foregroundStyle(.secondary)
            Text(u.money(plan:store.plan)).font(.title3.bold()).monospacedDigit()
            Text(u.count+" tokens").font(.caption).foregroundStyle(.secondary)
        }.lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth:.infinity,alignment:.leading)
            .padding(9).background(.teal.opacity(0.09),in:RoundedRectangle(cornerRadius:10))
    }
}

final class NotificationCloseButton: NSButton {
    override var intrinsicContentSize: NSSize { NSSize(width:21,height:21) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { isHidden = false }
    override func mouseExited(with event: NSEvent) { isHidden = true }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn:bounds.insetBy(dx:0.5,dy:0.5))
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        NSColor(white:dark ? 0.26 : 0.92,alpha:0.98).setFill()
        circle.fill()
        if isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            circle.fill()
        }
        NSColor.labelColor.withAlphaComponent(0.18).setStroke()
        circle.lineWidth = 0.5
        circle.stroke()
        let cross = NSBezierPath()
        cross.lineWidth = 1.3
        cross.lineCapStyle = .round
        for direction: CGFloat in [-1,1] {
            cross.move(to:NSPoint(x:bounds.midX-3.1,y:bounds.midY-3.1*direction))
            cross.line(to:NSPoint(x:bounds.midX+3.1,y:bounds.midY+3.1*direction))
        }
        NSColor.labelColor.withAlphaComponent(0.55).setStroke()
        cross.stroke()
    }
}

struct DismissButton: NSViewRepresentable {
    let button: NotificationCloseButton
    func makeNSView(context: Context) -> NSButton { button }
    func updateNSView(_ view: NSButton, context: Context) {}
}

struct FloatingReceipt: View {
    let receipt: Receipt
    init(receipt: Receipt, button: NotificationCloseButton) {
        var content = receipt
        content.floating = true
        self.button = button
        self.receipt = content
    }
    let button: NotificationCloseButton
    var body: some View {
        receipt.frame(width:373)
            .padding(.top,6).padding(.leading,7)
            .overlay(alignment:.topLeading) {
                DismissButton(button:button).frame(width:21,height:21)
            }
    }
}

// SwiftUI text and tooltip views can intercept background window dragging.
final class FloatingPanel: NSPanel {
    private var anchor: NSPoint?
    override func sendEvent(_ event:NSEvent) {
        switch event.type {
        case .leftMouseDown:
            anchor = nil
            var hit = contentView?.hitTest(event.locationInWindow)
            while let view = hit {
                if view is NSControl { super.sendEvent(event); return }
                hit = view.superview
            }
            anchor = event.locationInWindow
            return
        case .leftMouseDragged:
            if let anchor {
                let cursor = convertPoint(toScreen:event.locationInWindow)
                setFrameOrigin(NSPoint(x:cursor.x-anchor.x,y:cursor.y-anchor.y))
                return
            }
        case .leftMouseUp:
            if anchor != nil { anchor = nil; return }
        default: break
        }
        super.sendEvent(event)
    }
}

@main
final class App: NSObject, NSApplicationDelegate {
    static let delegate = App()
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
    let store = Store()
    let pop = NSPopover()
    let queue = DispatchQueue(label:"local.codex.meter",qos:.utility)
    var item: NSStatusItem!
    var panel: NSPanel?
    var notice: NSPanel?
    weak var priceDetails: NSButton?
    @objc func closeNotice() {
        notice?.orderOut(nil)
        notice = nil
    }
    @objc func openPrices() {
        closeNotice()
        store.tab = 3
        if !pop.isShown { toggle() }
    }
    func showNotice(_ changes:[String]) {
        guard let screen = panel?.screen ?? NSScreen.main else { return }
        let close = NSButton(title:"关闭",target:self,action:#selector(closeNotice))
        let details = NSButton(title:"查看价格",target:self,action:#selector(openPrices))
        priceDetails = details
        let view = NSHostingView(rootView:PriceNotice(changes:changes,close:close,details:details))
        let size = view.fittingSize
        let area = screen.visibleFrame
        var rect = NSRect(x:area.maxX-size.width-16,y:area.maxY-size.height-126,width:size.width,height:size.height)
        if let panel, panel.frame.intersects(rect) {
            rect.origin.y = panel.frame.minY-size.height-10
        }
        if let old = notice { rect.origin = old.frame.origin }
        closeNotice()
        let window = FloatingPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.level = .statusBar
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        window.contentView = view
        window.orderFrontRegardless()
        notice = window
    }
    weak var dismissButton: NotificationCloseButton?
    var timer: DispatchSourceTimer!
    var monitor: PriceMonitor!
    func refreshTitle() {
        item.button?.title = (store.plan ? " ≈" : " ")+store.data.today.money(plan:store.plan)+(monitor.book.unread ? " •" : "")
        let s = store.data
        let label = s.scope == Account.all ? "全部账号" : s.accountLabel(s.scope == Account.current ? s.signedIn : s.scope)
        item.button?.toolTip = label+" · 今日 "+s.today.count+" tokens"+(monitor.book.unread ? " · 有价格更新" : "")
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        guard let url = Bundle.main.url(forResource:"prices",withExtension:"json"),
              let prices = try? JSONDecoder().decode(Prices.self,from:Data(contentsOf:url))
        else { NSApp.terminate(nil); return }
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Codex Token Meter")
        monitor = PriceMonitor(seed:prices,directory:directory)
        let meter = Meter(home:home,prices:prices,tierCache:directory.appendingPathComponent("turn-speeds.json"),
                          archiveDirectory:directory.appendingPathComponent("usage-v1"))
        store.selectAccount = { [weak self] key in
            self?.queue.async { meter.selectAccount(key) }
        }
        meter.apply(monitor.book.versions)
        monitor.onNotice = { [weak self] changes in self?.showNotice(changes) }
        monitor.onUpdate = { [weak self] book, changed in
            self?.refreshTitle()
            if changed { self?.queue.async { meter.apply(book.versions) } }
        }
        item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName:"chart.bar.fill",accessibilityDescription:"Codex 用量")
        item.button?.imagePosition = .imageLeading
        item.button?.title = " …"
        item.button?.target = self
        item.button?.action = #selector(toggle)
        store.onModeChange = { [weak self] in
            guard let self else { return }
            self.refreshTitle()
            self.renderReceipt(self.store.data,allowOpen:false)
        }
        pop.behavior = .transient
        pop.contentViewController = NSHostingController(rootView:Dashboard(store:store,monitor:monitor))
        timer = DispatchSource.makeTimerSource(queue:queue)
        timer.schedule(deadline:.now(),repeating:.milliseconds(500),leeway:.milliseconds(70))
        timer.setEventHandler { [self] in
            guard let s = autoreleasepool(invoking: { meter.poll() }) else { return }
            DispatchQueue.main.async { [self] in
                if let start = s.conversationStarted { monitor.conversationStarted(at:start) }
                update(s)
            }
        }
        if CommandLine.arguments.contains("--smoke-test") {
            let t = Turn(session:"demo",id:"1")
            var s = Summary()
            s.signedIn = Account.key("demo")
            s.accounts = [s.signedIn,Account.key("second")]
            s.plans[s.signedIn] = "Pro"
            s.turns[t] = Usage(input:32000,cached:25000,output:2000,usd:0.146)
            s.sessions[t.session] = s.turns[t]
            s.titles[t.session] = "Codex 用量 · 显示测试"
            s.latest = t
            s.alerts = [t]
            update(s, testing:true)
            let first = panel
            store.plan = true
            let floating = panel?.contentView as? NSHostingView<FloatingReceipt>
            precondition(floating?.rootView.receipt.plan == true && panel === first)
            store.plan = false
            precondition(floating?.rootView.receipt.plan == false && panel === first)
            monitor.onNotice?(["显示测试 · 模拟调价，未修改实际价格"])
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { [self] in
                guard let notice, let panel else { preconditionFailure() }
                for window in [panel,notice] {
                    let start = window.frame.origin
                    for type:NSEvent.EventType in [.leftMouseDown,.leftMouseDragged,.leftMouseUp] {
                        let point = NSPoint(x:type == .leftMouseDragged ? 115 : 140,y:window.frame.height/2)
                        window.sendEvent(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,
                            windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
                    }
                    precondition(abs(window.frame.minX-start.x+25) < 1)
                }
                print("dragged both panels",notice.isVisible)
                priceDetails?.performClick(nil)
                precondition(!notice.isVisible && store.tab == 3)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.6) { [self] in
                    print("prices",pop.isShown,"rates",monitor.book.versions.last?.rates.count ?? 0)
                    pop.performClose(nil)
                }
            }
            let next = Turn(session:t.session,id:"2")
            s.latest = next
            s.alerts = []
            s.turns[next] = Usage(input:100)
            s.sessions[t.session] = s.sessions[t.session]! + s.turns[next]!
            update(s, testing:true)
            let view = panel?.contentView as? NSHostingView<FloatingReceipt>
            let live = view?.rootView.receipt.current.total == 100
            s.turns[next] = Usage(input:200)
            s.sessions[t.session] = s.turns[t]! + s.turns[next]!
            s.alerts = [next]
            update(s, testing:true)
            DispatchQueue.main.asyncAfter(deadline:.now()+8.5) { [self] in
                let held = panel === first && panel?.isVisible == true && dismissButton?.window === panel
                let synced = view?.rootView.receipt.current.total == 200 && view?.rootView.receipt.cumulative.total == 34200
                if let button = dismissButton, let panel {
                    func hover(_ type:NSEvent.EventType) {
                        let event = NSEvent.enterExitEvent(with:type,location:.zero,modifierFlags:[],timestamp:0,
                            windowNumber:panel.windowNumber,context:nil,eventNumber:1,trackingNumber:1,userData:nil)!
                        if type == .mouseEntered { button.mouseEntered(with:event) }
                        else { button.mouseExited(with:event) }
                    }
                    hover(.mouseExited)
                    precondition(button.isHidden)
                    hover(.mouseEntered)
                    precondition(!button.isHidden)
                    let frame = button.convert(button.bounds,to:nil)
                    print("button",frame,"panel",panel.frame.size)
                    precondition(frame.width == 21 && frame.minX < 7 && panel.frame.height-frame.maxY < 6)
                }
                dismissButton?.performClick(nil)
                print("held",held,"live",live,"synced",synced,"closed",panel == nil)
                precondition(held && live && synced && panel == nil)
                NSApp.terminate(nil)
            }
            return
        }
        timer.resume()
        monitor.start()
    }
    @objc func toggle() {
        if pop.isShown { pop.performClose(nil) }
        else if let b = item.button {
            NSApp.activate(ignoringOtherApps:true)
            pop.show(relativeTo:b.bounds,of:b,preferredEdge:.minY)
        }
    }
    func update(_ s: Summary, testing: Bool = false) {
        if s.signedIn != store.data.signedIn || s.scope != store.data.scope {
            store.query = ""
        }
        store.data = s
        store.ready = true
        refreshTitle()
        renderReceipt(s,allowOpen:(store.notices || testing) && !s.alerts.isEmpty)
    }
    private func renderReceipt(_ s:Summary, allowOpen:Bool) {
        guard let turn = s.latest else {
            dismissReceipt()
            return
        }
        let receipt = Receipt(s:s,turn:turn,plan:store.plan)
        if let view = panel?.contentView as? NSHostingView<FloatingReceipt>, let button = dismissButton {
            view.rootView = FloatingReceipt(receipt:receipt,button:button)
            return
        }
        guard allowOpen, let screen = NSScreen.main else { return }
        let button = NotificationCloseButton(frame:.zero)
        button.isBordered = false
        button.isHidden = true
        button.setAccessibilityLabel("关闭用量浮窗")
        button.target = self
        button.action = #selector(dismissReceipt)
        button.isEnabled = true
        button.toolTip = "关闭"
        dismissButton = button
        let view = NSHostingView(rootView:FloatingReceipt(receipt:receipt,button:button))
        let size = view.fittingSize
        let frame = screen.visibleFrame
        let rect = NSRect(x:frame.maxX-size.width-16,y:frame.maxY-size.height-14,width:size.width,height:size.height)
        let window = FloatingPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.hasShadow = true
        window.contentView = view
        // Track the entire panel so the pointer can reach the overlapping corner.
        view.addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],
                                            owner:button,userInfo:nil))
        window.acceptsMouseMovedEvents = true
        window.orderFrontRegardless()
        button.isHidden = !view.bounds.contains(view.convert(window.mouseLocationOutsideOfEventStream,from:nil))
        panel = window
    }

    @objc func dismissReceipt() {
        panel?.orderOut(nil)
        panel = nil
    }
}
