import SwiftUI
import MonitorCore

struct DiskOptionsView: View {
    @ObservedObject var store: MonitorStore
    let change: (DisplayPreferences) -> Void
    @State private var expanded: String?
    private var options: DiskOptions { store.display.diskOptions }

    private func edit(_ update: (inout DisplayPreferences) -> Void) {
        var next = store.display
        update(&next)
        change(next)
    }

    private func field<T>(_ path: WritableKeyPath<DiskOptions, T>) -> Binding<T> {
        Binding(get: { options[keyPath: path] }, set: { new in
            edit { $0.diskOptions[keyPath: path] = new }
        })
    }

    var body: some View {
        Section {
            Picker("排列方式", selection: field(\.sort)) {
                ForEach(DiskOptions.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            ForEach(store.volumes) { volume in
                VStack(spacing: 8) {
                    volumeRow(volume)
                    if expanded == volume.id { configuration(volume) }
                }.padding(.vertical, 4)
            }
        } header: { Text("已挂载卷 · \(store.shownVolumes.count) 个显示在总览中") }
          footer: { Text("点星标指定主盘，断开时自动回退。点卷名设置别名和低空间阈值。手动模式可拖动左侧手柄排序。") }
        Section("容量与显示") {
            Picker("总览数值", selection: field(\.reading)) {
                ForEach(DiskOptions.Reading.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("容量单位", selection: field(\.unit)) {
                ForEach(DiskOptions.Unit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Picker("小数位数", selection: field(\.decimals)) {
                ForEach(0...2, id: \.self) { Text("\($0)").tag($0) }
            }.pickerStyle(.segmented)
            Toggle("显示已用空间进度条", isOn: field(\.showBars))
            Toggle("显示网络共享卷（系统缓存）", isOn: field(\.showNetwork))
            Button("恢复磁盘默认设置") {
                edit { $0.disks = nil; $0.primary = "/"; $0.hiddenVolumes = [] }
            }
        }
    }

    private func reorder(_ source: String, before destination: String) -> Bool {
        let volumes = store.volumes
        guard options.sort == .manual, source != destination,
              let from = volumes.firstIndex(where: { $0.id == source }),
              let to = volumes.firstIndex(where: { $0.id == destination }) else { return false }
        var keys = volumes.map(\.key)
        keys.insert(keys.remove(at: from), at: to)
        let absent = options.order.filter { !keys.contains($0) }
        edit { $0.diskOptions.order = keys + absent }
        return true
    }

    private func volumeRow(_ v: MountedVolume) -> some View {
        let primary = (store.selectedVolume?.id ?? "/") == v.id
        let visible = store.shownVolumes.contains { $0.id == v.id }
        return HStack(spacing: 12) {
            if options.sort == .manual {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                    .padding(4).contentShape(Rectangle()).draggable(v.id).help("拖动排序")
            }
            Button { expanded = expanded == v.id ? nil : v.id } label: {
                HStack(spacing: 10) {
                    Image(systemName: v.symbol).font(.title2).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(store.display.volumeName(v)).font(.headline).lineLimit(1).truncationMode(.middle)
                            Image(systemName: expanded == v.id ? "chevron.down" : "chevron.right").font(.caption2).foregroundStyle(.secondary)
                        }
                        Text("\(v.location) · \(v.fileSystem.uppercased()) · 可用 \(options.capacity(v.available)) / \(options.capacity(v.total))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if options.showBars { CapacityBar(fraction: v.fraction, color: store.display.lowSpace(v) ? .orange : Palette.network) }
                    }
                    Spacer(minLength: 1)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button {
                edit { $0.primary = v.key; $0.hiddenVolumes.remove(v.key) }
            } label: {
                Image(systemName: primary ? "star.fill" : "star").foregroundStyle(primary ? Color.accentColor : .secondary)
            }.buttonStyle(.plain).disabled(!v.local).help(v.local ? "设为主显示盘" : "仅本地卷可设为主盘")
                .accessibilityLabel(v.name + (primary ? "，主显示盘" : "，设为主显示盘"))
            Toggle("显示", isOn: Binding(get: { visible }, set: { enabled in
                edit { if enabled { $0.hiddenVolumes.remove(v.key) } else { $0.hiddenVolumes.insert(v.key) } }
            })).labelsHidden().disabled(primary).accessibilityLabel("显示" + v.name)
        }.dropDestination(for: String.self) { items, _ in
            guard let source = items.first else { return false }
            return reorder(source, before: v.id)
        }
    }

    @ViewBuilder private func configuration(_ v: MountedVolume) -> some View {
        let key = v.key
        let limit = options.limits[key]
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("别名")
                TextField(v.name, text: Binding(get: { options.aliases[key] ?? "" }, set: { text in
                    edit { $0.diskOptions.aliases[key] = text.isEmpty ? nil : String(text.prefix(50)) }
                })).labelsHidden().textFieldStyle(.roundedBorder)
                Button("打开 Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: v.id, isDirectory: true)) }
            }
            HStack {
                Toggle("空间不足时标色", isOn: Binding(get: { limit != nil }, set: { enabled in
                    edit { $0.diskOptions.limits[key] = enabled ? .init() : nil }
                }))
                if let limit {
                    Spacer()
                    Stepper("剩余低于 \(limit.value)", value: Binding(get: { limit.value }, set: { new in
                        edit { $0.diskOptions.limits[key]?.value = new }
                    }), in: 1...(limit.percentage ? 100 : 10000))
                    Picker("阈值单位", selection: Binding(get: { limit.percentage }, set: { percent in
                        edit { $0.diskOptions.limits[key] = .init(value: percent ? min(100, limit.value) : limit.value, percentage: percent) }
                    })) { Text("%").tag(true); Text("GB").tag(false) }.labelsHidden().frame(width: 70)
                }
            }
            Text(v.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }.padding(12).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
