import PastePlusCore
import SwiftUI

/// PastePlus's signature selection rail: contextual while idle, luminous when selected.
struct PanelAccentRail: View {
    var tint: Color
    var isSelected: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            PanelChromeShape(role: .capsule)
                .fill(tint.opacity(0.55))
                .opacity(isSelected ? 0 : 1)
            PanelChromeShape(role: .capsule)
                .fill(PanelDesign.selectionAccentStyle)
                .opacity(isSelected ? 1 : 0)
        }
        .frame(width: PanelDesign.accentBarWidth)
        .padding(.vertical, 10)
        .scaleEffect(y: isSelected ? 1 : 0.78)
        .animation(reduceMotion ? nil : PanelDesign.selectionAnimation, value: isSelected)
    }
}

struct PanelToolbarIconButton: View {
    var systemName: String
    var helpText: String
    var foreground: Color? = nil
    var action: () -> Void

    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }
    @Environment(\.panelCompactToolbar) private var isCompactToolbar
    var body: some View {
        let _ = themeRevision
        Button(action: action) {
            AppIcon(
                systemName: systemName,
                size: .custom(
                    pointSize: isCompactToolbar ? 13 : 14,
                    containerSize: PanelDesign.toolbarIconSize - (isCompactToolbar ? 4 : 0),
                    corner: PanelDesign.radius
                ),
                style: .plain,
                foregroundColor: foreground ?? PanelDesign.textMuted
            )
        }
        .buttonStyle(IconOnlyButtonStyle())
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

struct PanelFilterButton: View {
    var title: String
    var tint: Color
    var isSelected: Bool
    /// 窄面板使用更紧凑的文字按钮，避免筛选项横向溢出。
    var isCompact = false
    var action: () -> Void

    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }
    @Environment(\.panelCompactToolbar) private var isCompactToolbar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        let _ = themeRevision
        Button {
            withAnimation(reduceMotion ? nil : PanelDesign.selectionAnimation) {
                action()
            }
        } label: {
            HStack(spacing: isCompact ? 4 : 6) {
                if !isCompact {
                    Circle()
                        .fill(tint.opacity(isSelected ? 1 : 0.55))
                        .frame(width: 7, height: 7)
                }
                Text(title)
                    .font(PanelDesign.labelFont)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(isSelected ? PanelDesign.textPrimary : PanelDesign.textMuted)
            .padding(.horizontal, isCompact ? 7 : 10)
            .frame(height: isCompactToolbar ? 24 : 28)
            .fixedSize(horizontal: true, vertical: false)
            .background(
                isSelected
                    ? PanelDesign.selectedFill
                    : (isHovering ? PanelDesign.bgHighlight : Color.clear)
            )
            .clipShape(PanelChromeShape(role: .capsule))
            .overlay(
                PanelChromeBorder(
                    role: .capsule,
                    color: isSelected ? PanelDesign.accent.opacity(0.54) : Color.clear,
                    calibrationColor: PanelDesign.accentSecondary
                )
            )
            .contentShape(PanelChromeShape(role: .capsule))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : PanelDesign.quickAnimation) {
                isHovering = hovering
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct PanelStatusChip: View {
    var text: String
    var systemImage: String?

    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }
    @Environment(\.panelCompactToolbar) private var isCompactToolbar

    var body: some View {
        let _ = themeRevision
        HStack(spacing: 6) {
            if let systemImage {
                AppIcon(
                    systemName: systemImage,
                    size: .xs,
                    style: .plain,
                    foregroundColor: PanelDesign.textSecondary
                )
            }
            Text(text)
                .lineLimit(1)
        }
        .font(PanelDesign.labelFont)
        .foregroundStyle(PanelDesign.textSecondary)
        .padding(.horizontal, 10)
        .frame(height: isCompactToolbar ? 24 : 28)
        .background(PanelDesign.bgHighlight)
        .clipShape(PanelChromeShape(role: .capsule))
        .overlay(
            PanelChromeBorder(
                role: .capsule,
                color: PanelDesign.hairline,
                calibrationColor: PanelDesign.accent
            )
        )
    }
}

struct PanelSearchField: View {
    var placeholder: String
    @Binding var text: String
    var width: CGFloat = 280
    var focusRequestID = 0
    var onSubmit: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }

    @FocusState private var isFocused: Bool
    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }
    @Environment(\.panelCompactToolbar) private var isCompactToolbar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = themeRevision
        HStack(spacing: 8) {
            AppIcon(
                systemName: "magnifyingglass",
                size: .xs,
                style: .plain,
                foregroundColor: isFocused ? PanelDesign.accent : PanelDesign.textMuted
            )
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(PanelDesign.bodyFont)
                .foregroundStyle(PanelDesign.textPrimary)
                .focused($isFocused)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    AppIcon(
                        systemName: "xmark.circle.fill",
                        size: .xs,
                        style: .plain,
                        foregroundColor: PanelDesign.textMuted
                    )
                }
                .buttonStyle(.plain)
                .help(L("清空搜索", "Clear search"))
            }
        }
        .padding(.horizontal, 12)
        .frame(width: width, height: isCompactToolbar ? 28 : 32)
        .background(PanelDesign.fieldFill)
        .clipShape(PanelChromeShape(role: .capsule))
        .overlay(
            PanelChromeBorder(
                role: .capsule,
                color: isFocused ? PanelDesign.accent.opacity(0.75) : PanelDesign.hairline,
                calibrationColor: PanelDesign.accentSecondary
            )
        )
        .onChange(of: focusRequestID) {
            isFocused = true
        }
        .onChange(of: isFocused) {
            onFocusChange(isFocused)
        }
        .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: isFocused)
        .accessibilityLabel(placeholder)
    }
}

struct PanelEmptyState: View {
    var systemName: String
    var title: String
    var detail: String
    var minHeight: CGFloat

    var body: some View {
        VStack(spacing: 10) {
            AppIcon(
                systemName: systemName,
                size: .xl,
                style: .badge(PanelDesign.accent)
            )
            Text(title)
                .font(PanelDesign.sectionTitleFont)
                .foregroundStyle(PanelDesign.textPrimary)
            Text(detail)
                .font(PanelDesign.captionFont)
                .foregroundStyle(PanelDesign.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .padding(14)
        .pasteCardSurface()
    }
}

struct PanelFeedbackBanner: View {
    var message: String
    var systemImage: String
    var tint: Color = PanelDesign.success
    var actionTitle: String?
    var action: (() -> Void)?
    var dismiss: () -> Void

    var body: some View {
        HStack(spacing: PanelDesign.spacingS) {
            AppIcon(
                systemName: systemImage,
                size: .sm,
                style: .badge(tint)
            )
            Text(message)
                .font(PanelDesign.labelFont)
                .foregroundStyle(PanelDesign.textPrimary)
                .lineLimit(1)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.link)
                    .tint(PanelDesign.accent)
                    .controlSize(.small)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Button(action: dismiss) {
                AppIcon(
                    systemName: "xmark",
                    size: .xs,
                    style: .plain,
                    foregroundColor: PanelDesign.textMuted
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("关闭提示", "Dismiss notification"))
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(PanelDesign.bgElevated)
        .clipShape(PanelChromeShape(role: .card))
        .overlay(
            PanelChromeBorder(
                role: .card,
                color: PanelDesign.hairline,
                calibrationColor: tint
            )
        )
        .shadow(
            color: PanelDesign.elevatedShadow,
            radius: PanelDesign.usesHardShadow ? 0 : 12,
            x: PanelDesign.usesHardShadow ? 3 : 0,
            y: PanelDesign.usesHardShadow ? 3 : 4
        )
        .accessibilityElement(children: .combine)
    }
}

struct OptionalDueDateControl: View {
    @Binding var dueDate: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: PanelDesign.spacingS) {
            Toggle(L("设置截止日期", "Set Due Date"), isOn: hasDueDate)
                .panelToggleStyle()
                .controlSize(.small)
                .tint(PanelDesign.accent)

            if let binding = optionalDateBinding {
                DatePicker(L("截止日期", "Due Date"), selection: binding, displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .controlSize(.small)
            }
        }
    }

    private var hasDueDate: Binding<Bool> {
        Binding {
            dueDate != nil
        } set: { enabled in
            dueDate = enabled ? (dueDate ?? Calendar.current.startOfDay(for: Date())) : nil
        }
    }

    private var optionalDateBinding: Binding<Date>? {
        guard dueDate != nil else {
            return nil
        }
        return Binding(
            get: { dueDate ?? Date() },
            set: { dueDate = $0 }
        )
    }
}

private struct BrutalToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                configuration.label
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Rectangle()
                        .fill(configuration.isOn ? PanelDesign.accent : PanelDesign.bgBase)
                    Rectangle()
                        .fill(configuration.isOn ? PanelDesign.accentForeground : PanelDesign.textPrimary)
                        .frame(width: 10, height: 10)
                        .padding(5)
                }
                .frame(width: 36, height: 20)
                .overlay(
                    PanelChromeBorder(
                        role: .control,
                        color: PanelDesign.textPrimary,
                        lineWidth: 2
                    )
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.42)
        .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: configuration.isOn)
    }
}

extension View {
    @ViewBuilder
    func panelToggleStyle() -> some View {
        if PanelDesign.isBrutal {
            toggleStyle(BrutalToggleStyle())
        } else {
            toggleStyle(.switch)
        }
    }
}

struct SettingsThemePicker: View {
    @Binding var selection: AppTheme

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 145), spacing: PanelDesign.spacingM)],
            spacing: PanelDesign.spacingM
        ) {
            ForEach(ThemeCatalog.all) { definition in
                let isSelected = selection == definition.id
                ThemeOptionButton(
                    definition: definition,
                    isSelected: isSelected
                ) {
                    selection = definition.id
                }
            }
        }
    }
}

private struct ThemeOptionButton: View {
    /// 切换主题后立即重画，不等悬停。
    @ObservedObject private var themeController = PanelThemeController.shared
    let definition: ThemeDefinition
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        let isPixel = definition.recipe.buttonChrome == .pixel

        Button {
            withAnimation(reduceMotion ? nil : PanelDesign.selectionAnimation, action)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    swatch(definition.palette.accent)
                    swatch(definition.palette.accentSecondary)
                    swatch(definition.palette.bgHighlight)
                    Spacer(minLength: 6)
                    Image(appSymbol: isSelected ? "checkmark" : "circle", pointSize: 9)
                        .foregroundStyle(
                            isSelected
                                ? definition.palette.accentForeground
                                : definition.palette.textDim
                        )
                        .frame(width: 20, height: 20)
                        .background(
                            isSelected
                                ? definition.palette.accent
                                : definition.palette.bgHighlight
                        )
                        .clipShape(PanelChromeShape(role: .control, definition: definition))
                        .overlay(
                            PanelChromeBorder(
                                role: .control,
                                color: definition.palette.border,
                                calibrationColor: definition.palette.accentSecondary,
                                definition: definition
                            )
                        )
                }

                Text(definition.name)
                    .font(optionTitleFont)
                    .foregroundStyle(definition.palette.textPrimary)

                HStack(spacing: 4) {
                    PanelChromeShape(role: .control, corner: 2, definition: definition)
                        .fill(definition.palette.accent)
                        .frame(width: 24, height: 4)
                    PanelChromeShape(role: .control, corner: 2, definition: definition)
                        .fill(definition.palette.bgHighlight)
                        .frame(maxWidth: .infinity)
                        .frame(height: 4)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
            .background(PanelBackdrop(level: .base, definition: definition))
            .clipShape(PanelChromeShape(role: .card, definition: definition))
            .overlay(
                PanelChromeBorder(
                    role: .card,
                    color: isSelected
                        ? definition.palette.accent
                        : definition.palette.border,
                    calibrationColor: definition.palette.accentSecondary,
                    lineWidth: isSelected ? PanelDesign.selectionBorderWidth : 1,
                    definition: definition
                )
            )
            .shadow(
                color: isPixel
                    ? definition.palette.border
                    : Color.black.opacity(isHovering ? 0.14 : 0.07),
                radius: isPixel ? 0 : (isHovering ? 8 : 4),
                x: isPixel ? 3 : 0,
                y: isPixel ? 3 : (isHovering ? 4 : 2)
            )
            .scaleEffect(isPixel ? 1 : (isHovering ? 1.012 : 1))
            .offset(y: isPixel && isHovering ? -2 : 0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : PanelDesign.quickAnimation) {
                isHovering = hovering
            }
        }
        .help(isSelected ? L("当前主题", "Current theme") : L("切换到\(definition.name)", "Switch to \(definition.name)"))
        .accessibilityLabel(isSelected ? L("\(definition.name)，当前主题", "\(definition.name), current theme") : definition.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func swatch(_ color: Color) -> some View {
        PanelChromeShape(role: .control, corner: 4, definition: definition)
            .fill(color)
            .frame(width: 8, height: 8)
    }

    private var optionTitleFont: Font {
        if definition.recipe.typography == .brutal {
            return Font.custom("Impact", size: 16)
        }
        let design: Font.Design = switch definition.recipe.typography {
        case .rounded: .rounded
        case .technical: .monospaced
        case .system: .default
        case .pixel: .monospaced
        case .brutal: .default
        }
        return Font.system(
            size: 14,
            weight: definition.recipe.typography == .pixel ? .black : .semibold,
            design: design
        )
    }
}

/// 轻量问号帮助图标：点击弹出紧凑说明气泡，避免设置页正文堆砌长段解释。
struct SettingsHelpButton: View {
    let text: String

    @ObservedObject private var themeController = PanelThemeController.shared
    @State private var isPresented = false
    @State private var isHovering = false

    var body: some View {
        let _ = themeController.revision
        Button {
            isPresented.toggle()
        } label: {
            Image(appSymbol: "questionmark.circle", pointSize: 12)
                .foregroundStyle(
                    isPresented
                        ? PanelDesign.accent
                        : (isHovering ? PanelDesign.textSecondary : PanelDesign.textDim)
                )
                .frame(width: 18, height: 18)
                .background(
                    Circle()
                        .fill(isHovering || isPresented ? PanelDesign.bgHover : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            Text(text)
                .font(PanelDesign.captionFont)
                .foregroundStyle(PanelDesign.textPrimary)
                .lineSpacing(2.5)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 236, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .appColorScheme()
        }
        .accessibilityLabel(L("说明", "Help"))
        .accessibilityHint(text)
    }
}

/// 设置分组：可选的分组标题在卡片外上方，补充说明在卡片外下方，
/// 与系统设置的分组表单保持同一阅读节奏。
struct SettingsGroup<Content: View>: View {
    var title: String?
    var help: String? = nil
    var footer: String? = nil
    private let content: Content

    init(
        title: String? = nil,
        help: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.help = help
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                SettingsGroupHeader(title: title, help: help)
            }
            VStack(spacing: 0) {
                content
            }
            .background(PanelDesign.settingsGroup)
            .clipShape(PanelChromeShape(role: .card))
            .overlay(
                PanelChromeBorder(
                    role: .card,
                    color: PanelDesign.borderSubtle,
                    calibrationColor: PanelDesign.accent
                )
            )
            .shadow(
                color: PanelDesign.cardShadow(isSelected: false),
                radius: PanelDesign.usesHardShadow ? 0 : 6,
                x: PanelDesign.usesHardShadow ? 3 : 0,
                y: PanelDesign.usesHardShadow ? 3 : 1
            )
            if let footer, !footer.isEmpty {
                SettingsFootnote(footer)
            }
        }
    }
}

/// 分组标题，可在右侧放置与该分组相关的操作。
struct SettingsGroupHeader<Accessory: View>: View {
    var title: String
    var help: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .center, spacing: 4) {
                Text(title)
                    .font(PanelDesign.labelFont)
                    .foregroundStyle(PanelDesign.textSecondary)
                if let help, !help.isEmpty {
                    SettingsHelpButton(text: help)
                }
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.horizontal, 4)
    }
}

extension SettingsGroupHeader where Accessory == EmptyView {
    init(title: String, help: String? = nil) {
        self.init(title: title, help: help) { EmptyView() }
    }
}

/// 分组下方的补充说明文字。
struct SettingsFootnote: View {
    var text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(PanelDesign.captionFont)
            .foregroundStyle(PanelDesign.textMuted)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

struct SettingsRow<Trailing: View>: View {
    var title: String
    var detail: String? = nil
    var help: String? = nil
    var isEnabled = true
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 5) {
                    Text(title)
                        .font(PanelDesign.bodyFont.weight(.medium))
                        .foregroundStyle(PanelDesign.textPrimary)
                    if let help, !help.isEmpty {
                        SettingsHelpButton(text: help)
                    }
                }
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(PanelDesign.captionFont)
                        .foregroundStyle(PanelDesign.textMuted)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        // 统一行高：开关、菜单、数字框混排时不再高低不齐。
        .frame(minHeight: 46)
        .opacity(isEnabled ? 1 : 0.56)
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(PanelDesign.borderSubtle)
            .frame(height: 1)
            .padding(.leading, 14)
    }
}

/// 设置页统一的开关样式。
struct SettingsToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle("", isOn: $isOn)
            .labelsHidden()
            .panelToggleStyle()
            .tint(PanelDesign.accent)
    }
}

/// 设置页统一的下拉菜单宽度与尺寸。
extension View {
    func settingsMenuPicker(width: CGFloat = 140) -> some View {
        labelsHidden()
            .pickerStyle(.menu)
            .frame(width: width)
    }
}

/// 把几个下拉选项并成一个控件：每格显示当前值，点击弹出菜单。
/// 用在需要一行放下多个选择项的紧凑列表里。
struct SettingsMenuChip: View {
    struct Segment: Identifiable {
        var id: String
        /// 辅助功能与菜单标题，例如「动作」。
        var label: String
        var title: String
        var options: [Option]
    }

    struct Option: Identifiable {
        var id: String
        var title: String
        var isSelected: Bool
        var select: () -> Void
    }

    var segments: [Segment]

    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }

    var body: some View {
        let _ = themeRevision
        HStack(spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                if index > 0 {
                    Rectangle()
                        .fill(PanelDesign.borderSubtle)
                        .frame(width: 1, height: 14)
                }
                Menu {
                    ForEach(segment.options) { option in
                        Toggle(option.title, isOn: Binding(
                            get: { option.isSelected },
                            set: { if $0 { option.select() } }
                        ))
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(segment.title)
                            .font(PanelDesign.captionFont.weight(.medium))
                            .foregroundStyle(PanelDesign.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(PanelDesign.textMuted)
                    }
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("\(segment.label)：\(segment.title)")
            }
        }
        .background(PanelDesign.fieldFill)
        .clipShape(PanelChromeShape(role: .control))
        .overlay(
            PanelChromeBorder(
                role: .control,
                color: PanelDesign.borderSubtle,
                calibrationColor: PanelDesign.accentSecondary
            )
        )
    }
}

/// 跟随主题外形的分段选择器，用于两到四个互斥选项。
struct SettingsSegmentedPicker<Value: Hashable>: View {
    struct Option: Identifiable {
        var value: Value
        var title: String
        var systemImage: String? = nil
        var id: String { title }
    }

    @Binding var selection: Value
    var options: [Option]

    @Namespace private var selectionNamespace
    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = themeRevision
        let innerCorner = max(0, PanelDesign.radius - 2)
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option.value == selection
                Button {
                    withAnimation(reduceMotion ? nil : PanelDesign.selectionAnimation) {
                        selection = option.value
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let systemImage = option.systemImage {
                            Image(appSymbol: systemImage, pointSize: 10)
                        }
                        Text(option.title)
                            .font(PanelDesign.captionFont.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? PanelDesign.textPrimary : PanelDesign.textMuted)
                    .padding(.horizontal, 11)
                    .frame(minWidth: 56, minHeight: 24)
                    .fixedSize(horizontal: true, vertical: false)
                    .background {
                        if isSelected {
                            PanelChromeShape(role: .control, corner: innerCorner)
                                .fill(PanelDesign.bgElevated)
                                .overlay(
                                    PanelChromeBorder(
                                        role: .control,
                                        color: PanelDesign.accent.opacity(0.38),
                                        calibrationColor: PanelDesign.accentSecondary,
                                        corner: innerCorner
                                    )
                                )
                                .shadow(
                                    color: PanelDesign.cardShadow(isSelected: false),
                                    radius: PanelDesign.usesHardShadow ? 0 : 2,
                                    x: 0,
                                    y: PanelDesign.usesHardShadow ? 2 : 1
                                )
                                .matchedGeometryEffect(id: "selection", in: selectionNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(PanelDesign.fieldFill)
        .clipShape(PanelChromeShape(role: .control))
        .overlay(
            PanelChromeBorder(
                role: .control,
                color: PanelDesign.borderSubtle,
                calibrationColor: PanelDesign.accentSecondary
            )
        )
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
    }
}

/// 数字输入框与步进按钮共用的外框，跟随主题外形与聚焦状态。
private struct SettingsFieldChrome: ViewModifier {
    var isFocused: Bool
    var isInvalid = false

    @ObservedObject private var themeController = PanelThemeController.shared

    func body(content: Content) -> some View {
        let _ = themeController.revision
        return content
            .frame(height: 30)
            .background(PanelDesign.fieldFill)
            .clipShape(PanelChromeShape(role: .control))
            .overlay(
                PanelChromeBorder(
                    role: .control,
                    color: isInvalid
                        ? PanelDesign.danger
                        : (isFocused ? PanelDesign.accent.opacity(0.6) : PanelDesign.borderSubtle),
                    calibrationColor: PanelDesign.accentSecondary
                )
            )
    }
}

/// 输入框内的 −/+ 步进按钮组。
private struct SettingsStepperButtons: View {
    var canDecrement: Bool
    var canIncrement: Bool
    var decrement: () -> Void
    var increment: () -> Void

    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        HStack(spacing: 0) {
            button(systemName: "minus", enabled: canDecrement, action: decrement)
            Rectangle()
                .fill(PanelDesign.borderSubtle)
                .frame(width: 1, height: 14)
            button(systemName: "plus", enabled: canIncrement, action: increment)
        }
        .frame(height: 24)
        .background(PanelDesign.bgHover.opacity(0.6))
        .clipShape(PanelChromeShape(role: .control, corner: max(0, PanelDesign.radius - 3)))
    }

    private func button(systemName: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(appSymbol: systemName, pointSize: 10)
                .foregroundStyle(enabled ? PanelDesign.textSecondary : PanelDesign.textDim)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// Compact numeric control: editable field + steppers.
struct SettingsNumericControl: View {
    @Binding var value: Int
    var range: ClosedRange<Int>
    var unit: String
    var step: Int = 1

    @State private var draft: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(PanelDesign.textPrimary)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 36, maxWidth: 56)
                    .focused($isFocused)
                    .onSubmit { commitDraft() }
                    .onChange(of: isFocused) { _, focused in
                        if !focused {
                            commitDraft()
                        }
                    }

                Text(unit)
                    .font(PanelDesign.captionFont)
                    .foregroundStyle(PanelDesign.textMuted)
            }

            SettingsStepperButtons(
                canDecrement: value > range.lowerBound,
                canIncrement: value < range.upperBound,
                decrement: {
                    value = max(range.lowerBound, value - step)
                    draft = "\(value)"
                },
                increment: {
                    value = min(range.upperBound, value + step)
                    draft = "\(value)"
                }
            )
        }
        .padding(.leading, 10)
        .padding(.trailing, 3)
        .modifier(SettingsFieldChrome(isFocused: isFocused))
        .onAppear {
            draft = "\(value)"
        }
        .onChange(of: value) { _, newValue in
            if !isFocused {
                draft = "\(newValue)"
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(value) \(unit)")
        .accessibilityValue("\(value)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                value = min(range.upperBound, value + step)
            case .decrement:
                value = max(range.lowerBound, value - step)
            @unknown default:
                break
            }
            draft = "\(value)"
        }
    }

    private func commitDraft() {
        let digits = draft.filter(\.isNumber)
        guard let parsed = Int(digits) else {
            draft = "\(value)"
            return
        }
        let clamped = min(max(parsed, range.lowerBound), range.upperBound)
        value = clamped
        draft = "\(clamped)"
    }
}

/// Numeric editor used for user-controlled resource budgets.  It never silently clamps an
/// out-of-range draft; invalid text remains visible with a field-local error.
struct SettingsBudgetField: View {
    @Binding var text: String
    var range: ClosedRange<Int>
    var unit: String

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 7) {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(PanelDesign.textPrimary)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 48, maxWidth: 82)
                    .focused($isFocused)
                    .onSubmit { commit() }
                    .onChange(of: isFocused) { _, focused in
                        if !focused, parsed != nil { commit() }
                    }
                Text(unit)
                    .font(PanelDesign.captionFont)
                    .foregroundStyle(PanelDesign.textMuted)
                SettingsStepperButtons(
                    canDecrement: (parsed ?? range.lowerBound) > range.lowerBound,
                    canIncrement: (parsed ?? range.upperBound) < range.upperBound,
                    decrement: {
                        if let value = parsed, value > range.lowerBound {
                            text = "\(value - 1)"
                        }
                    },
                    increment: {
                        if let value = parsed, value < range.upperBound {
                            text = "\(value + 1)"
                        }
                    }
                )
            }
            .padding(.leading, 10)
            .padding(.trailing, 3)
            .modifier(SettingsFieldChrome(isFocused: isFocused, isInvalid: invalidDraft))
            if invalidDraft {
                Text(L("请输入 \(range.lowerBound)–\(range.upperBound) 的整数", "Enter an integer between \(range.lowerBound) and \(range.upperBound)"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(PanelDesign.danger)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .onAppear {
            if parsed == nil { text = "\(range.lowerBound)" }
        }
    }

    private var parsed: Int? {
        guard let value = try? HistoryBudgetInputParser.parseUnsignedInteger(
            text,
            range: Int64(range.lowerBound)...Int64(range.upperBound)
        ) else { return nil }
        return Int(value)
    }

    private var invalidDraft: Bool {
        parsed == nil
    }

    private func commit() {
        guard let value = parsed else { return }
        text = "\(value)"
    }
}
