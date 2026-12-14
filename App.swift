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
private let notificationShape = RoundedRectangle(cornerRadius:20,style:.continuous)

extension View {
    func notificationSurface() -> some View { modifier(NotificationSurface()) }
}

private struct NotificationSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content:Content) -> some View {
        let fill = scheme == .dark ? Color.black.opacity(0.58) : Color.white.opacity(0.84)
        if #available(macOS 26.0, *) {
            content.background(fill,in:notificationShape)
                .glassEffect(.regular,in:notificationShape)
                .overlay(notificationShape.strokeBorder(.primary.opacity(0.10),lineWidth:0.5).allowsHitTesting(false))
        } else {
            content.background(fill,in:notificationShape)
                .background(.ultraThinMaterial,in:notificationShape)
                .overlay(notificationShape.strokeBorder(.primary.opacity(0.16),lineWidth:0.5).allowsHitTesting(false))
        }
    }
}

// Keep the soft shadow outside the interactive window so it never blocks clicks.
private struct BannerShadow: View {
    var body: some View {
        notificationShape.fill(.black)
            .shadow(color:.black.opacity(0.09),radius:15,y:5)
            .overlay(notificationShape.fill(.black).blendMode(.destinationOut))
            .compositingGroup()
            .padding(40)
    }
}

struct Receipt: View {
    let current: Usage, cumulative: Usage
    let plan: Bool
    init(s: Summary, turn: Turn, plan:Bool) {
        self.plan = plan
        current = s.turns[turn] ?? Usage()
        cumulative = s.sessions[turn.session] ?? Usage()
    }
    var body: some View {
        VStack(spacing:7) {
            tableRow("",nil).font(.system(size:11)).foregroundStyle(.secondary)
            Divider()
            tableRow("本轮",current)
            tableRow("会话累计",cumulative)
        }
        .font(.system(size:12)).monospacedDigit()
        .padding(.horizontal,14).padding(.vertical,11)
        .notificationSurface()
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
        self.button = button
        self.receipt = receipt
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
    func showBanner(top:CGFloat = 0, left:CGFloat = 0) {
        hasShadow = false
        let bounds = NSRect(x:frame.minX+left,y:frame.minY,
                            width:frame.width-left,height:frame.height-top)
        let shadow = NSPanel(contentRect:bounds.insetBy(dx:-40,dy:-40),
                             styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        shadow.isOpaque = false
        shadow.backgroundColor = .clear
        shadow.hasShadow = false
        shadow.ignoresMouseEvents = true
        shadow.hidesOnDeactivate = false
        shadow.level = level
        shadow.collectionBehavior = collectionBehavior
        shadow.setAccessibilityElement(false)
        let host = NSHostingView(rootView:BannerShadow().accessibilityHidden(true))
        host.sizingOptions = []
        shadow.contentView = host
        addChildWindow(shadow,ordered:.below)
        orderFrontRegardless()
    }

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

// Keep the native title bar outside the scrollable content, even on short displays.
final class DashboardPanel: NSWindow {
    init(store:Store, monitor:PriceMonitor) {
        super.init(contentRect:NSRect(x:0,y:0,width:532,height:640),
                   styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        title = "Codex 用量"
        isReleasedWhenClosed = false
        isMovable = true
        hidesOnDeactivate = false
        level = .statusBar
        collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
        let host = NSHostingView(rootView:ViewThatFits(in:.vertical) {
            Dashboard(store:store,monitor:monitor)
            ScrollView {
                Dashboard(store:store,monitor:monitor).fixedSize(horizontal:false,vertical:true)
            }
        })
        host.sizingOptions = []
        contentView = host
        contentMinSize = NSSize(width:490,height:300)
    }

    static func placement(area:NSRect, anchor:CGFloat, size:NSSize) -> NSRect {
        let safe = area.insetBy(dx:8,dy:8)
        let width = min(safe.width,size.width)
        let height = min(safe.height,size.height)
        let x = min(max(anchor-width/2,safe.minX),safe.maxX-width)
        return NSRect(x:x,y:safe.maxY-height,width:width,height:height)
    }

    func present(from button:NSStatusBarButton) {
        if isMiniaturized {
            NSApp.activate(ignoringOtherApps:true)
            deminiaturize(nil)
            makeKeyAndOrderFront(nil)
            return
        }
        guard let origin = button.window, let screen = origin.screen ?? NSScreen.main else { return }
        let anchor = origin.convertToScreen(button.convert(button.bounds,to:nil)).midX
        let rect = Self.placement(area:screen.visibleFrame,anchor:anchor,size:frame.size)
        setFrame(rect,display:true)
        NSApp.activate(ignoringOtherApps:true)
        makeKeyAndOrderFront(nil)
    }

    override func cancelOperation(_ sender:Any?) { orderOut(nil) }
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
    var dashboard: DashboardPanel!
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
        if dashboard.isVisible && !dashboard.isMiniaturized { dashboard.makeKeyAndOrderFront(nil) } else { toggle() }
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
        window.showBanner()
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
        dashboard = DashboardPanel(store:store,monitor:monitor)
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
                    guard let shadow = window.childWindows?.first else { preconditionFailure() }
                    precondition(!window.hasShadow && shadow.isVisible && shadow.ignoresMouseEvents)
                    let offset = shadow.frame.minX-window.frame.minX
                    let start = window.frame.origin
                    for type:NSEvent.EventType in [.leftMouseDown,.leftMouseDragged,.leftMouseUp] {
                        let point = NSPoint(x:type == .leftMouseDragged ? 115 : 140,y:window.frame.height/2)
                        window.sendEvent(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,
                            windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
                    }
                    precondition(abs(window.frame.minX-start.x+25) < 1)
                    precondition(abs(shadow.frame.minX-window.frame.minX-offset) < 1)
                }
                print("dragged both panels",notice.isVisible)
                let priceShadow = notice.childWindows?.first
                priceDetails?.performClick(nil)
                precondition(priceShadow?.isVisible == false)
                precondition(!notice.isVisible && store.tab == 3)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.6) { [self] in
                    let window = dashboard!
                    let area = window.screen!.visibleFrame
                    print("prices",window.isVisible,"rates",monitor.book.versions.last?.rates.count ?? 0)
                    print("dashboard",window.frame,"visible area",area)
                    precondition(window.isVisible && window.isMovable && window.styleMask.contains(.titled))
                    precondition(area.contains(window.frame))
                    let small = NSRect(x:-1440,y:100,width:1440,height:590)
                    for edge in [small.minX,small.maxX] {
                        let rect = DashboardPanel.placement(area:small,anchor:edge,size:window.frame.size)
                        precondition(small.contains(rect) && rect.maxY == small.maxY-8)
                    }
                    let before = window.frame
                    window.setFrameOrigin(NSPoint(x:before.minX,y:before.minY-5))
                    store.tab = 0
                    store.query = "显示测试"
                    precondition(window.frame.origin.y == before.minY-5)
                    toggle()
                    precondition(!window.isVisible)
                    toggle()
                    precondition(window.isVisible && area.contains(window.frame))
                    let yellow = window.standardWindowButton(.miniaturizeButton)!
                    print("minimize enabled",yellow.isEnabled)
                    precondition(yellow.isEnabled)
                    yellow.performClick(nil)
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.8) { [self] in
                        print("miniaturized",window.isMiniaturized)
                        precondition(window.isMiniaturized)
                        toggle()
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.8) {
                            precondition(!window.isMiniaturized && window.isVisible)
                            print("restored",window.isVisible)
                            window.performClose(nil)
                        }
                    }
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
        if dashboard.isVisible && !dashboard.isMiniaturized { dashboard.orderOut(nil) }
        else if let button = item.button { dashboard.present(from:button) }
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
        window.contentView = view
        // Track the entire panel so the pointer can reach the overlapping corner.
        view.addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],
                                            owner:button,userInfo:nil))
        window.acceptsMouseMovedEvents = true
        window.showBanner(top:6,left:7)
        button.isHidden = !view.bounds.contains(view.convert(window.mouseLocationOutsideOfEventStream,from:nil))
        panel = window
    }

    @objc func dismissReceipt() {
        panel?.orderOut(nil)
        panel = nil
    }
}
