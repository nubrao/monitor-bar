import AppKit
import Darwin
import ServiceManagement
import SwiftUI

// MARK: - Formatação

enum Fmt {
    private static let decimal: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "pt_BR")
        f.numberStyle = .decimal
        f.minimumFractionDigits = 1
        f.maximumFractionDigits = 1
        return f
    }()

    static func one(_ v: Double) -> String {
        decimal.string(from: NSNumber(value: v)) ?? String(format: "%.1f", v)
    }

    static func bytes(_ b: UInt64) -> String {
        let v = Double(b)
        if v >= 1_073_741_824 { return "\(one(v / 1_073_741_824)) GB" }
        if v >= 1_048_576 { return "\(Int((v / 1_048_576).rounded())) MB" }
        if v >= 1024 { return "\(Int((v / 1024).rounded())) KB" }
        return "\(b) B"
    }

    static func percent(_ v: Double) -> String {
        v < 10 ? "\(one(v))%" : "\(Int(v.rounded()))%"
    }

    static func duration(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        let d = m / 1440, h = (m % 1440) / 60, mm = m % 60
        if d > 0 { return "\(d) d \(h) h" }
        if h > 0 { return "\(h) h \(mm) min" }
        return "\(mm) min"
    }
}

// MARK: - Sistema (APIs do kernel, barato)

struct SystemSnapshot {
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var memTotal: UInt64 = 0
    var memApp: UInt64 = 0
    var memWired: UInt64 = 0
    var memCompressed: UInt64 = 0
    var memCached: UInt64 = 0
    var memFree: UInt64 = 0
    var swapTotal: UInt64 = 0
    var swapUsed: UInt64 = 0
    var pressure: Int32 = 1
    var load: [Double] = [0, 0, 0]
    var uptime: TimeInterval = 0

    var cpu: Double { cpuUser + cpuSystem }
    var memUsed: UInt64 { memApp + memWired + memCompressed }
    var memPercent: Double { memTotal == 0 ? 0 : Double(memUsed) / Double(memTotal) * 100 }
}

final class SystemSampler {
    private let host = mach_host_self()
    private let pageSize = UInt64(vm_kernel_page_size)
    private var prevTicks: [UInt64]?
    let memTotal: UInt64 = SystemSampler.sysctlValue("hw.memsize") ?? 0
    let cores: Int = ProcessInfo.processInfo.activeProcessorCount

    static func sysctlValue<T>(_ name: String) -> T? {
        var size = MemoryLayout<T>.size
        let ptr = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { ptr.deallocate() }
        guard sysctlbyname(name, ptr, &size, nil, 0) == 0 else { return nil }
        return ptr.pointee
    }

    func sample() -> SystemSnapshot {
        var s = SystemSnapshot()
        s.memTotal = memTotal

        var cpuInfo = host_cpu_load_info()
        var cpuCount = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let cpuKr = withUnsafeMutablePointer(to: &cpuInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cpuCount)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &cpuCount)
            }
        }
        if cpuKr == KERN_SUCCESS {
            let t = cpuInfo.cpu_ticks
            let cur = [UInt64(t.0), UInt64(t.1), UInt64(t.2), UInt64(t.3)]
            if let p = prevTicks {
                let d = zip(cur, p).map { Double($0 &- $1) }
                let total = d.reduce(0, +)
                if total > 0 {
                    s.cpuUser = (d[0] + d[3]) / total * 100
                    s.cpuSystem = d[1] / total * 100
                }
            }
            prevTicks = cur
        }

        var vm = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let vmKr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &vmCount)
            }
        }
        if vmKr == KERN_SUCCESS {
            let internalPages = UInt64(vm.internal_page_count)
            let purgeable = UInt64(vm.purgeable_count)
            s.memApp = (internalPages > purgeable ? internalPages - purgeable : 0) * pageSize
            s.memWired = UInt64(vm.wire_count) * pageSize
            s.memCompressed = UInt64(vm.compressor_page_count) * pageSize
            s.memCached = (UInt64(vm.external_page_count) + purgeable) * pageSize
            s.memFree = UInt64(vm.free_count) * pageSize
        }

        if let swap: xsw_usage = Self.sysctlValue("vm.swapusage") {
            s.swapTotal = swap.xsu_total
            s.swapUsed = swap.xsu_used
        }
        if let level: Int32 = Self.sysctlValue("kern.memorystatus_vm_pressure_level") {
            s.pressure = level
        }
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 { s.load = loads }
        if let boot: timeval = Self.sysctlValue("kern.boottime") {
            s.uptime = Date().timeIntervalSince1970 - Double(boot.tv_sec)
        }
        return s
    }
}

// MARK: - Processos (via /usr/bin/top, que lê também os de root)

struct RawProcess {
    let pid: Int32
    let cpu: Double
    let mem: UInt64
    let user: String
    let name: String
    let group: String
    let bundlePath: String?
}

enum ProcessSampler {
    static func sample() -> [RawProcess] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        task.arguments = ["-l", "2", "-s", "1", "-stats", "pid,cpu,mem,user,command"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let ownTop = task.processIdentifier

        guard let text = String(data: data, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let header = lines.lastIndex(where: { $0.hasPrefix("PID") }) else { return [] }

        var result: [RawProcess] = []
        for line in lines[(header + 1)...] {
            let cols = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard cols.count == 5, let pid = Int32(cols[0]), pid != ownTop else { continue }
            let cpu = Double(cols[1]) ?? 0
            let mem = parseMem(cols[2])
            let fallback = String(cols[4]).trimmingCharacters(in: .whitespaces)
            let (name, group, bundle) = describe(pid: pid, fallback: fallback)
            result.append(RawProcess(pid: pid, cpu: cpu, mem: mem, user: String(cols[3]),
                                     name: name, group: group, bundlePath: bundle))
        }
        return result
    }

    static func parseMem(_ raw: Substring) -> UInt64 {
        var s = String(raw)
        while let last = s.last, last == "+" || last == "-" { s.removeLast() }
        guard let unit = s.last else { return 0 }
        let number = Double(s.dropLast()) ?? 0
        switch unit {
        case "B": return UInt64(number)
        case "K": return UInt64(number * 1024)
        case "M": return UInt64(number * 1_048_576)
        case "G": return UInt64(number * 1_073_741_824)
        case "T": return UInt64(number * 1_099_511_627_776)
        default: return UInt64(Double(s) ?? 0)
        }
    }

    static func describe(pid: Int32, fallback: String) -> (String, String, String?) {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return (fallback, fallback, nil) }
        let path = String(cString: buf)
        let exe = (path as NSString).lastPathComponent

        if path.contains("/.local/share/claude/") || path.contains("/ClaudeCode.app/") || path.hasSuffix("/.local/bin/claude") {
            return ("Claude Code (\(fallback))", "Claude Code", nil)
        }
        if let range = path.range(of: ".app/") {
            let bundle = String(path[..<range.lowerBound]) + ".app"
            let appName = ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
            if path.hasPrefix("/Library/"), let vendor = vendor(of: path) {
                return (exe, vendor, nil)
            }
            return (exe, appName, bundle)
        }
        if path.hasPrefix("/Library/"), let vendor = vendor(of: path) {
            return (exe, vendor, nil)
        }
        return (exe, exe, nil)
    }

    private static func vendor(of path: String) -> String? {
        let parts = path.split(separator: "/")
        guard parts.count > 2 else { return nil }
        let v = String(parts[1])
        let ignored: Set<String> = ["Apple", "Application Support", "Developer", "Frameworks", "PrivilegedHelperTools", "Extensions", "Audio"]
        return ignored.contains(v) ? nil : v
    }
}

// MARK: - Modelo

enum SortKey: String, CaseIterable { case cpu, mem }

struct ProcessRow: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let cpu: Double
    let mem: UInt64
    let pids: [Int32]
    let bundlePath: String?
    let isProtected: Bool
}

@MainActor
final class Model: ObservableObject {
    @Published var system = SystemSnapshot()
    @Published var rows: [ProcessRow] = []
    @Published var sortKey: SortKey = .mem { didSet { rebuild() } }
    @Published var grouped = true { didSet { selectedID = nil; confirmForce = nil; rebuild() } }
    @Published var selectedID: String? { didSet { if oldValue != selectedID { confirmForce = nil } } }
    @Published var confirmForce: Bool?
    @Published var message: String?
    @Published var loading = false
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    let sampler = SystemSampler()
    private var raw: [RawProcess] = []
    private var loop: Task<Void, Never>?

    static let protectedNames: Set<String> = ["kernel_task", "launchd", "WindowServer", "loginwindow", "MonitorBar"]

    var selectedRow: ProcessRow? { rows.first { $0.id == selectedID } }

    func tickSystem() { system = sampler.sample() }

    func startProcessLoop() {
        guard loop == nil else { return }
        loading = raw.isEmpty
        loop = Task { [weak self] in
            while !Task.isCancelled {
                let fresh = await Task.detached(priority: .utility) { ProcessSampler.sample() }.value
                guard let self, !Task.isCancelled else { return }
                self.raw = fresh
                self.loading = false
                self.rebuild()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    func loadOnce() {
        raw = ProcessSampler.sample()
        loading = false
        rebuild()
    }

    func stopProcessLoop() {
        loop?.cancel()
        loop = nil
        confirmForce = nil
    }

    private func rebuild() {
        let me = getpid()
        var built: [ProcessRow]
        if grouped {
            let groups = Dictionary(grouping: raw, by: \.group)
            built = groups.map { key, items in
                let pids = items.map(\.pid)
                let bundle = items.compactMap(\.bundlePath).first
                let prot = Self.protectedNames.contains(key) || pids.contains { $0 <= 1 || $0 == me }
                let sub = items.count == 1 ? "PID \(pids[0]) · \(items[0].user)" : "\(items.count) processos"
                return ProcessRow(id: "g:" + key, name: key, subtitle: sub,
                                  cpu: items.reduce(0) { $0 + $1.cpu },
                                  mem: items.reduce(0) { $0 + $1.mem },
                                  pids: pids, bundlePath: bundle, isProtected: prot)
            }
        } else {
            built = raw.map { p in
                let prot = Self.protectedNames.contains(p.name) || p.pid <= 1 || p.pid == me
                let sub = p.group == p.name ? "PID \(p.pid) · \(p.user)" : "\(p.group) · PID \(p.pid) · \(p.user)"
                return ProcessRow(id: "p:\(p.pid)", name: p.name, subtitle: sub, cpu: p.cpu, mem: p.mem,
                                  pids: [p.pid], bundlePath: nil, isProtected: prot)
            }
        }
        switch sortKey {
        case .cpu: built.sort { ($0.cpu, $0.mem) > ($1.cpu, $1.mem) }
        case .mem: built.sort { ($0.mem, $0.cpu) > ($1.mem, $1.cpu) }
        }
        rows = Array(built.prefix(40))
        if let id = selectedID, !rows.contains(where: { $0.id == id }), !raw.isEmpty {
            selectedID = nil
        }
    }

    func requestKill(force: Bool) {
        guard let row = selectedRow, !row.isProtected else { return }
        message = nil
        confirmForce = force
    }

    func cancelKill() { confirmForce = nil }

    func performKill() {
        guard let force = confirmForce, let row = selectedRow else { return }
        confirmForce = nil

        if let bundle = row.bundlePath,
           let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == bundle }) {
            let ok = force ? app.forceTerminate() : app.terminate()
            message = ok ? "Pedido de encerramento enviado para \(row.name)."
                         : "\(row.name) não aceitou o pedido de encerramento."
            selectedID = nil
            return
        }

        var failed = 0
        var denied = false
        for pid in row.pids where kill(pid, force ? SIGKILL : SIGTERM) != 0 {
            failed += 1
            if errno == EPERM { denied = true }
        }
        if failed == 0 {
            message = "\(force ? "SIGKILL" : "SIGTERM") enviado para \(row.name) (\(row.pids.count) processo\(row.pids.count == 1 ? "" : "s"))."
            selectedID = nil
        } else if denied {
            message = "Sem permissão para encerrar \(row.name): é processo do sistema ou de outro usuário (root)."
        } else {
            message = "\(failed) de \(row.pids.count) processos de \(row.name) não puderam ser encerrados."
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            message = "Não foi possível alterar o início automático: \(error.localizedDescription)"
        }
        let status = SMAppService.mainApp.status
        if status == .requiresApproval {
            message = "Aprove o MonitorBar em Ajustes do Sistema › Geral › Itens de Início."
            SMAppService.openSystemSettingsLoginItems()
        }
        launchAtLogin = status == .enabled
    }
}

// MARK: - Ícone da barra de menus

enum StatusLabel {
    private enum Piece { case image(NSImage), text(String) }

    static func image(cpu: Double, mem: Double, alert: Bool) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        func symbol(_ name: String) -> NSImage {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage()
        }

        var pieces: [Piece] = []
        if alert { pieces.append(.image(symbol("exclamationmark.triangle.fill"))) }
        pieces += [.image(symbol("cpu")), .text("\(Int(cpu.rounded()))%"),
                   .image(symbol("memorychip")), .text("\(Int(mem.rounded()))%")]

        let numberWidth = ("100%" as NSString).size(withAttributes: attrs).width
        let height: CGFloat = 18
        let gap: CGFloat = 3
        let groupGap: CGFloat = 8

        func layout(draw: Bool) -> CGFloat {
            var x: CGFloat = 0
            for (i, piece) in pieces.enumerated() {
                switch piece {
                case .image(let img):
                    if draw {
                        img.draw(in: NSRect(x: x, y: (height - img.size.height) / 2,
                                            width: img.size.width, height: img.size.height))
                    }
                    x += img.size.width + gap
                case .text(let s):
                    let size = (s as NSString).size(withAttributes: attrs)
                    if draw {
                        (s as NSString).draw(at: NSPoint(x: x + numberWidth - size.width,
                                                         y: (height - size.height) / 2),
                                             withAttributes: attrs)
                    }
                    x += numberWidth + (i < pieces.count - 1 ? groupGap : 0)
                }
            }
            return x
        }

        let width = ceil(layout(draw: false))
        let result = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            _ = layout(draw: true)
            return true
        }
        result.isTemplate = true
        return result
    }
}

// MARK: - Interface

struct Bar: View {
    var value: Double
    var color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule().fill(color).frame(width: max(0, min(1, value)) * g.size.width)
            }
        }
        .frame(height: 7)
    }
}

struct StackedBar: View {
    var parts: [(Double, Color)]
    var body: some View {
        GeometryReader { g in
            HStack(spacing: 1) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    Rectangle().fill(part.1).frame(width: max(0, part.0) * g.size.width)
                }
                Spacer(minLength: 0)
            }
            .background(Color.secondary.opacity(0.2))
            .clipShape(Capsule())
        }
        .frame(height: 7)
    }
}

struct Legend: View {
    var color: Color
    var label: String
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }
}

struct SystemHeader: View {
    let s: SystemSnapshot
    let cores: Int

    var cpuColor: Color { s.cpu >= 85 ? .red : s.cpu >= 60 ? .orange : .green }
    var pressure: (String, Color) {
        switch s.pressure {
        case 4: return ("Crítica", .red)
        case 2: return ("Alta", .orange)
        default: return ("Normal", .green)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("CPU").font(.headline)
                Spacer()
                Text(Fmt.percent(s.cpu)).font(.headline).monospacedDigit()
            }
            Bar(value: s.cpu / 100, color: cpuColor)
            Text("usuário \(Fmt.percent(s.cpuUser)) · sistema \(Fmt.percent(s.cpuSystem)) · load \(s.load.map(Fmt.one).joined(separator: " / ")) em \(cores) núcleos")
                .font(.caption).foregroundStyle(.secondary)

            Divider().padding(.vertical, 2)

            HStack {
                Text("Memória").font(.headline)
                Text("pressão \(pressure.0)")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(pressure.1.opacity(0.2), in: Capsule())
                    .foregroundStyle(pressure.1)
                Spacer()
                Text("\(Fmt.bytes(s.memUsed)) de \(Fmt.bytes(s.memTotal))").font(.headline).monospacedDigit()
            }
            let total = Double(max(s.memTotal, 1))
            StackedBar(parts: [
                (Double(s.memApp) / total, .blue),
                (Double(s.memWired) / total, .orange),
                (Double(s.memCompressed) / total, .purple),
                (Double(s.memCached) / total, Color.gray.opacity(0.5)),
            ])
            HStack(spacing: 10) {
                Legend(color: .blue, label: "Apps \(Fmt.bytes(s.memApp))")
                Legend(color: .orange, label: "Fixa \(Fmt.bytes(s.memWired))")
                Legend(color: .purple, label: "Comprimida \(Fmt.bytes(s.memCompressed))")
                Legend(color: Color.gray.opacity(0.5), label: "Cache \(Fmt.bytes(s.memCached))")
            }
            .font(.caption).foregroundStyle(.secondary)

            HStack {
                Text("Swap").font(.subheadline.weight(.semibold))
                Spacer()
                if s.swapTotal == 0 {
                    Text("não está em uso").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("\(Fmt.bytes(s.swapUsed)) de \(Fmt.bytes(s.swapTotal))")
                        .font(.subheadline).monospacedDigit()
                        .foregroundStyle(Double(s.swapUsed) / Double(s.swapTotal) > 0.75 ? .red : .primary)
                }
            }
            if s.swapTotal > 0 {
                Bar(value: Double(s.swapUsed) / Double(s.swapTotal),
                    color: Double(s.swapUsed) / Double(s.swapTotal) > 0.75 ? .red : .teal)
            }
            Text("Livre \(Fmt.bytes(s.memFree)) · ligado há \(Fmt.duration(s.uptime))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ProcessList: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.grouped ? "App / grupo" : "Processo")
                Spacer()
                Text("CPU").frame(width: 56, alignment: .trailing)
                Text("Memória").frame(width: 74, alignment: .trailing)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.bottom, 4)

            if model.loading {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Coletando processos…").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(model.rows) { row in
                            let selected = row.id == model.selectedID
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        Text(row.name).lineLimit(1).truncationMode(.middle)
                                        if row.isProtected {
                                            Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(row.subtitle).font(.caption2).foregroundStyle(selected ? .white.opacity(0.8) : .secondary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(Fmt.percent(row.cpu)).monospacedDigit().frame(width: 56, alignment: .trailing)
                                    .foregroundStyle(selected ? .white : row.cpu >= 80 ? .red : .primary)
                                Text(Fmt.bytes(row.mem)).monospacedDigit().frame(width: 74, alignment: .trailing)
                                    .foregroundStyle(selected ? .white : row.mem >= 1_073_741_824 ? .orange : .primary)
                            }
                            .font(.callout)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .foregroundStyle(selected ? .white : .primary)
                            .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                            .onTapGesture { model.selectedID = selected ? nil : row.id }
                        }
                    }
                }
            }
        }
    }
}

struct PopoverView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SystemHeader(s: model.system, cores: model.sampler.cores)

            Divider()

            HStack {
                Picker("", selection: $model.sortKey) {
                    Text("Por CPU").tag(SortKey.cpu)
                    Text("Por memória").tag(SortKey.mem)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 190)
                Spacer()
                Toggle("Agrupar por app", isOn: $model.grouped).toggleStyle(.checkbox).font(.callout)
            }

            ProcessList(model: model).frame(maxHeight: .infinity)

            actionArea

            Divider()

            HStack {
                Button("Monitor de Atividade") {
                    NSWorkspace.shared.openApplication(
                        at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"),
                        configuration: NSWorkspace.OpenConfiguration())
                }
                Spacer()
                Toggle("Abrir ao iniciar", isOn: Binding(get: { model.launchAtLogin },
                                                          set: { model.setLaunchAtLogin($0) }))
                    .toggleStyle(.checkbox)
                Button("Sair") { NSApp.terminate(nil) }
            }
            .font(.callout)
        }
        .padding(14)
        .frame(width: 440, height: 640)
    }

    @ViewBuilder
    private var actionArea: some View {
        if let row = model.selectedRow {
            if let force = model.confirmForce {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(force ? "Forçar encerramento de \(row.name)? Dados não salvos se perdem."
                               : "Encerrar \(row.name)?")
                        .font(.callout).lineLimit(2)
                    Spacer()
                    Button("Cancelar") { model.cancelKill() }.keyboardShortcut(.cancelAction)
                    Button(force ? "Forçar" : "Encerrar", role: .destructive) { model.performKill() }
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                HStack {
                    Text(row.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if row.isProtected {
                        Text("processo do sistema").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("Encerrar") { model.requestKill(force: false) }
                        Button("Forçar") { model.requestKill(force: true) }
                    }
                }
            }
        } else {
            Text("Clique num processo para poder encerrá-lo.").font(.caption).foregroundStyle(.secondary)
        }
        if let msg = model.message {
            Text(msg).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var model: Model!
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            model = Model()
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem.button?.target = self
            statusItem.button?.action = #selector(toggle(_:))
            statusItem.button?.toolTip = "MonitorBar: CPU e memória"

            popover.behavior = .transient
            popover.animates = true
            popover.delegate = self
            popover.contentSize = NSSize(width: 440, height: 640)
            popover.contentViewController = NSHostingController(rootView: PopoverView(model: model))

            tick()
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    @MainActor private func tick() {
        model.tickSystem()
        let s = model.system
        statusItem.button?.image = StatusLabel.image(cpu: s.cpu, mem: s.memPercent,
                                                     alert: s.pressure >= 2 || s.cpu >= 90)
    }

    @objc private func toggle(_ sender: Any?) {
        MainActor.assumeIsolated {
            guard let button = statusItem.button else { return }
            if popover.isShown {
                popover.performClose(sender)
            } else {
                model.message = nil
                model.startProcessLoop()
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                NSApp.activate(ignoringOtherApps: true)
                popover.contentViewController?.view.window?.makeKey()
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated { model.stopProcessLoop() }
    }
}

if CommandLine.arguments.contains("--dump") {
    let sampler = SystemSampler()
    _ = sampler.sample()
    Thread.sleep(forTimeInterval: 1)
    let s = sampler.sample()
    print("cpu \(Fmt.percent(s.cpu)) (usuário \(Fmt.percent(s.cpuUser)), sistema \(Fmt.percent(s.cpuSystem)))")
    print("mem \(Fmt.bytes(s.memUsed)) de \(Fmt.bytes(s.memTotal)) = \(Fmt.percent(s.memPercent)) | apps \(Fmt.bytes(s.memApp)) fixa \(Fmt.bytes(s.memWired)) comprimida \(Fmt.bytes(s.memCompressed)) cache \(Fmt.bytes(s.memCached)) livre \(Fmt.bytes(s.memFree))")
    print("swap \(Fmt.bytes(s.swapUsed)) de \(Fmt.bytes(s.swapTotal)) | pressão \(s.pressure) | load \(s.load) | ligado há \(Fmt.duration(s.uptime))")
    let procs = ProcessSampler.sample()
    print("processos: \(procs.count)")
    let groups = Dictionary(grouping: procs, by: \.group)
        .map { ($0.key, $0.value.count, $0.value.reduce(0) { $0 + $1.cpu }, $0.value.reduce(UInt64(0)) { $0 + $1.mem }, $0.value.compactMap(\.bundlePath).first ?? "-") }
        .sorted { $0.3 > $1.3 }
    for g in groups.prefix(12) {
        print("  \(g.0) [\(g.1)] cpu \(Fmt.percent(g.2)) mem \(Fmt.bytes(g.3)) bundle \(g.4)")
    }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--preview"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { Preview.render(to: CommandLine.arguments[i + 1]) }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
