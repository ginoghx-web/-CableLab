import SwiftUI
import UIKit
import Foundation

func segmentSize(_ size:Int64, _ rounds:Int, _ cap:Int) -> Int64 {
    guard size > 0, rounds > 0, cap > 0 else { return 0 }
    return min(size / Int64(rounds),Int64(cap)*1000000)
}
func fmt(_ v: Double) -> String { String(format: "%.1f",v) }
func median(_ data: [Double]) -> Double {
    let a = data.sorted()
    return a.isEmpty ? 0 : (a[(a.count-1)/2]+a[a.count/2])/2
}
struct Sample: Codable {
    let t, speed: Double
}
struct ResultRow: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    let lane: Int
    let block: Int
    let bytes: Int64
    let offset: Int64
    let elapsed: Double
    let first: Double
    let points: [Sample]
    let repeatRead: Bool
    var speed: Double { Double(bytes)/1e6/elapsed }
    var csv: String {
        [ISO8601DateFormatter().string(from:date),lane == 0 ? "A":"B",String(block),String(offset),String(bytes),String(elapsed),String(speed),String(first),String(repeatRead)].joined(separator:",")
    }
}
func delta(_ a: String,_ b: String) -> String {
    let x = Set(a.components(separatedBy:"\n")), y = Set(b.components(separatedBy:"\n"))
    let added = y.subtracting(x).sorted().map { "+ " + $0 }
    let lost = x.subtracting(y).sorted().map { "− " + $0 }
    return x == y ? "可见字段无变化" : (added+lost).joined(separator:"\n")
}
func temperature() -> String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "正常"
    case .fair: return "温热"
    case .serious: return "过热"
    case .critical: return "严重过热"
    @unknown default: return "未知"
    }
}
final class Lab: ObservableObject {
    let reader = Reader()
    @Published var names = [String]()
    @Published var selection = 0
    @Published var lane = 1
    @Published var block = 8
    @Published var cap = 1000
    @Published var rounds = 1
    @Published var busy = false
    @Published var status = "解锁手机，用待测线直连 iPad 机身接口"
    @Published var elapsed = 0.0
    @Published var bytes: Int64 = 0
    @Published var goal: Int64 = 0
    @Published var first = 0.0
    @Published var samples = [Sample]()
    @Published var position = 0
    @Published var heat = temperature()
    @Published var history = [ResultRow]()
    @Published var raw = ""
    @Published var baseline = ""
    @Published var probing = false
    @Published var warning = false
    private var epoch = 0
    private var anchor: Int64 = 0
    private var tick = 0.0
    private var prior = [String:Int64]()
    private var previousIdle = false
    private var strideBytes: Int64 = 0
    private let key = "lab.history.v2"
    var size: Int64 { reader.lengthAt(selection) }
    var partSize: Int64 { segmentSize(size,rounds,cap) }
    var avg: Double { elapsed > 0 ? Double(bytes)/1e6/elapsed : 0 }
    var csv: String {
        (["UTC,lane,block_MiB,offset_bytes,bytes,seconds,MB_s,first_s,possible_repeat"] + history.map { $0.csv }).joined(separator:"\n")
    }
    init() {
        if let data = UserDefaults.standard.data(forKey:key), let values = try? JSONDecoder().decode([ResultRow].self,from:data) { history = values }
        reader.update = { [weak self] msg,list,n,t,active in
            self?.receive(msg,list,n,t,active)
        }
    }
    func save() {
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data,forKey:key) }
    }
    func probe() {
        probing = true
        DispatchQueue.global(qos:.userInitiated).async {
            let report = self.reader.inspect()
            DispatchQueue.main.async { self.raw = report; self.probing = false }
        }
    }
    func stop(_ message: String) {
        epoch += 1
        if busy { UIApplication.shared.isIdleTimerDisabled = previousIdle }
        busy = false
        reader.stop()
        status = message
    }
    func begin() {
        guard !busy, !probing, names.indices.contains(selection), partSize > 0 else { return }
        epoch += 1
        previousIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        strideBytes = partSize
        reader.blockBytes = Int64(block)*1048576
        reader.limitBytes = strideBytes
        busy = true
        part(1)
    }
    func part(_ i: Int) {
        guard names.indices.contains(selection) else { stop("设备已断开"); return }
        position = i
        samples = []; first = 0; bytes = 0; elapsed = 0; tick = 0; anchor = 0
        goal = strideBytes
        let start = Int64(i-1)*strideBytes
        reader.offsetBytes = start
        let file = names[selection]
        warning = (prior[file] ?? 0) > start
        prior[file] = max(prior[file] ?? 0,start+strideBytes)
        reader.run(selection)
    }
    func receive(_ msg: String,_ list: [String],_ n: Int64,_ t: Double,_ active: Bool) {
        if !active && list != names { names = list; selection = 0 }
        if !busy { status = msg; return }
        heat = temperature()
        if n > 0 && t > 0 {
            if first == 0 { first = t }
            if t-tick >= 0.25 || !active {
                if t > tick && n > anchor {
                    samples.append(Sample(t:t,speed:Double(n-anchor)/1e6/(t-tick)))
                }
                bytes = n; elapsed = t; tick = t; anchor = n
            }
        }
        if active { if n == 0 { status = "第 \(position) / \(rounds) 轮 · 正在读取" }; return }
        guard n == goal, n > 0, t > 0, msg.hasPrefix("完成") else {
            epoch += 1; busy = false; status = msg
            UIApplication.shared.isIdleTimerDisabled = previousIdle
            return
        }
        let row = ResultRow(lane:lane,block:block,bytes:n,offset:reader.offsetBytes,elapsed:t,first:first,points:Array(samples.suffix(1200)),repeatRead:warning)
        history.insert(row,at:0)
        history = Array(history.prefix(40)); save()
        if position < rounds {
            let token = epoch
            status = "切换到下一段"
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { [weak self] in
                guard let s = self, s.busy, s.epoch == token else { return }
                s.part(s.position+1)
            }
        } else {
            busy = false; UIApplication.shared.isIdleTimerDisabled = previousIdle
            let middle = median(history.prefix(rounds).map { $0.speed })
            status = "\(rounds) 轮完成 · 中位数 \(fmt(middle)) MB/s"
        }
    }
}
struct Trace: View {
    let points: [Sample]
    var body: some View {
        Canvas { ctx, box in
            let peak = max(1,points.map { $0.speed }.max() ?? 1)
            let last = max(0.001,points.last?.t ?? 1)
            for i in 0...4 {
                let y = box.height*CGFloat(i)/4
                var rule = Path()
                rule.move(to:CGPoint(x:0,y:y)); rule.addLine(to:CGPoint(x:box.width,y:y))
                ctx.stroke(rule,with:.color(.secondary.opacity(0.2)),lineWidth:1)
            }
            var line = Path()
            for (idx,p) in points.enumerated() {
                let y = box.height*(1-CGFloat(p.speed/peak))
                if idx == 0 { line.move(to:CGPoint(x:0,y:y)) }
                line.addLine(to:CGPoint(x:box.width*CGFloat(p.t/last),y:y))
            }
            ctx.stroke(line,with:.color(.teal),lineWidth:2.5)
        }.frame(height:112)
    }
}
@main struct CableLab: App {
    @StateObject private var lab = Lab()
    @StateObject private var wire = WireModel()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            TabView {
                WireScreen(w:wire,l:lab).tabItem { Label("内存",systemImage:"network") }
                Bench(l:lab).disabled(wire.running).tabItem { Label("测速",systemImage:"speedometer") }
                Compare(l:lab).tabItem { Label("对照",systemImage:"chart.bar.xaxis") }
                Inspect(l:lab).disabled(wire.running).tabItem { Label("端口",systemImage:"cable.connector") }
                Manual(l:lab).disabled(wire.running).tabItem { Label("计时",systemImage:"stopwatch") }
            }.tint(.teal)
            .onChange(of:phase) { value in
                if value == .background { wire.cancel() }
                if value == .background && lab.busy { lab.stop("进入后台，已停止") }
            }
        }
    }
}
struct Bench: View {
    @ObservedObject var l: Lab
    var body: some View {
        NavigationStack {
            List {
                Section("ORBIT    /    CABLELAB  0.3") {
                    HStack(alignment:.firstTextBaseline) {
                        Text(fmt(l.avg)).font(.system(size:48,weight:.semibold,design:.rounded))
                        Text("MB/s").foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format:"%.3f Gbps",l.avg*0.008))
                    }.monospacedDigit()
                    Trace(points:l.samples)
                    HStack {
                        Text("末段 " + fmt(l.samples.last?.speed ?? 0))
                        Spacer()
                        Text("峰值 " + fmt(l.samples.map { $0.speed }.max() ?? 0) + " MB/s")
                    }.font(.caption.monospacedDigit())
                    ProgressView(value:Double(l.bytes),total:Double(max(1,l.goal)))
                    Text(String(format:"%.1f / %.1f MB    ·    %.2f s    ·    首块 %.0f ms",Double(l.bytes)/1e6,Double(l.goal)/1e6,l.elapsed,l.first*1000)).font(.footnote.monospacedDigit())
                    Text(l.status)
                    if l.warning { Text("本次打开应用后已请求过相同区间，可能命中缓存。").foregroundStyle(.orange) }
                }
                controls
                Section {
                    Button("停止并释放设备",role:.destructive) { l.stop("已释放设备，末次读请求可能仍在收尾") }
                    Text("每轮从同一文件的不同位置读取，图表按时间显示本轮分段均速。峰值受请求边界影响。自动停止仅监控 iPad 的热状态。").font(.footnote)
                }
            }.navigationTitle("测速").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.primaryAction) { Text("本机 · "+l.heat).font(.caption) } }
            .onReceive(NotificationCenter.default.publisher(for:ProcessInfo.thermalStateDidChangeNotification)) { _ in
                l.heat = temperature()
                if l.busy && ProcessInfo.processInfo.thermalState.rawValue >= 2 { l.stop("本机温度过高，已停止") }
            }
        }
    }
    var controls: some View {
        Section("实验设置") {
            Picker("线材",selection:$l.lane) {
                Text("A · 原装线").tag(0)
                Text("B · 待测线").tag(1)
            }.pickerStyle(.segmented)
            Button("扫描外接设备") { l.reader.scan() }
            if !l.names.isEmpty {
                Picker("源文件",selection:$l.selection) {
                    ForEach(l.names.indices,id:\.self) { i in Text(l.names[i]).tag(i) }
                }
                Picker("读取块",selection:$l.block) {
                    ForEach([1,4,8,16,32,64],id:\.self) { Text("\($0) MiB").tag($0) }
                }
                Picker("单轮上限",selection:$l.cap) {
                    ForEach([100,250,500,1000,2000,4000],id:\.self) { Text("\($0) MB").tag($0) }
                }
                Picker("轮数",selection:$l.rounds) {
                    ForEach([1,3,5],id:\.self) { Text("\($0) 轮").tag($0) }
                }.pickerStyle(.segmented)
                Text("实际每轮 "+fmt(Double(l.partSize)/1e6)+" MB · 不重复区间").font(.footnote)
                if l.partSize < 250000000 { Text("区间偏短，建议减少轮数或使用更大的视频。").font(.caption).foregroundStyle(.orange) }
                Button("开始测速") { l.begin() }.buttonStyle(.borderedProminent)
            }
        }.disabled(l.busy || l.probing)
    }
}
struct Compare: View {
    @ObservedObject var l: Lab
    @State private var clear = false
    @State private var includeRepeat = true
    var body: some View {
        NavigationStack {
            List {
                Section("同条件对照 · 各取最近三轮") {
                    Toggle("计入可能重复的读取",isOn:$includeRepeat)
                    if let ref = l.history.first {
                        summary(ref)
                    } else { Text("先用两条线分别测一次，保持读取块与单轮字节数相同。") }
                }
                Section("本机最近 40 轮") {
                    ForEach(l.history) { r in
                        DisclosureGroup {
                            Trace(points:r.points)
                            Text(String(format:"%.2f s · 首块 %.0f ms · 偏移 %lld B",r.elapsed,r.first*1000,r.offset))
                            Text(r.date.formatted())
                            if r.repeatRead { Text("可能重复读取").foregroundStyle(.orange) }
                            let series = (["seconds,MB_s"]+r.points.map { "\($0.t),\($0.speed)" }).joined(separator:"\n")
                            ShareLink(item:series) { Text("分享分段 CSV 文本") }
                        } label: {
                            HStack {
                                Text(r.lane == 0 ? "A":"B").bold()
                                Text("\(r.block) MiB · "+fmt(Double(r.bytes)/1e6)+" MB").font(.caption)
                                Spacer()
                                Text(fmt(r.speed)+" MB/s").monospacedDigit()
                            }
                        }
                    }.onDelete { rows in l.history.remove(atOffsets:rows); l.save() }.disabled(l.busy)
                }
                if !l.history.isEmpty {
                    ShareLink(item:l.csv) { Text("分享汇总 CSV 文本 · 不含文件名") }
                    Button("清空历史",role:.destructive) { clear = true }.disabled(l.busy)
                }
            }.navigationTitle("线材对照")
            .confirmationDialog("清空本机测速记录？",isPresented:$clear) {
                Button("清空",role:.destructive) { l.history = []; l.save() }
            }
        }
    }
    @ViewBuilder func summary(_ ref: ResultRow) -> some View {
        let group = l.history.filter { $0.block == ref.block && $0.bytes == ref.bytes && (includeRepeat || !$0.repeatRead) }
        let a = group.filter { $0.lane == 0 }.prefix(3).map { $0.speed }
        let b = group.filter { $0.lane == 1 }.prefix(3).map { $0.speed }
        let x = median(a), y = median(b)
        Text("\(ref.block) MiB / 块 · \(ref.bytes) 字节 / 轮").font(.caption)
        Text("A  原装线 · \(a.count) 轮 · "+(a.isEmpty ? "待测":fmt(x)+" MB/s"))
        ProgressView(value:x,total:max(1,max(x,y))).tint(.indigo)
        Text("B  待测线 · \(b.count) 轮 · "+(b.isEmpty ? "待测":fmt(y)+" MB/s"))
        ProgressView(value:y,total:max(1,max(x,y)))
        if x > 0 && y > 0 { Text(String(format:"中位数 B / A   %.2f ×",y/x)).font(.title2.bold()) }
        Text("按最新记录匹配，重复读取可能命中缓存。标签由你选择。均速持续超过 60 MB/s 且排除缓存时，可排除 USB 2.0。无法据此确定协商档位或雷电规格。").font(.footnote)
    }
}
struct Inspect: View {
    @ObservedObject var l: Lab
    var body: some View {
        NavigationStack {
            List {
                Section("先拔线保存基线，再插线刷新") {
                    Button(l.probing ? "查询中…" : "刷新 USB 属性") { l.probe() }.disabled(l.busy || l.probing)
                    Button("将当前结果设为基线") { l.baseline = l.raw }.disabled(l.raw.isEmpty || l.probing)
                    if !l.baseline.isEmpty {
                        Text(delta(l.baseline,l.raw)).font(.footnote.monospaced()).textSelection(.enabled)
                        Button("移除基线") { l.baseline = "" }
                    }
                }
                Section("IOKit · 只读快照") {
                    if !l.raw.isEmpty {
                        if !l.raw.contains(" = ") { Text("未读取到属性值，无法判断 E-Marker 或协商速率。").foregroundStyle(.orange) }
                        Text(l.raw).font(.footnote.monospaced()).textSelection(.enabled)
                        ShareLink(item:l.raw) { Text("分享原始快照") }
                    }
                    Text("序号按本次枚举顺序生成，顺序变化可能产生差异。属性可能来自其他外设。原始电压、电流与速度字段的单位和含义未经确认。").font(.footnote)
                }
            }.navigationTitle("端口观察")
        }
    }
}
struct Manual: View {
    @ObservedObject var l: Lab
    @State private var amount = ""
    @State private var duration = ""
    @State private var unit = 1.0
    @State private var begin: Double?
    func number(_ s:String) -> Double {
        guard let n = Double(s.replacingOccurrences(of:",",with:".")), n.isFinite, n>0 else { return 0 }
        return n
    }
    var body: some View {
        NavigationStack {
            Form {
                Text("先释放设备，在系统「照片」中导入本地视频。建议分屏计时。")
                Button("释放设备") { l.stop("已释放") }
                TextField("文件大小",text:$amount).keyboardType(.decimalPad)
                Picker("单位",selection:$unit) {
                    Text("MB").tag(1.0); Text("GB").tag(1000.0); Text("MiB").tag(1.048576); Text("GiB").tag(1073.741824)
                }.pickerStyle(.segmented)
                TextField("耗时（秒）",text:$duration).keyboardType(.decimalPad)
                Button(begin == nil ? "开始计时":"结束计时") {
                    let now = ProcessInfo.processInfo.systemUptime
                    if let b = begin { duration = String(format:"%.3f",now-b); begin = nil }
                    else { duration = ""; begin = now }
                }
                if number(duration)>0 {
                    let rate = number(amount)*unit/number(duration)
                    Text(String(format:"%.1f MB/s  ·  %.3f Gbps",rate,rate*0.008)).font(.headline)
                }
            }.navigationTitle("导入计时")
        }
    }
}

import Network

// Versioned on-wire format. The reverse direction carries only control records.
enum WireFormat {
    static let service = "_cablelab._tcp"
    static let durations = [10,30,60]
    static func header(_ code:String,_ seconds:Int) -> Data {
        Data("CL03\(code)\(seconds)".utf8)
    }
    static func parse(_ data:Data,_ code:String) -> Int? {
        durations.first { header(code,$0) == data }
    }
    static func packet(_ count:UInt64,_ micros:UInt64) -> Data {
        var d = Data()
        for n in [count,micros] {
            for i in (0..<8).reversed() { d.append(UInt8(truncatingIfNeeded:n >> (8*i))) }
        }
        return d
    }
    static func decode(_ d:Data) -> (UInt64,Double)? {
        guard d.count == 16 else { return nil }
        let n = d.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let t = d.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard n > 0, t > 0, t <= 90000000 else { return nil }
        return (n,Double(t)/1e6)
    }
}
// END WIRE FORMAT

private func wired(_ path:NWPath?) -> Bool {
    guard let p = path, p.status == .satisfied, p.usesInterfaceType(.wiredEthernet) else { return false }
    return !p.usesInterfaceType(.wifi) && !p.usesInterfaceType(.cellular) && !p.usesInterfaceType(.loopback) && !p.usesInterfaceType(.other)
}
private func parameters() -> NWParameters {
    let p = NWParameters.tcp
    p.requiredInterfaceType = .wiredEthernet
    p.includePeerToPeer = false
    return p
}
private final class Flow {
    let queue = DispatchQueue(label:"org.orbit.cablelab.flow",qos:.userInitiated)
    let receiver:Bool
    let code:String
    var duration:Int
    let event:(String,UInt64,Double,Bool,Bool)->Void
    var listener:NWListener?
    var browser:NWBrowser?
    var link:NWConnection?
    var ended = false
    var confirmed = false
    var finalTime = 0.0
    var started = 0.0
    var last = 0.0
    var total:UInt64 = 0
    var sent:UInt64 = 0
    var payload = Data()
    var now:Double { ProcessInfo.processInfo.systemUptime }
    init(_ receive:Bool,_ pin:String,_ seconds:Int,_ handler:@escaping (String,UInt64,Double,Bool,Bool)->Void) {
        receiver = receive; code = pin; duration = seconds; event = handler
    }
    func note(_ s:String) { if !ended { event(s,0,0,false,false) } }
    func end(_ s:String,_ success:Bool = false,_ seconds:Double = 0) {
        guard !ended else { return }
        ended = true
        browser?.cancel(); listener?.cancel(); link?.cancel()
        browser = nil; listener = nil; link = nil; payload = Data()
        event(s,total,seconds,true,success)
    }
    func launch() {
        queue.async {
            guard !self.ended else { return }
            if self.receiver { self.listen() } else { self.find() }
            self.queue.asyncAfter(deadline:.now()+90) { [weak self] in
                guard let f = self, f.link == nil else { return }
                f.end("未发现对端。检查有线接口、本地网络权限和配对码。")
            }
        }
    }
    func listen() {
        do {
            let l = try NWListener(using:parameters())
            listener = l
            l.service = NWListener.Service(name:"CL-"+String(code.prefix(2)),type:WireFormat.service)
            l.stateUpdateHandler = { [weak self] state in
                guard let f = self, f.link == nil else { return }
                switch state {
                case .ready: f.note("等待发送端 · 仅有线")
                case .waiting(let e): f.note("等待有线路径 · \(e)")
                case .failed(let e): f.end("监听失败 · \(e)")
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in
                guard let f = self, !f.ended, f.link == nil else { c.cancel(); return }
                f.attach(c)
            }
            l.start(queue:queue)
        } catch { end("监听失败 · \(error.localizedDescription)") }
    }
    func find() {
        let discovery = NWParameters()
        discovery.requiredInterfaceType = .wiredEthernet
        discovery.includePeerToPeer = false
        let b = NWBrowser(for:.bonjour(type:WireFormat.service,domain:nil),using:discovery)
        browser = b
        b.stateUpdateHandler = { [weak self] state in
            guard let f = self, f.link == nil else { return }
            switch state {
            case .ready: f.note("正在有线接口寻找接收端…")
            case .waiting(let e): f.note("等待发现权限或有线路径 · \(e)")
            case .failed(let e): f.end("发现失败 · \(e)")
            default: break
            }
        }
        b.browseResultsChangedHandler = { [weak self] results,_ in
            guard let f = self, f.link == nil, !f.ended else { return }
            for result in results {
                guard case let .service(name,_,_,_) = result.endpoint,
                      name == "CL-"+String(f.code.prefix(2)) else { continue }
                f.attach(NWConnection(to:result.endpoint,using:parameters()))
                return
            }
        }
        b.start(queue:queue)
    }
    func attach(_ c:NWConnection) {
        link = c; browser?.cancel(); browser = nil
        note("正在验证双方的有线路径…")
        c.pathUpdateHandler = { [weak self] path in
            if let f = self, f.finalTime == 0 && f.confirmed && !wired(path) { f.end("有线路径改变，结果已作废") }
        }
        c.stateUpdateHandler = { [weak self] state in
            guard let f = self, !f.ended, f.finalTime == 0 else { return }
            switch state {
            case .ready:
                guard !f.confirmed else { return }
                guard wired(f.link?.currentPath) else { f.end("连接未通过有线检查"); return }
                f.confirmed = true
                f.handshake()
            case .waiting(let e):
                if f.confirmed { f.end("连接中断 · \(e)") } else { f.note("等待连接 · \(e)") }
            case .failed(let e): f.end("连接失败 · \(e)")
            default: break
            }
        }
        c.start(queue:queue)
        queue.asyncAfter(deadline:.now()+12) { [weak self] in
            if let f = self, f.started == 0 { f.end("握手或首批数据超时，请重新配对") }
        }
        queue.asyncAfter(deadline:.now()+85) { [weak self] in self?.end("测试超时") }
    }
    func exact(_ n:Int,_ apply:@escaping (Flow,Data)->Void) {
        link?.receive(minimumIncompleteLength:n,maximumLength:n) { [weak self] data,_,_,error in
            guard let f = self, !f.ended else { return }
            guard error == nil, let d = data, d.count == n, wired(f.link?.currentPath) else {
                f.end("控制消息不完整或有线已断开"); return
            }
            apply(f,d)
        }
    }
    func handshake() {
        if receiver {
            exact(12) { f,d in
                guard let s = WireFormat.parse(d,f.code) else { f.end("配对码不符，请重新开始"); return }
                f.duration = s
                f.note("有线握手通过，等待数据")
                f.link?.send(content:Data([3]),completion:.contentProcessed { [weak f] e in
                    guard let f = f, !f.ended else { return }
                    if e != nil { f.end("握手应答失败") } else { f.read() }
                })
            }
        } else {
            link?.send(content:WireFormat.header(code,duration),completion:.contentProcessed { [weak self] e in
                if e != nil { self?.end("无法发送握手") }
            })
            exact(1) { f,d in
                guard d.first == 3 else { f.end("接收端版本不匹配"); return }
                f.payload = Data(repeating:0xA5,count:262144)
                f.started = f.now
                f.exact(16) { x,report in
                    guard let (n,t) = WireFormat.decode(report), n <= x.sent, t >= Double(x.duration)-0.001 else {
                        x.end("接收端统计无效"); return
                    }
                    x.total = n
                    x.end("完成 · 接收端回报",true,t)
                }
                for _ in 0..<8 { f.write() }
            }
        }
    }
    func safe() -> Bool {
        if ended { return false }
        if ProcessInfo.processInfo.thermalState.rawValue >= 2 { end("本机过热，已停止"); return false }
        if !wired(link?.currentPath) { end("有线连接失效，已停止"); return false }
        return true
    }
    func write() {
        guard safe() else { return }
        if now-started > Double(duration)+4 { end("接收端未按时回报"); return }
        let size = UInt64(payload.count)
        sent += size
        link?.send(content:payload,completion:.contentProcessed { [weak self] e in
            guard let f = self, !f.ended else { return }
            if e != nil { f.note("发送结束，等待接收端统计"); return }
            f.total += size
            f.publish()
            f.write()
        })
    }
    func publish() {
        let dt = now-started
        if dt-last >= 0.25 {
            last = dt
            event(receiver ? "接收中 · 有线 TCP" : "发送中 · 本机提交速率",total,dt,false,false)
        }
    }
    func read() {
        link?.receive(minimumIncompleteLength:1,maximumLength:524288) { [weak self] data,_,done,error in
            guard let f = self, f.safe() else { return }
            guard let d = data, !d.isEmpty, error == nil, !done else { f.end("传输提前中断"); return }
            if f.started == 0 { f.started = f.now; f.note("有线已验证 · \(f.duration) 秒"); f.read(); return }
            f.total += UInt64(d.count)
            let dt = f.now-f.started
            if dt >= Double(f.duration) {
                f.finalTime = dt
                let report = WireFormat.packet(f.total,UInt64(dt*1e6))
                f.link?.send(content:report,completion:.contentProcessed { [weak f] e in
                    guard let f = f, !f.ended else { return }
                    if e != nil { f.end("回传失败 · 本机接收已完成",true,dt); return }
                    f.drain()
                    f.queue.asyncAfter(deadline:.now()+0.35) { [weak f] in f?.end("完成 · 接收均速",true,dt) }
                })
            } else { f.publish(); f.read() }
        }
    }
    func drain() {
        link?.receive(minimumIncompleteLength:1,maximumLength:524288) { [weak self] _,_,done,e in
            if let f = self, !f.ended, !done, e == nil { f.drain() }
        }
    }
}

final class WireModel: ObservableObject {
    @Published var receiving = true
    @Published var seconds = 10
    @Published var pin = ""
    @Published var message = "先在 iPad 开启接收，再在 iPhone 输入配对码。"
    @Published var route = "检查系统接口…"
    @Published var running = false
    @Published var count:UInt64 = 0
    @Published var elapsed = 0.0
    @Published var points = [Sample]()
    @Published var report = ""
    private let monitor = NWPathMonitor(requiredInterfaceType:.wiredEthernet)
    private var flow:Flow?
    private var token = UUID()
    private var oldIdle = false
    private var priorCount:UInt64 = 0
    private var priorTime = 0.0
    init() {
        monitor.pathUpdateHandler = { [weak self] p in
            let names = p.availableInterfaces.filter { $0.type == .wiredEthernet }.map { $0.name }.joined(separator:", ")
            let info = names.isEmpty ? "未发现有线网络接口" : "有线接口 "+names
            self?.route = info + (wired(p) ? " · 系统路径可用" : " · 尚未确认可达")
        }
        monitor.start(queue:.main)
    }
    deinit { monitor.cancel() }
    var valid:Bool { pin.utf8.count == 6 && pin.utf8.allSatisfy { (48...57).contains($0) } }
    var speed:Double { elapsed > 0 ? Double(count)/elapsed/1e6 : 0 }
    func begin() {
        guard !running && (receiving || valid) else { return }
        guard ProcessInfo.processInfo.thermalState.rawValue < 2 else { message = "请等待设备降温"; return }
        if receiving { pin = String(Int.random(in:100000...999999)) }
        priorTime = 0; priorCount = 0; count = 0; elapsed = 0
        points = []; report = ""; running = true
        oldIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        message = "等待有线连接 · 最多 90 秒"
        token = UUID()
        let id = token
        let engine = Flow(receiving,pin,seconds) { [weak self] msg,n,t,ended,passed in
            DispatchQueue.main.async { [weak self] in
                guard let s = self, s.token == id, s.running else { return }
                s.message = msg
                if t > 0 {
                    s.count = n; s.elapsed = t
                    if t > s.priorTime && n >= s.priorCount && (!ended || s.receiving) {
                        let rate = Double(n-s.priorCount)/1e6/(t-s.priorTime)
                        s.points.append(Sample(t:t,speed:rate))
                        s.priorTime = t; s.priorCount = n
                    }
                }
                if ended {
                    if passed {
                        s.report = "CableLab 0.3 · Wired TCP · RX\n\(n) bytes / \(t) s\n\(fmt(s.speed)) MB/s"
                    } else { s.count = 0; s.elapsed = 0; s.points = [] }
                    s.finish()
                }
            }
        }
        flow = engine; engine.launch()
    }
    private func finish() {
        flow = nil; running = false; pin = ""
        UIApplication.shared.isIdleTimerDisabled = oldIdle
    }
    func cancel() {
        guard let f = flow else { return }
        f.queue.async { f.end("已停止") }
        message = "已停止 · 未保存本次结果"
        count = 0; elapsed = 0; points = []; finish()
    }
}
struct WireScreen: View {
    @ObservedObject var w:WireModel
    @ObservedObject var l:Lab
    var body: some View {
        NavigationStack {
            List {
                Section("CABLELAB  0.3    /    WIRED TCP") {
                    Label(w.route,systemImage:"cable.connector")
                    Text("两端均须通过有线路径检查。可尝试在未显示默认路径时启动发现。若只支持照片导入，本模式无法使用。").font(.footnote)
                }
                Section("本机角色") {
                    Picker("本机角色",selection:$w.receiving) {
                        Text("接收端").tag(true)
                        Text("发送端").tag(false)
                    }.pickerStyle(.segmented).disabled(w.running)
                    if w.receiving {
                        if w.running {
                            Text(w.pin).font(.system(size:42,weight:.bold,design:.monospaced)).textSelection(.enabled)
                        } else { Text("开启接收后显示六位配对码。") }
                    } else {
                        TextField("接收端的六位配对码",text:$w.pin).keyboardType(.numberPad).disabled(w.running)
                        Picker("目标时间",selection:$w.seconds) {
                            ForEach(WireFormat.durations,id:\.self) { Text("\($0) 秒").tag($0) }
                        }.pickerStyle(.segmented).disabled(w.running)
                    }
                    if w.running {
                        Button("停止",role:.destructive) { w.cancel() }
                    } else {
                        Button(w.receiving ? "开启接收":"连接并测速") {
                            l.stop("已释放媒体设备")
                            w.begin()
                        }.buttonStyle(.borderedProminent).disabled(l.busy || l.probing || (!w.receiving && !w.valid))
                    }
                    Text(w.message).font(.callout)
                }
                Section("吞吐量") {
                    Text(fmt(w.speed)+" MB/s").font(.system(size:38,weight:.bold,design:.rounded)).monospacedDigit()
                    Text(String(format:"%.3f Gbps    ·    %.1f MB    ·    %.2f s",w.speed*0.008,Double(w.count)/1e6,w.elapsed)).font(.footnote.monospacedDigit())
                    Trace(points:w.points)
                    Text("曲线显示本机分段速率，发送端运行时显示提交速度。完成后以接收端均速为准。").font(.footnote)
                    if !w.report.isEmpty { ShareLink(item:w.report) { Text("分享结果") } }
                }
                Section("实验边界") {
                    Text("使用直连线，断开扩展坞等其他有线网络。仅在可信连接上测试。配对码用于匹配，不提供加密。若没有结果，请检查两端本地网络权限。")
                    Text("不访问相册，不写入测试文件。仅测量有线 TCP 吞吐量，无法认证 USB 或雷电规格。").font(.footnote)
                }
            }.navigationTitle("内存测速")
        }
    }
}
