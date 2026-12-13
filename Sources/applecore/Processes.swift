import SwiftUI

private enum Entry {
    case heading(String)
    case job(Row, Bool)
    var row:Row? {
        if case .job(let row,_) = self { return row }
        return nil
    }
}

private final class ProcessTable: NSTableView {
    private var lastWidth:CGFloat = 0
    override func layout() {
        super.layout()
        guard let scroll = enclosingScrollView,let name = tableColumns.first(where:{$0.identifier.rawValue == "Name"}) else { return }
        let width = scroll.contentSize.width
        guard width > 0, width != lastWidth else { return }
        lastWidth = width
        let other = tableColumns.filter { !$0.isHidden && $0 !== name }.reduce(0.0) { $0 + $1.width + intercellSpacing.width }
        name.width = max(name.minWidth,width-other-intercellSpacing.width-2)
    }
    func refit() { lastWidth = 0; needsLayout = true }

    override func menu(for event:NSEvent) -> NSMenu? {
        let index = row(at:convert(event.locationInWindow,from:nil))
        guard index >= 0, delegate?.tableView?(self,shouldSelectRow:index) == true else { return nil }
        selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
        return super.menu(for:event)
    }
}

private final class Cell: NSTableCellView {
    let label = NSTextField(labelWithString:"")
    var previous:Identity?
    let icon = NSImageView()
    let disclosure = NSButton()
    var action:(() -> Void)?
    var heat:CGFloat = 0
    var tint = NSColor.systemBlue
    var indent:CGFloat = 0
    var numeric = false
    override init(frame:NSRect) {
        super.init(frame:frame)
        label.lineBreakMode = .byTruncatingTail
        disclosure.isBordered = false
        disclosure.target = self
        disclosure.action = #selector(toggle)
        disclosure.contentTintColor = .secondaryLabelColor
        addSubview(label)

        textField = label

    }
    required init?(coder:NSCoder) { fatalError() }
    @objc func toggle() { action?() }
    override func layout() {
        super.layout()
        if !disclosure.isHidden { disclosure.frame = NSRect(x:0,y:bounds.midY-11,width:18,height:22) }
        if !icon.isHidden { icon.frame = NSRect(x:20+indent,y:bounds.midY-11,width:22,height:22) }
        let x = numeric ? 0 : icon.isHidden ? 6 : 50+indent
        label.frame = NSRect(x:x,y:round(bounds.midY-label.intrinsicContentSize.height/2),
                             width:max(0,bounds.width-x-7),height:label.intrinsicContentSize.height)
    }
    override func draw(_ rect:NSRect) {
        if heat > 0 && backgroundStyle != .emphasized {
            tint.withAlphaComponent(0.07 + 0.16*heat).setFill()
            NSBezierPath(roundedRect:NSRect(x:0,y:bounds.midY-12,width:bounds.width,height:24),xRadius:6,yRadius:6).fill()
        }
        super.draw(rect)
    }
}

struct Processes:NSViewRepresentable {
    var model:Monitor
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context:Context) -> NSScrollView {
        let scroll = NSScrollView()
        let table = context.coordinator.table
        table.frame = NSRect(x:0,y:0,width:850,height:500)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }
    func updateNSView(_ view:NSScrollView, context:Context) {
        context.coordinator.refresh()
    }

    @MainActor final class Coordinator:NSObject,NSTableViewDelegate,NSTableViewDataSource {
        let model:Monitor
        fileprivate let table = ProcessTable()
        private var entries = [Entry]()
        private var updating = false
        private var stamp = ""
        private var structure = [Int]()
        private let networkColumn = NSTableColumn(identifier:.init("Network"))
        private let endItem = NSMenuItem(title:"End Task…",action:#selector(end),keyEquivalent:"")
        init(_ model:Monitor) {
            self.model = model
            super.init()
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            table.style = .fullWidth
            table.intercellSpacing = NSSize(width:8,height:1)
            table.usesAlternatingRowBackgroundColors = false
            table.floatsGroupRows = true
            table.allowsColumnReordering = true
            table.allowsMultipleSelection = false
            table.rowSizeStyle = .custom
            table.rowHeight = 34
            for (name,width) in [("Name",285),("PID",66),("CPU",103),("Memory",131),("Disk",106),("Network",100),("Threads",74)] {
                let column = name == "Network" ? networkColumn : NSTableColumn(identifier:.init(name))
                column.title = name
                column.minWidth = name == "Name" ? 185 : CGFloat(width)-12
                column.width = CGFloat(width)
                column.resizingMask = name == "Name" ? [.userResizingMask,.autoresizingMask] : .userResizingMask
                column.headerCell.alignment = name == "Name" ? .left : .right
                column.sortDescriptorPrototype = NSSortDescriptor(key:name,ascending:name == "Name")
                table.addTableColumn(column)
            }
            networkColumn.isHidden = !model.network
            table.columnAutoresizingStyle = .noColumnAutoresizing
            table.sortDescriptors = [NSSortDescriptor(key:model.sortKey,ascending:model.ascending)]
            table.target = self
            table.doubleAction = #selector(inspect)
            table.delegate = self
            table.dataSource = self
            let menu = NSMenu()
            menu.autoenablesItems = false
            for item in [NSMenuItem(title:"Inspect",action:#selector(inspect),keyEquivalent:""),
                         NSMenuItem(title:"Copy PID",action:#selector(copyPID),keyEquivalent:""),
                         NSMenuItem.separator(),endItem] {
                item.target = self
                menu.addItem(item)
            }
            table.menu = menu
        }

        @objc func inspect() { model.details = model.selected }
        @objc func end() { model.pending = model.selected }
        @objc func copyPID() {
            guard let pid = model.selection?.pid else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(pid),forType:.string)
        }
        func numberOfRows(in tableView:NSTableView) -> Int { entries.count }
        func tableView(_ tableView:NSTableView,isGroupRow row:Int) -> Bool {
            entries.indices.contains(row) && entries[row].row == nil
        }
        func tableView(_ tableView:NSTableView,shouldSelectRow row:Int) -> Bool {
            entries.indices.contains(row) && entries[row].row != nil
        }
        func tableView(_ tableView:NSTableView, heightOfRow row:Int) -> CGFloat {
            guard entries.indices.contains(row),let item = entries[row].row else { return 36 }
            return model.icons[item.job.pid] == nil ? 30 : 38
        }
        func tableViewSelectionDidChange(_ notification:Notification) {
            guard !updating else { return }
            let row = entries.indices.contains(table.selectedRow) ? entries[table.selectedRow].row : nil
            model.selection = row?.id
            endItem.isEnabled = row?.canStop == true
        }
        func tableView(_ tableView:NSTableView, sortDescriptorsDidChange old:[NSSortDescriptor]) {
            guard let descriptor = table.sortDescriptors.first,let key = descriptor.key else { return }
            model.sortKey = key
            model.ascending = descriptor.ascending
            refresh()
        }

        func refresh() {
            guard !updating else { return }
            updating = true
            defer { updating = false }
            let s = model.sample
            let current = "\(s.time)|\(model.query)|\(model.sortKey)|\(model.ascending)|\(model.groups)|\(model.network)|\(model.expanded.hashValue)|\(model.icons.count)"
            guard stamp != current else { return }
            stamp = current
            if networkColumn.isHidden == model.network {
                networkColumn.isHidden = !model.network
                table.refit()
            }
            for column in table.tableColumns {
                switch column.identifier.rawValue {
                case "CPU": column.title = "CPU  " + percent(s.cpu)
                case "Memory": column.title = "Memory  " + percent(s.machine.used/ram*100)
                default: break
                }
            }
            let query = model.query.trimmingCharacters(in:.whitespaces)
            let expanded = model.expanded, icons = model.icons
            let ascending = model.ascending, key = model.sortKey
            func before(_ a:Row,_ b:Row) -> Bool {
                let delta:Double
                switch key {
                case "Name": delta = Double(a.name.localizedCaseInsensitiveCompare(b.name).rawValue)
                case "PID": delta = Double(a.job.pid-b.job.pid)
                case "Memory": delta = a.memory-b.memory
                case "Disk": delta = a.disk-b.disk
                case "Network": delta = a.network-b.network
                case "Threads": delta = Double(a.job.threads-b.job.threads)
                default: delta = a.cpu-b.cpu
                }
                return delta == 0 ? a.job.pid < b.job.pid : ascending ? delta < 0 : delta > 0
            }
            let groups = model.groups, uid = getuid()
            var lists = [[Entry]](repeating:[],count:3)
            var counts = [0,0,0]
            for row in model.rows.sorted(by:before) {
                let match = row.matches(query)
                let helpers = row.children.filter { match || $0.matches(query) }
                if !match && helpers.isEmpty { continue }
                let index = !groups || icons[row.job.pid] != nil ? 0 : row.job.uid == uid ? 1 : 2
                counts[index] += 1
                lists[index].append(.job(row,false))
                if !query.isEmpty || expanded.contains(row.id) {
                    lists[index] += helpers.sorted(by:before).map { .job($0,true) }
                }
            }
            var next = [Entry]()
            for i in lists.indices where counts[i] > 0 {
                let title = groups ? ["Apps","Background processes","System processes"][i] : "All processes"
                next.append(.heading("\(title)   ·   \(counts[i])"))
                next += lists[i]
            }
            if next.isEmpty { next = [.heading(query.isEmpty ? "Loading…" : "No matching processes")] }
            let selection = model.selection
            let shape = next.map { entry -> Int in
                guard let row = entry.row else { return 0 }
                return icons[row.job.pid] == nil ? 1 : 2
            }
            entries = next
            if shape != structure {
                structure = shape
                table.reloadData()
            } else {
                let range = table.rows(in:table.visibleRect)
                for r in range.location..<NSMaxRange(range) where entries.indices.contains(r) {
                    for (c,column) in table.tableColumns.enumerated() where !column.isHidden {
                        guard let cell = table.view(atColumn:c,row:r,makeIfNecessary:false) as? Cell else { continue }
                        configure(cell,entry:entries[r],key:column.identifier.rawValue)
                    }
                }
            }
            if let selection, let index = entries.firstIndex(where:{$0.row?.id == selection}) {
                if table.selectedRow != index { table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false) }
            } else {
                if table.selectedRow != -1 { table.deselectAll(nil) }
                if let selection {
                    Task { @MainActor in if model.selection == selection { model.selection = nil } }
                }
            }
        }

        func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row index:Int) -> NSView? {
            guard entries.indices.contains(index) else { return nil }
            let entry = entries[index]
            let key = entry.row == nil ? "Group" : column?.identifier.rawValue ?? "Name"
            let id = NSUserInterfaceItemIdentifier(key)
            let cell = table.makeView(withIdentifier:id,owner:nil) as? Cell ?? Cell(frame:.zero)
            cell.identifier = id
            configure(cell,entry:entry,key:key)
            return cell
        }

        private func configure(_ cell:Cell,entry:Entry,key:String) {
            if case .job(let row,_) = entry, cell.previous == row.id {
                let value:String
                switch key {
                case "PID": return
                case "CPU": value = percent(row.cpu)
                case "Memory": value = bytes(row.memory)
                case "Disk": value = speed(row.disk)
                case "Network": value = speed(row.network)
                case "Threads": value = row.job.threads > 0 ? String(row.job.threads) : "—"
                default: value = ""
                }
                if cell.label.stringValue == value { return }
            }
            cell.previous = entry.row?.id
            cell.icon.isHidden = key != "Name"
            cell.disclosure.isHidden = true
            cell.numeric = key != "Name" && key != "Group"
            cell.label.alignment = cell.numeric ? .right : .left
            cell.label.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
            cell.label.textColor = .labelColor
            cell.heat = 0
            cell.action = nil
            cell.needsLayout = true
            cell.needsDisplay = true
            switch entry {
            case .heading(let title):
                cell.label.stringValue = title
                cell.label.textColor = .secondaryLabelColor
                cell.label.font = .systemFont(ofSize:12,weight:.semibold)
            case .job(let row,let child):
                let job = row.job
                switch key {
                case "Name":
                    if cell.icon.superview == nil { cell.addSubview(cell.icon) }
                    let icon = model.icons[job.pid]
                    cell.indent = child ? 24 : 0
                    cell.label.font = .systemFont(ofSize:13,weight:icon == nil ? .regular : .medium)
                    cell.label.stringValue = row.name + (row.children.isEmpty ? "" : "  (\(row.children.count+1))")
                    cell.toolTip = row.name
                    cell.icon.image = icon ?? NSImage(systemSymbolName:child ? "arrow.turn.down.right" : job.uid == getuid() ? "gearshape.2" : "shield",accessibilityDescription:nil)
                    cell.icon.contentTintColor = icon == nil ? .tertiaryLabelColor : nil
                    if !row.children.isEmpty {
                        let open = model.expanded.contains(row.id) || !model.query.isEmpty
                        if cell.disclosure.superview == nil { cell.addSubview(cell.disclosure) }
                        cell.disclosure.isHidden = false
                        cell.disclosure.image = NSImage(systemSymbolName:open ? "chevron.down" : "chevron.right",accessibilityDescription:"Toggle helpers")
                        cell.disclosure.isEnabled = model.query.isEmpty
                        let identity = row.id
                        cell.action = { [weak model] in
                            guard let model else { return }
                            if !model.expanded.insert(identity).inserted { model.expanded.remove(identity) }
                        }
                    }
                case "PID":
                    cell.label.stringValue = String(job.pid)
                    cell.label.textColor = .secondaryLabelColor
                case "CPU":
                    cell.label.stringValue = percent(row.cpu)
                    cell.heat = row.cpu >= 0.5 ? min(1,sqrt(row.cpu/15)) : 0
                    cell.tint = .systemBlue
                case "Memory":
                    cell.label.stringValue = bytes(row.memory)
                    cell.heat = row.memory > ram*0.025 ? min(1,row.memory/ram*6) : 0
                    cell.tint = .systemPurple
                case "Disk","Network":
                    let value = key == "Disk" ? row.disk : row.network
                    cell.label.stringValue = speed(value)
                    cell.heat = value > 500000 ? min(1,value/1e7) : 0
                    cell.tint = key == "Disk" ? .systemOrange : .systemTeal
                default:
                    cell.label.stringValue = job.threads > 0 ? String(job.threads) : "—"
                    cell.label.textColor = .secondaryLabelColor
                }
            }
        }
    }
}
