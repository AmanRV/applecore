import SwiftUI
import Probe

@main struct Applecore: App {
    private let model = Monitor()
    var body: some Scene {
        Window("applecore", id: "main") {
            Dashboard(model: model)
                .frame(minWidth: 880, minHeight: 560)
                .task { await model.run() }
        }
        .defaultSize(width: 1110, height: 720)
        .commands {
            CommandMenu("Monitor") {
                Button("Find Process") { model.performance = false; model.find = true }.keyboardShortcut("f")
                Button("Processes") { model.performance = false }.keyboardShortcut("1")
                Button("Performance") { model.performance = true }.keyboardShortcut("2")
                Button("System") { model.system = true }.keyboardShortcut("3")
                Button(model.paused ? "Resume" : "Pause") { model.paused.toggle() }.keyboardShortcut("p")
            }
        }
    }
}

@MainActor @Observable final class Monitor {
    var system = false
    var hardware: Hardware?
    var performance = false { didSet { system = false } }
    var paused = false
    var network = false
    var groups = true
    var sortKey = "CPU"
    var ascending = false
    var expanded = Set<Identity>()
    var interval = 1.0
    var metric = Metric.cpu
    var find = false
    var query = ""
    var rows = [Row]()
    var history = [Sample]()
    var sample: Sample { history.last ?? Sample() }
    var selection: Identity?
    var details: Row?
    var pending: Row?
    var error: String?
    var icons = [Int32: NSImage]()
    let sampler = Sampler()
    var selected: Row? {
        guard let selection else { return nil }
        return rows.first { $0.id == selection } ?? rows.lazy.compactMap {
            $0.children.first { $0.id == selection }
        }.first
    }

    func run() async {
        while !Task.isCancelled {
            await sampler.network(network && !paused && !performance && !system)
            if !paused {
                let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
                var names = [Int32: String]()
                var images = [Int32: NSImage]()
                for app in apps {
                    let pid = app.processIdentifier
                    names[pid] = app.localizedName
                    images[pid] = icons[pid] ?? app.icon
                }
                if images.keys.sorted() != icons.keys.sorted() { icons = images }
                let (s, list) = await sampler.snapshot(apps: names)
                rows = list
                if !expanded.isEmpty { expanded.formIntersection(list.map(\.id)) }
                history.removeAll { s.time - $0.time > 60 }
                history.append(s)
                if selected == nil && selection != nil { selection = nil }
            }
            try? await Task.sleep(for: .seconds(paused ? 0.25 : interval))
        }
        await sampler.network(false)
    }

    func end(_ row: Row, force: Bool) {
        let result = stopJob(row.job, force ? 1 : 0)
        if result != 0 { error = String(cString: strerror(result)) }
    }
}

struct Dashboard: View {
    @Bindable var model: Monitor
    var body: some View {
        NavigationSplitView {
            List {
                Section {
                    ForEach([false,true], id: \.self) { performance in
                        Button {
                            model.performance = performance
                        } label: {
                            Label(performance ? "Performance" : "Processes",
                                  systemImage: performance ? "chart.xyaxis.line" : "list.bullet.rectangle")
                                .font(.body.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(!model.system && model.performance == performance ? Color.accentColor.opacity(0.17) : .clear)
                    }
                }
                Section("Resources") {
                    ForEach(Metric.allCases, id: \.self) { metric in
                        Button {
                            model.metric = metric
                            model.performance = true
                        } label: {
                            VStack(spacing: 5) {
                                HStack {
                                    Text(metric.rawValue).fontWeight(.medium)
                                    Spacer()
                                    Text(metric.value(model.sample)).monospacedDigit().foregroundStyle(.secondary)
                                }
                                Graph(history: model.history, metric: metric, mini: true).frame(height: 31)
                            }.padding(.vertical,5).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .listRowBackground(!model.system && model.performance && model.metric == metric ? metric.color.opacity(0.13) : .clear)
                    }
                    Button { model.system = true } label: {
                        Label("System",systemImage:"desktopcomputer").font(.body.weight(.medium))
                            .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,6).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .listRowBackground(model.system ? Color.accentColor.opacity(0.17) : .clear)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 195, ideal: 225, max: 300)
        } detail: {
            Group {
                if model.system { SystemPage(model:model) }
                else if model.performance { Performance(model: model) }
                else { Processes(model: model) }
            }
            .navigationTitle(model.system ? "System" : model.performance ? "Performance" : "Processes")
            .toolbar {
                if !model.performance && !model.system {
                    ToolbarItem {
                        HStack {
                            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                            ProcessSearch(model:model).frame(width:135,height:22)
                            if !model.query.isEmpty {
                                Button { model.query = "" } label: { Image(systemName:"xmark.circle.fill") }
                            }
                        }.padding(.horizontal,6)
                    }
                    ToolbarItem {
                        Button("Inspect",systemImage:"info.circle") { model.details = model.selected }
                            .disabled(model.selected == nil).help("Inspect process")
                    }
                    ToolbarItem {
                        Button("End Task",systemImage:"xmark.octagon") { model.pending = model.selected }
                            .disabled(model.selected?.canStop != true).help("End task")
                    }
                }
                ToolbarItem {
                    Button(model.paused ? "Resume" : "Pause", systemImage:model.paused ? "play.fill" : "pause.fill") {
                        model.paused.toggle()
                    }.help(model.paused ? "Resume" : "Pause updates")
                }
                ToolbarItem {
                    Menu("Options",systemImage:"ellipsis.circle") {
                        Picker("Refresh", selection:$model.interval) {
                            ForEach([0.5,1,2,5], id: \.self) { Text("\($0.formatted()) seconds").tag($0) }
                        }
                        Toggle("Group by category", isOn:$model.groups)
                        Toggle("Track network by process", isOn:$model.network)
                    }
                }
            }
        }
        .sheet(item:$model.details) { row in Inspector(row:row) }
        .alert("End \(model.pending?.name ?? "task")?", isPresented: Binding(
            get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }),
               presenting:model.pending) { row in
            Button("Quit") { model.end(row,force:false) }
            Button("Force Quit",role:.destructive) { model.end(row,force:true) }
            Button("Cancel",role:.cancel) {}
        } message: { row in
            Text("This affects PID \(row.job.pid). Force quitting can lose unsaved changes.")
        }
        .alert("Unable to end task", isPresented: Binding(get:{ model.error != nil },set:{ _ in model.error = nil })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }
}

struct Inspector: View {
    let row: Row
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(row.name).font(.title2.bold())
            LabeledContent("Process ID",value:String(row.job.pid))
            LabeledContent("Parent ID",value:String(row.job.parent))
            LabeledContent("User",value:getpwuid(row.job.uid).map { String(cString:$0.pointee.pw_name) } ?? String(row.job.uid))
            LabeledContent("Threads",value:row.job.threads > 0 ? String(row.job.threads) : "—")
            Divider()
            Text("Executable").foregroundStyle(.secondary)
            Text(path).textSelection(.enabled)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width:420)
    }
    var path: String {
        var buf = [CChar](repeating:0,count:4096)
        executable(row.job.pid,&buf)
        return buf[0] == 0 ? "Unavailable" : buf.withUnsafeBufferPointer { String(cString:$0.baseAddress!) }
    }
}

private struct ProcessSearch: NSViewRepresentable {
    var model:Monitor
    @MainActor final class Delegate:NSObject,NSTextFieldDelegate {
        let model:Monitor
        init(_ model:Monitor) { self.model = model }
        func controlTextDidChange(_ note:Notification) {
            if let field = note.object as? NSTextField { model.query = field.stringValue }
        }
    }
    func makeCoordinator() -> Delegate { Delegate(model) }
    func makeNSView(context:Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = "Name or PID"
        field.isBezeled = false
        field.drawsBackground = false
        field.usesSingleLineMode = true
        field.focusRingType = .none
        field.font = .systemFont(ofSize:13)
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return field
    }
    func updateNSView(_ field:NSTextField,context:Context) {
        if field.stringValue != model.query { field.stringValue = model.query }
        if model.find {
            Task { @MainActor in
                for _ in 0..<15 where field.window == nil { try? await Task.sleep(for:.milliseconds(20)) }
                guard model.find, let window = field.window else { return }
                window.makeFirstResponder(field)
                field.selectText(nil)
                model.find = false
            }
        }
    }
}
