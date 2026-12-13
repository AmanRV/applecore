import SwiftUI

func percent(_ n: Double) -> String { n < 0 ? "—" : String(format:"%.1f%%",n) }
func bytes(_ n: Double, base:Double = 1024) -> String {
    guard n >= 0 else { return "—" }
    var v = n, i = 0
    while v >= base && i < 4 { i += 1; v /= base }
    return String(format: v >= 100 || i == 0 ? "%.0f " : "%.1f ",v) + ["B","KB","MB","GB","TB"][i]
}
func speed(_ n:Double) -> String { n < 0 ? "—" : bytes(n,base:1000) + "/s" }

enum Metric: String, CaseIterable {
    case cpu = "CPU", memory = "Memory", disk = "Disk", network = "Network", gpu = "GPU"
    var color: Color {
        switch self {
        case .cpu: .blue
        case .memory: .purple
        case .disk: .orange
        case .network: .teal
        case .gpu: .pink
        }
    }
    var paired:Bool { self == .disk || self == .network }
    func point(_ s:Sample, second:Bool = false) -> Double {
        switch self {
        case .cpu: s.cpu
        case .memory: s.machine.used / ram * 100
        case .disk: second ? s.write : s.read
        case .network: second ? s.up : s.down
        case .gpu: s.machine.gpu
        }
    }
    func value(_ s:Sample) -> String {
        paired ? speed(point(s) + point(s,second:true)) : percent(point(s))
    }
}

struct Graph: View {
    let history: [Sample]
    let metric: Metric
    var mini = false
    var core: Int? = nil
    var limit:Double {
        guard metric.paired else { return 100 }
        return max(1024,history.map { max(metric.point($0),metric.point($0,second:true)) }.max() ?? 0) * 1.12
    }
    var body: some View {
        let maxValue = limit
        Canvas { ctx, size in
            let w = size.width, h = size.height
            guard let last = history.last else { return }
            var grid = Path()
            for i in 0...12 {
                let x = CGFloat(i)*w/12
                grid.move(to:CGPoint(x:x,y:0)); grid.addLine(to:CGPoint(x:x,y:h))
            }
            for i in 0...4 {
                let y = CGFloat(i)*h/4
                grid.move(to:CGPoint(x:0,y:y)); grid.addLine(to:CGPoint(x:w,y:y))
            }
            ctx.stroke(grid,with:.color(metric.color.opacity(mini ? 0.09 : 0.19)),lineWidth:0.7)
            for second in metric.paired ? [false,true] : [false] {
                var line = Path()
                let color = second ? Color.indigo : metric.color
                var start:CGFloat?
                var end:CGFloat = 0
                func draw() {
                    guard let start else { return }
                    var area = line
                    area.addLine(to:CGPoint(x:end,y:h))
                    area.addLine(to:CGPoint(x:start,y:h))
                    area.closeSubpath()
                    ctx.fill(area,with:.linearGradient(Gradient(colors:[color.opacity(0.32),color.opacity(0.055)]),
                                                       startPoint:.zero,endPoint:CGPoint(x:0,y:h)))
                    ctx.stroke(line,with:.color(color),style:StrokeStyle(lineWidth:mini ? 1.35 : 2,lineJoin:.round))
                }
                for s in history {
                    let v = core.map { s.perCore.indices.contains($0) ? s.perCore[$0] : -1 } ?? metric.point(s,second:second)
                    if v < 0 { draw(); line = Path(); start = nil; continue }
                    let x = w * (1 - (last.time-s.time)/60)
                    let pt = CGPoint(x:x,y:(h-2)*(1-min(1,v/maxValue))+1)
                    if start == nil { start = x; line.move(to:pt) }
                    else { line.addLine(to:pt) }
                    end = x
                }
                draw()
            }
        }.background(metric.color.opacity(0.035)).clipShape(.rect(cornerRadius:mini ? 4 : 9))
        .accessibilityLabel(metric.rawValue + " history")
    }
}

private let chip = setting("machdep.cpu.brand_string")
private let layout = (0..<2).map { setting("hw.perflevel\($0).logicalcpu") + " " + setting("hw.perflevel\($0).name") }.joined(separator:"  ·  ")

struct Performance: View {
    var model:Monitor
    var metric:Metric { model.metric }
    var s:Sample { model.sample }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack(alignment:.firstTextBaseline) {
                    Text(metric.rawValue).font(.largeTitle.bold())
                    Spacer()
                    Text(metric.value(s)).font(.system(size:32,weight:.medium,design:.rounded)).monospacedDigit()
                        .foregroundStyle(metric.color)
                }
                let chart = Graph(history:model.history,metric:metric)
                VStack(spacing:7) {
                    HStack {
                        if metric.paired {
                            Label(metric == .disk ? "Read" : "Download",systemImage:"circle.fill").foregroundStyle(metric.color)
                            Label(metric == .disk ? "Write" : "Upload",systemImage:"circle.fill").foregroundStyle(.indigo)
                        } else { Text("Utilization") }
                        Spacer()
                        Text(metric.paired ? speed(chart.limit) : "100%")
                    }
                    chart.frame(height:235)
                    HStack { Text("60 seconds"); Spacer(); Text(model.paused ? "Paused" : "Now") }
                }.font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns:[GridItem(.adaptive(minimum:150),spacing:20)],alignment:.leading,spacing:20) {
                    switch metric {
                    case .cpu:
                        stat("Processor",chip)
                        stat("Logical cores",String(cores))
                        stat("Processes",String(s.count))
                        stat("Threads",String(s.threads))
                        stat("Uptime",Duration.seconds(s.time).formatted(.time(pattern:.hourMinuteSecond)))
                    case .memory:
                        stat("In use",bytes(s.machine.used))
                        stat("Physical memory",bytes(ram))
                        stat("Available estimate",bytes(ram-s.machine.used))
                        stat("Pressure",[1:"Normal",2:"Warning",4:"Critical"][Int(s.machine.pressure)] ?? "—")
                        stat("Wired",bytes(s.machine.wired))
                        stat("Compressed",bytes(s.machine.compressed))
                        stat("Cached",bytes(s.machine.cached))
                        stat("Swap used",bytes(s.machine.swap))
                    case .disk:
                        stat("Read",speed(s.read))
                        stat("Write",speed(s.write))
                        stat("Startup capacity",bytes(s.capacity,base:1000))
                        stat("Free space",bytes(s.free,base:1000))
                    case .network:
                        stat("Download",speed(s.down))
                        stat("Upload",speed(s.up))
                    case .gpu:
                        stat("Processor",chip)
                        stat("Shared memory in use",bytes(s.machine.gpuMemory))
                        if s.machine.gpu < 0 { Text("GPU counters unavailable") }
                    }
                }
                if metric == .cpu {
                    Divider()
                    HStack { Text("Logical cores").font(.headline); Spacer(); Text(layout).foregroundStyle(.secondary) }
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:5),spacing:12) {
                        ForEach(s.perCore.indices,id:\.self) { i in
                            VStack {
                                HStack { Text("CPU \(i + 1)"); Spacer(); Text(percent(s.perCore[i])).monospacedDigit() }.font(.caption)
                                Graph(history:model.history, metric:.cpu,mini:true,core:i).frame(height:48)
                            }
                        }
                    }
                }
                if metric == .network {
                    ForEach(s.links,id:\.name) { link in
                        Divider()
                        HStack {
                            Text(link.name).bold()
                            Text(link.address).foregroundStyle(.secondary).textSelection(.enabled)
                            Spacer()
                            Text("↓ " + speed(link.down) + "   ↑ " + speed(link.up)).monospacedDigit()
                        }
                    }
                }
            }.padding(26)
        }
    }
    func stat(_ label:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.medium)).monospacedDigit()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
