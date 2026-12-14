import SwiftUI

struct MenuPreview: View {
    @ObservedObject var store: MonitorStore
    var body: some View {
        let light = StatusItemRenderer.render(store: store, appearance: NSAppearance(named: .aqua)!, selected: false)
        let dark = StatusItemRenderer.render(store: store, appearance: NSAppearance(named: .darkAqua)!, selected: false)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("菜单栏预览").font(.headline)
                Text("\(Int(light.size.width)) pt").monospacedDigit().foregroundStyle(.secondary)
            }
            VStack(spacing: 4) {
                sample(light, dark: false)
                sample(dark, dark: true)
            }
        }.frame(height: 74)
    }

    private func sample(_ image: NSImage, dark: Bool) -> some View {
        GeometryReader { proxy in
            ScrollView(.horizontal) {
                Image(nsImage: image).fixedSize().padding(.horizontal, 12)
                    .frame(minWidth: proxy.size.width, minHeight: 31, alignment: .trailing)
            }.scrollIndicators(.never)
                .foregroundStyle(dark ? .white : .black)
                .background(Color(white: dark ? 0.15 : 0.96), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.gray.opacity(0.16)))
        }.frame(height: 31)
    }
}

struct MenuEditor: View {
    @ObservedObject var store: MonitorStore
    let change: (DisplayPreferences) -> Void
    @State private var selected = ""
    @State private var dropTarget = ""
    @State private var reset = false
    private var options: MenuOptions { store.style.menuBar }
    private var widgets: [MenuWidget] { options.active(store.display.menu) }
    private var current: MenuWidget? { widgets.first { $0.id == selected } ?? widgets.first }

    private func save(_ visible: [MenuWidget]) {
        guard !visible.isEmpty else { return }
        var next = store.display
        let inactive = options.widgets.filter { !next.menu.contains($0.metric.section) }
        next.menu = Set(visible.map { $0.metric.section })
        next.options.menuBar.widgets = visible + inactive.filter { !next.menu.contains($0.metric.section) }
        change(next)
    }

    private func move(_ id: String, to index: Int) {
        var items = widgets
        guard let source = items.firstIndex(where: { $0.id == id }), items.indices.contains(index) else { return }
        let widget = items.remove(at: source)
        items.insert(widget, at: index)
        selected = id
        save(items)
    }

    private func property<T>(_ widget: MenuWidget, _ key: WritableKeyPath<MenuWidget,T>) -> Binding<T> {
        Binding(get: { (widgets.first { $0.id == widget.id } ?? widget)[keyPath: key] }, set: { value in
            var items = widgets
            guard let index = items.firstIndex(where: { $0.id == widget.id }) else { return }
            items[index][keyPath: key] = value
            if items[index].valid { save(items) }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("拖动排序 · 选择组件编辑 · 同一指标可重复添加").foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认布局") { reset = true }.buttonStyle(.link)
                    .confirmationDialog("要恢复默认菜单栏吗？", isPresented: $reset) {
                        Button("恢复默认布局", role: .destructive) {
                            var value = store.display
                            value.options.menuBar = MenuOptions()
                            value.menu = DisplayPreferences.combined
                            selected = ""
                            change(value)
                        }
                    } message: { Text("仅重置菜单栏组件、顺序、样式和条件。") }
            }.font(.callout)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(widgets) { widget in tile(widget) }
                    }.padding(.vertical, 4)
                }.onChange(of: selected) { _, new in proxy.scrollTo(new) }
            }
            HStack {
                Menu {
                    ForEach(MenuMetric.allCases, id: \.self) { metric in
                        Button(metric.rawValue) {
                            let new = MenuWidget(metric)
                            save(widgets + [new])
                            selected = new.id
                        }
                    }
                } label: { Label("添加组件", systemImage: "plus") }
                    .fixedSize().disabled(options.active(Set(DisplayPreferences.items)).count >= MenuOptions.maxWidgets)
                if let current, let index = widgets.firstIndex(of: current) {
                    Button { move(current.id, to: index - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(index == 0).help("左移")
                    Button { move(current.id, to: index + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(index == widgets.count - 1).help("右移")
                    Button { save(widgets.filter { $0.id != current.id }) } label: { Image(systemName: "minus") }
                        .disabled(widgets.count <= 1).help("移除所选组件")
                }
                Spacer()
                Stepper("间距  \(options.spacing) pt", value: Binding(get: { options.spacing }, set: {
                    var next = store.display
                    next.options.menuBar.spacing = $0
                    change(next)
                }), in: 0...14).fixedSize()
            }.buttonStyle(.bordered)
            Divider()
            if let current {
                Text(current.metric.rawValue + " · 显示").font(.headline)
                device(current)
                Picker("样式", selection: property(current, \.style)) {
                    ForEach(current.metric.styles, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if current.style == .custom { template(current) }
                HStack {
                    Picker("颜色", selection: property(current, \.color)) {
                        Text("默认").tag(GraphTint?.none)
                        ForEach(GraphTint.allCases, id: \.self) { tint in
                            Text(tint.rawValue).tag(Optional(tint))
                        }
                    }.fixedSize()
                    Spacer()
                    Toggle(current.style == .rates ? "箭头" : "标签", isOn: property(current, \.label)).fixedSize()
                    if [.meter, .curve, .cores].contains(current.style) {
                        Toggle("边框", isOn: property(current, \.border)).fixedSize()
                    }
                }
                sizing(current)
                Divider()
                Picker("显示条件", selection: property(current, \.condition)) {
                    ForEach(MenuRule.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if [.above, .below].contains(current.condition) {
                    HStack {
                        Text(current.metric.measure + "阈值")
                        Spacer()
                        TextField("阈值", value: property(current, \.threshold), format: .number)
                            .multilineTextAlignment(.trailing).frame(width: 85)
                        Text(current.metric.unit).foregroundStyle(.secondary)
                    }
                }
                Text("条件不满足时收起该组件。全部收起时保留 PulseBar 图标。菜单栏过宽时，macOS 可能隐藏整个入口，可重新打开应用进入设置。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func tile(_ widget: MenuWidget) -> some View {
        let active = widget.id == current?.id
        let reading = MenuReading(widget, store: store)
        let hidden = !widget.visible(value: reading.value, ac: store.snapshot?.battery?.onACPower)
        return Button { selected = widget.id } label: {
            HStack(spacing: 7) {
                Image(systemName: hidden ? "eye.slash" : "line.3.horizontal").font(.caption2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(widget.metric.rawValue).font(.headline)
                    Text(widget.style.rawValue).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 10).frame(height: 48)
            .background((active ? Color.accentColor : .primary).opacity(active ? 0.12 : 0.045), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(dropTarget == widget.id ? 1 : active ? 0.6 : 0)))
        }.buttonStyle(.plain).id(widget.id)
        .help((hidden ? "当前收起 · " : "") + reading.description)
        .draggable("PulseBar.widget." + widget.id)
        .dropDestination(for: String.self) { values, _ in
            guard let first = values.first, first.hasPrefix("PulseBar.widget."),
                  let index = widgets.firstIndex(of: widget) else { return false }
            move(String(first.dropFirst("PulseBar.widget.".count)), to: index)
            return true
        } isTargeted: { inside in dropTarget = inside ? widget.id : "" }
    }

    @ViewBuilder private func device(_ widget: MenuWidget) -> some View {
        if widget.metric == .disk {
            Picker("磁盘", selection: property(widget, \.device)) {
                Text("跟随主显示盘").tag("")
                ForEach(store.volumes) { v in Text(store.display.volumeName(v)).tag(v.key) }
                if !widget.device.isEmpty && !store.volumes.contains(where: { $0.key == widget.device }) {
                    Text("设备已离线").tag(widget.device)
                }
            }
        } else if widget.metric == .fan {
            Picker("风扇", selection: property(widget, \.device)) {
                Text("最高转速").tag("")
                ForEach(store.sensors.fans) { fan in Text(fan.name).tag(fan.id) }
                if !widget.device.isEmpty && !store.sensors.fans.contains(where: { $0.id == widget.device }) {
                    Text("暂无读数").tag(widget.device)
                }
            }
        } else if widget.metric == .network {
            if widget.style == .curve {
                Text("曲线显示所选接口的下载速度，量程随峰值调整").foregroundStyle(.secondary)
            } else {
                Toggle("使用比特率（b/s）", isOn: property(widget, \.bits))
                if widget.style == .rates { Toggle("下载在上", isOn: property(widget, \.reverse)) }
            }
        } else if widget.metric == .temperature && widget.style == .curve {
            Text("曲线显示传感器页面选择的主温度").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func template(_ widget: MenuWidget) -> some View {
        let reading = MenuReading(widget, store: store)
        HStack {
            TextField("模板", text: property(widget, \.pattern)).textFieldStyle(.roundedBorder)
            Menu("插入变量") {
                ForEach(reading.tokens.keys.sorted(), id: \.self) { key in
                    Button("{" + key + "}   " + (reading.tokens[key] ?? "—")) {
                        property(widget, \.pattern).wrappedValue += "{" + key + "}"
                    }
                }
            }.fixedSize()
        }
        if widget.expanded(reading.tokens) == nil {
            Text("模板为空或变量无效，菜单栏会显示 —").foregroundStyle(.orange)
        } else {
            Text(reading.display).lineLimit(1).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func sizing(_ widget: MenuWidget) -> some View {
        if [.rates,.number,.custom,.free].contains(widget.style) {
            HStack {
                if widget.style != .rates {
                    Stepper("字号  \(widget.fontSize) pt", value: property(widget, \.fontSize), in: 8...15).fixedSize()
                }
                Spacer()
                if widget.style != .free {
                    Stepper((widget.style == .rates && widget.decimals == 0 && !widget.bits) ? "精度  自动" : "小数位  \(widget.decimals)", value: property(widget, \.decimals), in: 0...2).fixedSize()
                }
            }
        }
        HStack {
            Toggle("自定义宽度", isOn: Binding(get: { widget.width != 0 }, set: {
                property(widget, \.width).wrappedValue = $0 ? max(24, widget.preferredWidth) : 0
            })).fixedSize()
            Spacer()
            if widget.width != 0 {
                Slider(value: Binding(get: { Double(widget.width) }, set: { property(widget, \.width).wrappedValue = Int($0) }),
                       in: 24...240, step: 1).frame(maxWidth: 220)
            }
            Text("\(widget.preferredWidth) pt").monospacedDigit().frame(width: 55, alignment: .trailing)
        }
    }
}
