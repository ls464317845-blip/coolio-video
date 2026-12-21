import SwiftUI

/// iOS 26 Liquid Glass 风格设计系统。
/// 使用 .glassEffect（iOS 26+），低版本回退到 ultraThinMaterial，保证浅深自适应。
enum DS {
    static let accent: Color = .red
    static let corner: CGFloat = 18
    static let innerCorner: CGFloat = 12
}

// MARK: - 玻璃容器

/// 液态玻璃卡片容器
struct GlassCard<Content: View>: View {
    let content: Content
    let cornerRadius: CGFloat
    let padding: CGFloat
    let stroke: Bool

    init(
        cornerRadius: CGFloat = DS.corner,
        padding: CGFloat = 14,
        stroke: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.content = content()
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.stroke = stroke
    }

    var body: some View {
        content
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        if stroke {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(.quaternary, lineWidth: 0.5)
                        }
                    }
            }
            .glassEffectCompat(cornerRadius: cornerRadius)
    }
}

/// 玻璃圆形图标按钮
struct GlassCircleButton: View {
    let systemImage: String
    let tint: Color?
    let action: () -> Void

    init(systemImage: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint ?? .primary)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
                .overlay {
                    Circle().strokeBorder(.quaternary, lineWidth: 0.5)
                }
                .glassEffectCompat(cornerRadius: 20)
        }
        .buttonStyle(.plain)
    }
}

/// 玻璃胶囊标签
struct GlassBadge: View {
    let text: String
    let systemImage: String?
    let tint: Color

    init(_ text: String, systemImage: String? = nil, tint: Color = .secondary) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.quaternary, lineWidth: 0.5) }
    }
}

// MARK: - 玻璃效果兼容修饰器

/// iOS 26 使用 Liquid Glass；低版本保持材质背景（不重复叠加）。
struct GlassEffectCompat: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content
        }
    }
}

extension View {
    func glassEffectCompat(cornerRadius: CGFloat = DS.corner) -> some View {
        modifier(GlassEffectCompat(cornerRadius: cornerRadius))
    }
}

/// 玻璃风格的分段选择卡片
struct GlassSegmentedPicker<T: Hashable & CaseIterable & Identifiable>: View {
    let title: String
    @Binding var selection: T
    let label: (T) -> String
    let icon: (T) -> String

    init(
        title: String,
        selection: Binding<T>,
        label: @escaping (T) -> String,
        icon: @escaping (T) -> String
    ) {
        self.title = title
        self._selection = selection
        self.label = label
        self.icon = icon
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach(Array(T.allCases)) { item in
                    Button {
                        withAnimation(.spring(response: 0.3)) { selection = item }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: icon(item)).font(.title3)
                            Text(label(item)).font(.caption.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundStyle(selection == item ? .primary : .secondary)
                        .background {
                            RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous)
                                .fill(selection == item ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(.ultraThinMaterial))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous)
                                .strokeBorder(selection == item ? Color.accentColor.opacity(0.5) : .quaternary, lineWidth: selection == item ? 1.2 : 0.5)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: DS.corner, style: .continuous)
                .fill(.ultraThinMaterial)
        }
        .glassEffectCompat()
    }
}
