import SwiftUI

extension Row {
    var pid: Int32 { job.pid }
    var threadCount: Int32 { job.threads }
}

struct Processes: View {
    @Bindable var model: Monitor

    var sections: [[Row]] {
        var result = [[Row]](repeating:[],count:3)
        let query = model.query.trimmingCharacters(in:.whitespaces)
        for row in model.rows.sorted(using:model.order) {
            let match = row.matches(query)
            let children = row.children.filter { match || $0.matches(query) }
            if !match && children.isEmpty { continue }
            let index = !model.groups || model.icons[row.pid] != nil ? 0 : row.job.uid == getuid() ? 1 : 2
            result[index].append(row)
            if !query.isEmpty || model.expanded.contains(row.id) {
                result[index].append(contentsOf: children.sorted(using:model.order))
            }
        }
        return result
    }
    var body: some View {
        let lists = sections
        let s = model.sample
        Table(of: Row.self, selection:$model.selection, sortOrder:$model.order) {
            TableColumn("Name",value:\.name) { row in
                HStack(spacing:6) {
                    if !row.children.isEmpty {
                        Button {
                            if !model.expanded.insert(row.id).inserted { model.expanded.remove(row.id) }
                        } label: {
                            Image(systemName:model.expanded.contains(row.id) || !model.query.isEmpty ? "chevron.down" : "chevron.right")
                                .font(.caption.bold()).frame(width:12,height:22).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Toggle helpers")
                    } else { Color.clear.frame(width:12,height:1) }
                    if let icon = model.icons[row.pid] {
                        Image(nsImage:icon).resizable().frame(width:20,height:20)
                    } else {
                        Image(systemName:row.job.uid == getuid() ? "app.dashed" : "gearshape")
                            .foregroundStyle(.secondary).frame(width:20)
                            .padding(.leading, model.icons[row.job.parent] == nil ? 0 : 15)
                    }
                    Text(row.name).lineLimit(1).help(row.name)
                    if !row.children.isEmpty { Text("· \(row.children.count + 1)").foregroundStyle(.secondary) }
                }.frame(height:26)
            }.width(min:185,ideal:275)
            TableColumn("PID",value:\.pid) { Text(String($0.pid)).foregroundStyle(.secondary) }.width(58)
            TableColumn("CPU  \(percent(s.cpu))",value:\.cpu) { row in
                heat(percent(row.cpu),row.cpu/15,.blue)
            }.width(min:88,ideal:105)
            TableColumn("Memory  \(percent(s.machine.used/ram*100))",value:\.memory) { row in
                heat(bytes(row.memory),row.memory/ram*10,.purple)
            }.width(min:110,ideal:130)
            TableColumn("Disk",value:\.disk) { row in
                heat(speed(row.disk),row.disk/1e7,.orange)
            }.width(min:84,ideal:105)
            if model.network {
                TableColumn("Network",value:\.network) { row in
                    heat(speed(row.network),row.network/1e6,.teal)
                }.width(min:88,ideal:104)
            }
            TableColumn("Threads",value:\.threadCount) { row in
                Text(row.threadCount > 0 ? String(row.threadCount) : "—").monospacedDigit()
            }.width(70)
        } rows: {
            ForEach(0..<3,id:\.self) { i in
                if !lists[i].isEmpty {
                    Section(model.groups ? ["Apps","Background processes","System processes"][i] : "All processes") {
                        ForEach(lists[i]) { row in TableRow(row) }
                    }
                }
            }
        }
        .contextMenu(forSelectionType:Identity.self) { ids in
            if let id = ids.first, let row = lists.lazy.flatMap({$0}).first(where:{$0.id == id}) {
                Button("Inspect") { model.details = row }
                Button("Copy PID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(row.pid),forType:.string)
                }
                Divider()
                Button("End Task…",role:.destructive) { model.pending = row }.disabled(!row.canStop)
            }
        } primaryAction: { _ in model.details = model.selected }
        .overlay {
            if lists.allSatisfy(\.isEmpty) && !model.query.isEmpty { ContentUnavailableView.search(text:model.query) }
        }
        .onChange(of:model.query) { model.selection = nil }
    }

    func heat(_ text:String,_ value:Double,_ color:Color) -> some View {
        Text(text).monospacedDigit().lineLimit(1).frame(maxWidth:.infinity,alignment:.trailing)
            .padding(.horizontal,5).frame(height:26)
            .background(color.opacity(value > 0 ? 0.035 + 0.32 * sqrt(min(1,value)) : 0),in:.rect(cornerRadius:5))
    }
}
