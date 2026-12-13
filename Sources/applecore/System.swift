import SwiftUI
import SystemConfiguration

struct Hardware: Sendable {
    var model = setting("hw.model")
    var title = "Mac"
    var sections = [SectionInfo]()
    struct SectionInfo: Identifiable {
        let id: String
        let icon: String
        let fields: [(String,String)]
    }

    static func read() -> Hardware {
        typealias Object = [String:Any]
        var result = Hardware()
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath:"/usr/sbin/system_profiler")
        process.arguments = ["SPHardwareDataType","SPMemoryDataType","SPDisplaysDataType","SPNVMeDataType","-json"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        var data = [String:[Object]]()
        if (try? process.run()) != nil {
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            data = (try? JSONSerialization.jsonObject(with:bytes) as? [String:[Object]]) ?? [:]
        }
        let hw = data["SPHardwareDataType"]?.first ?? [:]
        let mem = data["SPMemoryDataType"]?.first ?? [:]
        let gpu = data["SPDisplaysDataType"]?.first ?? [:]
        result.title = hw["machine_name"] as? String ?? "Mac"
        func add(_ title:String,_ symbol:String,_ fields:[(String,String?)]) {
            result.sections.append(SectionInfo(id:title,icon:symbol,fields:fields.compactMap { key, val in
                guard let val, !val.isEmpty else { return nil }
                return (key,val)
            }))
        }
        add("Hardware","desktopcomputer",[
            ("Manufacturer","Apple"),("Model",result.model),("Part number",hw["model_number"] as? String),
            ("macOS",ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of:"Version ",with:"")),
            ("Firmware",hw["boot_rom_version"] as? String)])
        var cpu:[(String,String?)] = [("Chip",setting("machdep.cpu.brand_string")),("Logical cores",String(cores))]
        for i in 0..<8 {
            let name = setting("hw.perflevel\(i).name")
            if name == "—" { break }
            cpu.append((name + " cores",setting("hw.perflevel\(i).logicalcpu")))
        }
        add("Processor","cpu",cpu)
        add("Unified memory","memorychip",[
            ("Capacity",bytes(ram)),("Type",mem["dimm_type"] as? String),("Manufacturer",mem["dimm_manufacturer"] as? String),
            ("Speed",mem["dimm_speed"] as? String ?? "Not reported")])
        add("Graphics","square.3.layers.3d",[
            ("GPU",gpu["sppci_model"] as? String),("Cores",gpu["sppci_cores"] as? String),
            ("Metal",(gpu["spdisplays_mtlgpufamilysupport"] as? String)?.replacingOccurrences(of:"spdisplays_metal",with:"")),
            ("Memory","Shared")])
        for (i,d) in ((gpu["spdisplays_ndrvs"] as? [Object]) ?? []).enumerated() {
            add("Display \(i+1)","display",[("Resolution",d["_spdisplays_pixels"] as? String),
                ("Refresh rate",d["spdisplays_refresh_rate"] as? String),
                ("Type",(d["spdisplays_display_type"] as? String)?.replacingOccurrences(of:"spdisplays_",with:"").replacingOccurrences(of:"_",with:" "))])
        }
        let drives = data["SPNVMeDataType"]?.flatMap { $0["_items"] as? [Object] ?? [] } ?? []
        for (i,d) in drives.enumerated() {
            add("Storage \(i+1)","internaldrive",[("Model",d["device_model"] as? String),("Capacity",d["size"] as? String),
                ("Interface","NVMe"),("Firmware",d["device_revision"] as? String)])
        }
        let adapters = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        let ports:[(String,String?)] = adapters.compactMap { item in
            guard let name = SCNetworkInterfaceGetBSDName(item) as String?, name.hasPrefix("en") else { return nil }
            return (name,SCNetworkInterfaceGetLocalizedDisplayName(item) as String?)
        }
        if !ports.isEmpty { add("Network interfaces","network",ports) }
        return result
    }
}

struct SystemPage: View {
    var model:Monitor
    var body:some View {
        ScrollView {
            if let info = model.hardware {
                VStack(spacing:20) {
                    HStack(spacing:18) {
                        Image(systemName:info.title.contains("Book") ? "laptopcomputer" : "desktopcomputer")
                            .font(.system(size:52,weight:.light)).foregroundStyle(Color.accentColor.gradient)
                        VStack(alignment:.leading,spacing:4) {
                            Text(info.title).font(.largeTitle.bold())
                            Text(setting("machdep.cpu.brand_string") + "  ·  " + bytes(ram)).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }.padding(.vertical,8)
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:295),spacing:16,alignment:.top)],spacing:16) {
                        ForEach(info.sections) { section in
                            VStack(alignment:.leading,spacing:12) {
                                Label(section.id,systemImage:section.icon).font(.headline).foregroundStyle(.primary,.tint)
                                Divider()
                                ForEach(section.fields.indices,id:\.self) { i in
                                    let field = section.fields[i]
                                    LabeledContent(field.0) {
                                        Text(field.1).textSelection(.enabled).multilineTextAlignment(.trailing)
                                    }
                                }
                            }.padding(17).background(.quaternary.opacity(0.45),in:.rect(cornerRadius:16))
                        }
                    }
                }.padding(25)
            } else { ProgressView("Reading hardware…").padding(60) }
        }.task {
            guard model.hardware == nil else { return }
            var info = await Task.detached(priority:.utility) { Hardware.read() }.value
            let screens = NSScreen.screens
            for (i,screen) in screens.enumerated() {
                if let index = info.sections.firstIndex(where:{ $0.id == "Display \(i+1)" }) {
                    let section = info.sections[index]
                    info.sections[index] = .init(id:section.id,icon:section.icon,fields:section.fields + [("Maximum refresh","\(screen.maximumFramesPerSecond) Hz")])
                }
            }
            model.hardware = info
        }
    }
}
