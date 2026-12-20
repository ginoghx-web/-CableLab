import SwiftUI
import Foundation

@main struct CableLab: App {
    var body: some Scene { WindowGroup { Dashboard() } }
}

struct Dashboard: View {
    @State private var reader = Reader()
    @State private var status = "请在 iPad 上运行，连接并解锁 iPhone"
    @State private var names: [String] = []
    @State private var index = 0
    @State private var busy = false
    @State private var bytes: Int64 = 0
    @State private var seconds = 0.0
    @State private var raw = "未查询"
    @State private var mb = ""
    @State private var duration = ""
    @State private var begin: Double?
    @Environment(\.scenePhase) var phase
    func number(_ s: String) -> Double {
        guard let n = Double(s.replacingOccurrences(of: ",", with: ".")), n.isFinite, n > 0 else { return 0 }
        return n
    }
    func rate(_ n: Double, _ t: Double) -> String {
        guard n > 0, t > 0 else { return "— MB/s" }
        return String(format: "%.1f MB/s  ·  %.3f Gbps", n/t, n/t*0.008)
    }
    var body: some View {
        NavigationStack {
            List {
                Section("01   /   USB 媒体读取") {
                    Text(rate(Double(bytes)/1e6,seconds)).font(.title2.bold()).monospacedDigit()
                    Text(String(format: "%.1f MB   /   %.2f s",Double(bytes)/1e6,seconds)).foregroundStyle(.secondary)
                    Text(status)
                    if !names.isEmpty {
                        Picker("源文件", selection: $index) {
                            ForEach(names.indices,id: \.self) { i in Text(names[i]).tag(i) }
                        }.disabled(busy)
                        Button("开始读取 · 最多 4 GB") { reader.run(index) }.disabled(busy)
                    }
                    Button("扫描外接设备") { index = 0; reader.scan() }.disabled(busy)
                    Button("停止并释放设备", role: .destructive) { reader.stop() }
                }
                Section("02   /   实验性只读查询") {
                    Button("读取本机 USB 属性") { raw = reader.inspect() }.disabled(busy)
                    Text(raw).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    Text("仅显示每类首个可见服务的原始字段。可能属于其他设备，不能据此确认线缆身份。").font(.footnote)
                }
                Section("03   /   照片导入计时") {
                    Text("先释放设备，再用系统「照片」导入一个本地视频。输入十进制 MB 和秒数，或使用下方秒表。")
                    TextField("大小（MB）",text:$mb).keyboardType(.decimalPad)
                    TextField("耗时（秒）",text:$duration).keyboardType(.decimalPad)
                    Button(begin == nil ? "开始计时" : "结束计时") {
                        let now = ProcessInfo.processInfo.systemUptime
                        if let b = begin { duration = String(format:"%.2f", now-b); begin = nil }
                        else { duration = ""; begin = now }
                    }
                    Text(rate(number(mb),number(duration))).bold().monospacedDigit()
                }
                Text("均速受缓存、协议和存储影响。仅凭结果无法认证雷电 3 或确定线材上限。").font(.footnote)
            }
            .navigationTitle("CableLab")
            .onAppear {
                reader.update = { message, list, size, elapsed, active in
                    status = message; names = list; bytes = size; seconds = elapsed; busy = active
                    if !list.indices.contains(index) { index = 0 }
                }
            }
            .onChange(of: phase) { value in
                if value == .background && busy { reader.stop() }
            }
        }
    }
}
