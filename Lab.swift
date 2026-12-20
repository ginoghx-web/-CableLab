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
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            TabView {
                Bench(l:lab).tabItem { Label("测速",systemImage:"speedometer") }
                Compare(l:lab).tabItem { Label("对照",systemImage:"chart.bar.xaxis") }
                Inspect(l:lab).tabItem { Label("端口",systemImage:"cable.connector") }
                Manual(l:lab).tabItem { Label("计时",systemImage:"stopwatch") }
            }.tint(.teal)
            .onChange(of:phase) { value in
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
                Section("ORBIT    /    CABLELAB  0.2") {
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
    var body: some View {
        NavigationStack {
            List {
                Section("同条件对照 · 各取最近三轮") {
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
        let group = l.history.filter { $0.block == ref.block && $0.bytes == ref.bytes && !$0.repeatRead }
        let a = group.filter { $0.lane == 0 }.prefix(3).map { $0.speed }
        let b = group.filter { $0.lane == 1 }.prefix(3).map { $0.speed }
        let x = median(a), y = median(b)
        Text("\(ref.block) MiB / 块 · \(ref.bytes) 字节 / 轮").font(.caption)
        Text("A  原装线 · \(a.count) 轮 · "+(a.isEmpty ? "待测":fmt(x)+" MB/s"))
        ProgressView(value:x,total:max(1,max(x,y))).tint(.indigo)
        Text("B  待测线 · \(b.count) 轮 · "+(b.isEmpty ? "待测":fmt(y)+" MB/s"))
        ProgressView(value:y,total:max(1,max(x,y)))
        if x > 0 && y > 0 { Text(String(format:"中位数 B / A   %.2f ×",y/x)).font(.title2.bold()) }
        Text("按最新记录匹配，排除已标记的重复读取。标签由你选择。均速持续超过 60 MB/s 且排除缓存时，可排除 USB 2.0。无法据此确定协商档位或雷电规格。").font(.footnote)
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
