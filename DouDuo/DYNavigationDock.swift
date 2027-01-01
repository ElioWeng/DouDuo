import SwiftUI
import UIKit

/// Declaration order is also the system vertical tab bar's order.
enum DYMainTab: String, CaseIterable, Hashable {
    /// 当前大页的持久化键（重启恢复要和代码状态一致）
    static let storageKey = "duoduomain_tab_v1"
    case mine = "我的", messages = "消息", home = "首页"
}

/// Reject Home reselection at the native tab controller, before the system
/// can scroll the feed to the top. Keep SwiftUI's delegate for other events.
/// 单击已选中的「首页」什么都不做（不让系统把推荐流拉回首条）；**双击**（0.4 秒内连点两下）= 刷新视频。
struct DYHomeReselectionGuard: UIViewControllerRepresentable {
    var onDoubleTap: () -> Void = {}
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onDoubleTap = onDoubleTap
        controller.install()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.uninstall()
    }

    final class Controller: UIViewController, UITabBarControllerDelegate {
        private weak var installedOn: UITabBarController?
        var onDoubleTap: () -> Void = {}
        private var lastReselect: CFTimeInterval = 0
        static let doubleTapWindow: CFTimeInterval = 0.4
        private nonisolated(unsafe) weak var previousDelegate: (any UITabBarControllerDelegate)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            install()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent == nil { uninstall() }
            else { install() }
        }

        func install() {
            guard let tabs = tabBarController else { return }
            if installedOn !== tabs { uninstall() }
            guard tabs.delegate !== self else { return }
            previousDelegate = tabs.delegate
            installedOn = tabs
            tabs.delegate = self
        }

        func uninstall() {
            if let installedOn, installedOn.delegate === self {
                installedOn.delegate = previousDelegate
            }
            installedOn = nil
            previousDelegate = nil
        }

        func tabBarController(_ controller: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            if tab === controller.selectedTab && tab.title == DYMainTab.home.rawValue { return rejectHomeReselection() }
            return previousDelegate?.tabBarController?(controller, shouldSelectTab: tab) ?? true
        }

        func tabBarController(_ controller: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
            if viewController === controller.selectedViewController &&
                viewController.tabBarItem.title == DYMainTab.home.rawValue { return rejectHomeReselection() }
            return previousDelegate?.tabBarController?(controller, shouldSelect: viewController) ?? true
        }

        private func rejectHomeReselection() -> Bool {
            let now = CACurrentMediaTime()
            if now - lastReselect <= Self.doubleTapWindow {
                lastReselect = 0
                DYLiveModel.log("DDDOCK Home double tap → refresh")
                onDoubleTap()
            } else {
                lastReselect = now
                DYLiveModel.log("DDDOCK ignored Home reselection")
            }
            return false
        }

        override nonisolated func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || previousDelegate?.responds(to: selector) == true
        }

        override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
            if let previousDelegate, previousDelegate.responds(to: selector) { return previousDelegate }
            return super.forwardingTarget(for: selector)
        }
    }
}

/// Let the system compress tabs before video actions when its shared vertical
/// column runs out of room. The expanded selector remains a native TabView.
struct DYSystemTabBar: ViewModifier {
    var hidden = false
    var owner: DYMainTab? = nil
    @AppStorage(DDChromeMode.key) private var mode = DDChromeMode.classic.rawValue
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 27.1, *), DDChromeMode.isClassic(mode) {
            content.toolbarVisibility(.hidden, for: .tabBar)
                .toolbarVerticalBehavior(.disabled)
                .toolbarBackgroundVisibility(.hidden, for: .bottomBar)
                .safeAreaPadding(.bottom, hidden || owner == nil || owner == .home && DDChromeMode.isConcept(mode) ? 0 : DYClassicBottomBarHeight)
                .onChange(of: hidden, initial: true) { _, h in
                    if let owner { DYClassicBarState.shared.set(owner, hidden: h) }
                }
        } else { content }
    }
}

@MainActor @Observable
final class DYClassicBarState {
    static let shared = DYClassicBarState()
    private(set) var hidden: Set<DYMainTab> = []
    var immersive = false
    func set(_ tab: DYMainTab, hidden h: Bool) {
        if h { hidden.insert(tab) } else { hidden.remove(tab) }
    }
}

let DYClassicBottomBarHeight: CGFloat = 50

@MainActor @Observable
final class DYPlaybackVisibility {
    static let shared = DYPlaybackVisibility()
    private(set) var paused = false
    @ObservationIgnored private var owner: UUID?
    func report(_ id: UUID, active: Bool, userPaused: Bool) {
        if active {
            owner = id
            if paused != userPaused { paused = userPaused }
        } else if owner == id {
            owner = nil
            if paused { paused = false }
        }
    }
}

@MainActor @Observable
final class DYImmersiveState {
    static let shared = DYImmersiveState()
    var on = false
}

struct DYImmersiveExitButton: View {
    let tint: Color
    /// 视频页播放时淡出；推荐流里的直播卡没有暂停态，要一直显示，否则退不出沉浸
    var hidesWhilePlaying = true
    let action: () -> Void
    @Environment(\.appTheme) private var theme
    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: theme.media.moreGlyphSize * 0.8, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: DYRailCapsule.width, height: DYRailCapsule.width)
                .contentShape(Circle())
                .ddMediaGlassCircle()
                .modifier(DYHiddenWhilePlaying(enabled: hidesWhilePlaying))
                .frame(width: DYRailCapsule.columnWidth)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("退出沉浸")
        .accessibilityIdentifier("douyin.immersive.exit")
    }
}

struct DYHiddenWhilePlaying: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        let hidden = enabled && !DYPlaybackVisibility.shared.paused
        content
            .opacity(hidden ? 0 : 1)
            .animation(.easeOut(duration: 0.2), value: hidden)
            .background(Color.clear.contentShape(Rectangle()))
            .contentShape(Rectangle())
    }
}

@available(iOS 27.1, *)
struct DYClassicBottomBar<More: View>: View {
    static var height: CGFloat { DYClassicBottomBarHeight }
    let tab: DYMainTab
    let unread: Int
    let immersive: Bool
    let onSelect: (DYMainTab) -> Void
    let onImmersive: () -> Void
    @ViewBuilder let more: () -> More
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    private var overVideo: Bool { tab == .home }
    private var ink: Color { overVideo ? .white : Color.primary }

    var body: some View {
        HStack(spacing: 0) {
            if !immersive {
                item("首页", .home)
                Menu { more() } label: { label("更多", selected: false) }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("douyin.more")
            }
            immersiveButton
            if !immersive {
                item("消息", .messages, badge: unread)
                item("我", .mine)
            }
        }
        .frame(height: Self.height)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .ignoresSafeArea(.container, edges: .horizontal)
        .background {
            if immersive {
                Color.clear
            } else if overVideo {
                Color.clear
            } else {
                Rectangle().fill(.bar).ignoresSafeArea(edges: .bottom)
            }
        }
        .animation(.easeOut(duration: 0.2), value: immersive)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("douyin.bottomBar")
    }

    private func label(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.system(size: 17, weight: selected ? .semibold : .regular))
            .foregroundStyle(ink.opacity(selected ? 1 : 0.6))
            .frame(maxWidth: .infinity, minHeight: Self.height)
            .contentShape(Rectangle())
            .shadow(color: .black.opacity(overVideo ? 0.45 : 0), radius: 3, y: 1)
    }

    private func item(_ title: String, _ target: DYMainTab, badge: Int = 0) -> some View {
        Button { onSelect(target) } label: {
            Text(title)
                .font(.system(size: 17, weight: tab == target ? .semibold : .regular))
                .foregroundStyle(ink.opacity(tab == target ? 1 : 0.6))
                .shadow(color: .black.opacity(overVideo ? 0.45 : 0), radius: 3, y: 1)
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : String(badge))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 17, minHeight: 17)
                            .background(Capsule().fill(theme.status.danger.color(for: scheme)))
                            .fixedSize()
                            .offset(x: 12, y: -8)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("douyin.tab.\(target)")
        .accessibilityValue(tab == target ? "已选择" : "")
    }

    private var immersiveButton: some View {
        Button(action: onImmersive) {
            Image(systemName: immersive ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(ink.opacity(immersive ? 0.7 : 1))
                .frame(width: 40, height: 28)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ink.opacity(immersive ? 0.5 : 0.95), lineWidth: 2))
                .padding(.bottom, 14)
                .frame(maxWidth: immersive ? nil : .infinity, minHeight: Self.height)
                .contentShape(Rectangle())
                .modifier(DYHiddenWhilePlaying(enabled: immersive))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(immersive ? "退出沉浸" : "沉浸模式")
        .accessibilityIdentifier("douyin.immersive")
    }
}

/// The current video supplies its existing controls and callbacks; moving
/// these views into the toolbar must not create another player or data model.
struct DYActiveVideoActionsKey: PreferenceKey {
    static var defaultValue: DYVideoToolbarActions? { nil }

    static func reduce(value: inout DYVideoToolbarActions?, nextValue: () -> DYVideoToolbarActions?) {
        if let next = nextValue() { value = next }
    }
}

struct DYVideoToolbarActions {
    let avatarImage: UIImage?
    let authorName: String
    let onAuthor: () -> Void
    let follow: AnyView?
    let like: AnyView
    let comments: AnyView
    let collect: AnyView
    let share: AnyView
    /// 当前视频的长按加速；图集没有播放器，为 nil。
    var boost: DYBoostControl? = nil
}

@available(iOS 27.1, *)
struct DYNativeVideoActions: View {
    @Environment(\.toolbarVerticalEdge) private var verticalEdge
    @Environment(\.dyStacksLandscapeComments) private var stacksLandscapeComments
    @Environment(\.dyHingeClosed) private var hingeClosed
    let actions: DYVideoToolbarActions?
    let isClean: Bool
    let onToggleClean: () -> Void
    var onBack: (() -> Void)? = nil
    var backIdentifier = "douyin.list.back"
    var inlineTopInset: CGFloat? = nil
    @State private var anchorFrame: CGRect = .zero
    @State private var windowHeight: CGFloat = 0

    // Start with the capsule's natural size. A Live Activity can push the
    // primary controls down far enough that the usual empty spacing no longer fits.
    private var railHeight: CGFloat { 262 }
    private var availableBelowControls: CGFloat { max(0, windowHeight - anchorFrame.maxY) }
    private var standaloneBottomClearance: CGFloat {
        guard onBack != nil, !anchorFrame.isEmpty else { return 0 }
        return min(60, max(0, availableBelowControls - railHeight - 70))
    }
    private var showsInlineCleanControl: Bool {
        onBack == nil && verticalEdge == nil
            && (!DYDuoMetrics.isDuoHardware || (stacksLandscapeComments && !hingeClosed))
    }
    private var slotHeight: CGFloat {
        let minimum = railHeight + standaloneBottomClearance
        guard !anchorFrame.isEmpty else { return minimum }
        let preferred = (availableBelowControls - 112 + standaloneBottomClearance).rounded(.down)
        let dockClearance: CGFloat = onBack == nil ? 90 : 66
        return max(minimum, min(preferred, availableBelowControls - dockClearance))
    }

    private var cleanButton: some View {
        Button(action: { if actions?.boost?.blocksTap != true { onToggleClean() } }) {
            Image(systemName: isClean ? "eye" : "eye.slash")
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(isClean ? "退出清屏" : "清屏")
        .accessibilityIdentifier("douyin.cleanScreen")
        .modifier(DYHoldBoostArea(control: actions?.boost))
    }

    private func backButton(_ onBack: @escaping () -> Void) -> some View {
        Button("返回", systemImage: "chevron.backward", action: { if actions?.boost?.blocksTap != true { onBack() } })
            .labelStyle(.iconOnly)
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityIdentifier(backIdentifier)
            .modifier(DYHoldBoostArea(control: actions?.boost))
    }

    private func standaloneControls(_ onBack: @escaping () -> Void) -> some View {
        VStack(spacing: 4) {
            backButton(onBack)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if verticalEdge == nil, let onBack {
                standaloneControls(onBack)
                    .buttonStyle(.plain)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.leading, 8)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Color.clear.frame(width: 0, height: 0).allowsHitTesting(false)
            }
        }
        .toolbar {
            // SDK 27 把 ToolbarContent.hidden(_:) 标成了 iOS 不可用。
            // 直接不生成这一项，而不是留一个空内容的 ToolbarItem 占槽位（后者会让右边控件整体错位）。
            if onBack != nil, verticalEdge != nil {
                ToolbarItem(placement: .primaryAction) {
                    Group {
                        if let onBack { standaloneControls(onBack) }
                        else { cleanButton }
                    }
                    .background(DYToolbarFrameReader { frame, height in
                        withTransaction(Transaction(animation: nil)) {
                            anchorFrame = frame
                            windowHeight = height
                        }
                    })
                }
                .axisBehavior(.verticalPreferred)
                .visibilityPriority(.high)
            }

            // The stable controls anchor is independent of this group's size.
            // A new item identity invalidates the native cached fitting size.
            if verticalEdge != nil, let actions, !isClean {
                ToolbarItem(id: "video-actions-\(Int(slotHeight))-\(Int(standaloneBottomClearance))", placement: .bottomBar) {
                    VStack(spacing: 4) {
                        DYAuthorAvatarControl(image: actions.avatarImage, name: actions.authorName,
                                              onAuthor: actions.onAuthor, follow: actions.follow)
                        actions.like
                        actions.comments
                        actions.collect
                        actions.share
                    }
                    .padding(.vertical, 5)
                    .glassEffect(.regular, in: .capsule)
                    .environment(\.colorScheme, .dark)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("douyin.video.actions")
                    .padding(.bottom, standaloneBottomClearance)
                    .frame(height: slotHeight, alignment: .bottom)
                    .modifier(DYHoldBoostArea(control: actions.boost))
                }
                .sharedBackgroundVisibility(.hidden)
                .axisBehavior(.verticalPreferred)
                .visibilityPriority(.high)
            }
        }
        // Retain the last measured slot across navigation and sheets.
    }
}

/// Keep the same avatar footprint before and after following, so changing
/// relationship state cannot resize the native toolbar or its collapsed tabs.
struct DYAuthorAvatarControl: View {
    let image: UIImage?
    let name: String
    let onAuthor: () -> Void
    let follow: AnyView?

    var body: some View {
        ZStack(alignment: .top) {
            Button(action: onAuthor) {
                Group {
                    if let image { Image(uiImage: image).renderingMode(.original) }
                    else { Image(systemName: "person.crop.circle").font(.title) }
                }
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("作者，" + name)
            .accessibilityIdentifier("douyin.author.avatar")
            if let follow {
                follow.frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(width: 44, height: 52)
    }
}

/// Measure our own toolbar host in window coordinates. SwiftUI's `.global`
/// space inside a toolbar is local to its separate hosting view.
private struct DYToolbarFrameReader: UIViewRepresentable {
    let onChange: (CGRect, CGFloat) -> Void
    func makeUIView(context: Context) -> FrameView {
        let view = FrameView()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }
    func updateUIView(_ view: FrameView, context: Context) {
        view.onChange = onChange
    }

    final class FrameView: UIView {
        var onChange: ((CGRect, CGFloat) -> Void)?
        private var lastFrame: CGRect = .zero
        private var lastHeight: CGFloat = 0
        private var candidateFrame: CGRect = .zero
        private var displayLink: CADisplayLink?
        private lazy var observer = FrameObserver(view: self)

        override func didMoveToWindow() {
            super.didMoveToWindow()
            displayLink?.invalidate()
            displayLink = nil
            guard window != nil else { return }
            let link = CADisplayLink(target: observer, selector: #selector(FrameObserver.sample))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 5, maximum: 10, preferred: 5)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        deinit { displayLink?.invalidate() }

        // A native toolbar can move its host without laying out our child.
        // Sample only this view's public window rectangle and publish changes
        // after it settles, not the intermediate frames of navigation animation.
        fileprivate func reportFrame() {
            guard let window else { return }
            let frame = convert(bounds, to: window)
            guard !frame.isEmpty, frame.minY >= 0, frame.maxY < window.bounds.height else { return }
            guard frame == candidateFrame else { candidateFrame = frame; return }
            let height = window.bounds.height
            guard frame != lastFrame || height != lastHeight else { return }
            lastFrame = frame
            lastHeight = height
            DispatchQueue.main.async { [weak self] in self?.onChange?(frame, height) }
        }
    }

    private final class FrameObserver {
        weak var view: FrameView?
        init(view: FrameView) { self.view = view }
        @objc func sample() { view?.reportFrame() }
    }
}

/// Shared author status mark. Classic hides followed badges at its call site.
struct DYAuthorFollowMark: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    let followed: Bool
    var busy = false
    var diameter: CGFloat = 14
    var symbolSize: CGFloat = 8
    var body: some View {
        ZStack {
            Circle().fill(followed ? theme.status.success.color(for: scheme) : theme.status.danger.color(for: scheme))
            if !busy { Image(systemName: followed ? "checkmark" : "plus")
                .font(.system(size: symbolSize, weight: .heavy)).foregroundStyle(.white) }
        }
        .frame(width: diameter, height: diameter)
        .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 0.5))
        // Flatten the solid badge before the native toolbar applies its glass
        // foreground treatment. The red fill must remain opaque over video.
        .drawingGroup()
        .overlay {
            if busy { ProgressView().controlSize(.mini).tint(.white) }
        }
    }
}

@available(iOS 27.1, *)
struct DYClassicBottomBarHost<More: View>: View {
    let tab: DYMainTab
    let unread: Int
    let immersive: Bool
    let onSelect: (DYMainTab) -> Void
    let onImmersive: () -> Void
    @ViewBuilder let more: () -> More
    var body: some View {
        GeometryReader { g in
            DYClassicBottomBar(tab: tab, unread: unread, immersive: immersive, onSelect: onSelect,
                               onImmersive: onImmersive, more: more)
                .padding(.leading, g.safeAreaInsets.leading)
                .frame(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing)
                .offset(x: -g.safeAreaInsets.leading)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: DYClassicBottomBarHeight)
        .padding(.bottom, 4)
        .ignoresSafeArea(.container, edges: .bottom)
    }
}

// MARK: - 全玻璃悬浮底栏（fork 改造，参考图结构）

/// 按压弹簧回弹：按下缩小、松手弹回（透镜感的一部分）
private struct DDPressSpringStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // 第十三版（Ma 规格6）：加号圆钮按下挤压变宽变扁，松手弹簧过冲回弹
            .scaleEffect(x: configuration.isPressed ? 1.08 : 1,
                         y: configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.45, dampingFraction: 0.62), value: configuration.isPressed)
    }
}


/// 第十四版（Ma 规格）：旧系统兜底的实时背景模糊。部署目标 iOS 26.0，
/// 正常走系统 glassEffect；此路径只在 #available 不满足时用，
/// 配合下面保留的弹簧手写形变（scale/高光）兜底，不用任何第三方玻璃库。
private struct DDLegacyBlurView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIVisualEffectView {
        UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    }
    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {}
}

extension View {
    /// 底栏胶囊玻璃：iOS 26+ 系统 .regular（透镜 interactive），旧系统 UIVisualEffectView 兜底
    @ViewBuilder
    func ddBottomGlassCapsule(interactive: Bool) -> some View {
        if #available(iOS 26, *) {
            if interactive {
                glassEffect(.regular.interactive(), in: .capsule)
            } else {
                glassEffect(.regular, in: .capsule)
            }
        } else {
            background { DDLegacyBlurView().clipShape(Capsule()) }
        }
    }

    /// 加号圆钮玻璃：iOS 26+ 系统 .regular.interactive() 圆形，旧系统 UIVisualEffectView 兜底
    @ViewBuilder
    func ddBottomGlassCircle() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: .circle)
        } else {
            background { DDLegacyBlurView().clipShape(Circle()) }
        }
    }
}

/// 加号按下挤压（第十四版减量）：系统 interactive 玻璃已有按压弹性，
/// 手写挤压只留小幅，避免叠加夸张；松手弹簧过冲回弹
private struct DDPlusPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(x: configuration.isPressed ? 1.04 : 1,
                         y: configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.45, dampingFraction: 0.62), value: configuration.isPressed)
    }
}

/// 悬浮液态玻璃底栏（第十四版，Ma 规格）：左边玻璃胶囊四项 首页/朋友/消息/我，
/// 右边单独圆形 + 按钮，整排包进 GlassEffectContainer；透镜与加号用系统
/// .glassEffect(.regular.interactive())，滑动/点按切换用 withAnimation 驱动
/// 选中状态，玻璃融合与弹性交给系统；不用任何静态第三方玻璃库。
/// 手写形变只留减量版（拖动小幅拉长、按压小幅挤压、径向高光），
/// 避免和系统 interactive 叠加夸张；旧系统走 UIVisualEffectView + 弹簧形变兜底。
/// 消息带红色未读角标。
struct DDGlassBottomBar: View {
    enum Item: Int, CaseIterable { case home = 0, friends = 1, messages = 2, mine = 3 }
    let selected: Item
    let unread: Int
    /// 叠在视频上时用白字；消息/我的页跟随系统前景色
    var overVideo = true
    let onHome: () -> Void
    let onFriends: () -> Void
    let onPlus: () -> Void
    let onMessages: () -> Void
    let onMine: () -> Void

    /// 选中透镜在胶囊内的槽位（0...3，+ 在胶囊外不参与选中）
    @State private var capsuleSlot: Double = 0
    @State private var dragging = false
    @State private var dragMoved = false
    @State private var pressing = false
    /// 第十三版动效（Ma 规格2/4）：水滴拉长量 0...1（速度越快越大）与带符号速度 -1...1
    @State private var stretch: Double = 0
    @State private var velocityNorm: Double = 0
    @State private var lastDragDate: Date?
    @State private var lastDragX: CGFloat = 0
    /// 外层真实选中态的镜像：点按被外层拒绝/排队时透镜要滑回这里，
    /// 不能停在点到的位置假装已切换（v15 脱节根因）
    @State private var selectedMirror: Item = .home
    @State private var selectGeneration = 0

    /// 透镜吸附弹簧（Ma 规格1）：弹性弹簧带过冲回弹，不用 easeInOut
    private var lensSpring: Animation { .spring(response: 0.45, dampingFraction: 0.62) }

    /// 水滴形变（第十四版减量）：系统 interactive 玻璃自带弹性，
    /// 手写只留小幅——滑动拉长 scaleX 至多 1.08、scaleY 至多 0.95；
    /// 手指按住未拖动时挤压 scaleX 1.04、scaleY 0.97；停下弹簧回 1:1。
    /// 旧系统兜底时这套弹簧形变就是主要动效。
    private var lensScaleX: Double {
        if pressing && !dragging { return 1.04 }
        return 1 + 0.08 * stretch
    }
    private var lensScaleY: Double {
        if pressing && !dragging { return 0.97 }
        return 1 - 0.05 * stretch
    }

    private var ink: Color { overVideo ? .white : Color.primary }
    /// 水滴当前最接近的标签（滑动中高亮随之变化）
    private var highlighted: Item {
        Item(rawValue: min(max(Int(capsuleSlot.rounded()), 0), 3)) ?? .home
    }

    var body: some View {
        // 第十四版（Ma 规格）：底栏胶囊和加号按钮统一包进 GlassEffectContainer，
        // 系统自动处理玻璃融合和弹性；旧系统无容器，直接排布走兜底材质
        Group {
            if #available(iOS 26, *) {
                GlassEffectContainer(spacing: 20) {
                    HStack(spacing: 12) {
                        capsuleBar
                        plusButton
                    }
                }
            } else {
                HStack(spacing: 12) {
                    capsuleBar
                    plusButton
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("douyin.glassBottomBar")
        .onAppear { selectedMirror = selected; capsuleSlot = Double(selected.rawValue) }
        .onChange(of: selected) { _, new in
            selectedMirror = new
            if !dragging {
                animateLens(to: Double(new.rawValue))
            }
        }
    }

    /// 透镜边缘高光：左上最亮、右下渐暗，近似玻璃透镜的边缘折光（非真折射）
    private var lensEdge: LinearGradient {
        // Ma 规格4：描边亮度随速度变化，滑得越快边缘越亮
        let boost = 0.25 * stretch
        return LinearGradient(colors: [.white.opacity(min((overVideo ? 0.95 : 0.8) + boost, 1)),
                                .white.opacity(0.25 + boost),
                                .white.opacity(min((overVideo ? 0.55 : 0.35) + boost, 1))],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 左边四项玻璃胶囊：透镜滑动选择在这里面
    private var capsuleBar: some View {
        GeometryReader { geo in
            let slotW = geo.size.width / 4
            ZStack(alignment: .leading) {
                // 选中透镜：系统玻璃材质 + 渐变填充 + 边缘高光 + 顶部镜面反光，
                // 跟手滑动时放大，松手弹簧吸附到最近标签
                Capsule()
                    .fill(Color.white.opacity(0.04))
                    .frame(width: max(slotW - 10, 52), height: 54)
                    // 第十四版（Ma 规格）：透镜用系统 .regular.interactive() 玻璃，
                    // 在 GlassEffectContainer 内随选中状态变化自动融合/弹性；
                    // 不用静态第三方库（BarredEwe v9 黑块禁用）。
                    // regular 比 v13 clear 更不透明，是 Ma 指定规格。
                    .ddBottomGlassCapsule(interactive: true)
                    // Ma 规格4：随胶囊位置+速度移动的径向高光
                    .overlay {
                        Capsule().fill(RadialGradient(
                            colors: [.white.opacity(0.30 + 0.25 * stretch), .white.opacity(0)],
                            center: UnitPoint(x: 0.30 + 0.40 * (capsuleSlot / 3) + 0.18 * velocityNorm,
                                              y: 0.22),
                            startRadius: 2, endRadius: 46))
                        .allowsHitTesting(false)
                    }
                    // Ma 规格4：内阴影（不用 blur：压在视频上每帧重模糊是卡顿源，
                    // 改描边渐变只走 opacity），速度越快越明显
                    .overlay {
                        Capsule().stroke(LinearGradient(
                            colors: [.clear, .black.opacity(0.10 + 0.10 * stretch)],
                            startPoint: .top, endPoint: .bottom), lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .top) {
                        Capsule()
                            .fill(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0)],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(height: 22)
                            .padding(.horizontal, 10)
                            .padding(.top, 3)
                    }
                    .overlay(Capsule().stroke(lensEdge, lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                    .offset(x: capsuleSlot * slotW + 5)
                    .scaleEffect(x: lensScaleX, y: lensScaleY)
                    .animation(lensSpring, value: stretch)
                    .animation(lensSpring, value: pressing)
                    .animation(lensSpring, value: dragging)
                HStack(spacing: 0) {
                    label("首页", "house", .home)
                    label("朋友", "person.2", .friends)
                    label("消息", "bubble.left.and.bubble.right", .messages, badge: unread)
                    label("我", "person.crop.circle", .mine)
                }
            }
            .frame(width: geo.size.width, height: 64)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !pressing { pressing = true }
                        let slot = min(max(v.location.x / slotW - 0.5, 0), 3)
                        if abs(v.translation.width) > 6 { dragMoved = true }
                        if dragMoved {
                            dragging = true
                            capsuleSlot = slot
                            // Ma 规格2：按手指速度算拉长量，越快拉得越长（1.12–1.18）
                            let now = Date()
                            if let last = lastDragDate {
                                let dt = max(now.timeIntervalSince(last), 0.001)
                                let speed = Double(v.location.x - lastDragX) / dt
                                // 节流：变化太小不写状态，少触发整栏重渲染（切换卡顿优化）
                                let vn = min(max(speed / 900, -1), 1)
                                if abs(vn - velocityNorm) > 0.05 { velocityNorm = vn }
                                let a = abs(speed)
                                let st = a < 40 ? 0
                                    : min(0.66 + 0.34 * min((a - 40) / 760, 1), 1)
                                if abs(st - stretch) > 0.03 || st == 0 { stretch = st }
                            }
                            lastDragDate = now
                            lastDragX = v.location.x
                        }
                    }
                    .onEnded { v in
                        defer { dragging = false; dragMoved = false; pressing = false; lastDragDate = nil }
                        if !dragMoved {
                            let tapped = Int(min(max(v.location.x / slotW, 0), 3.99))
                            select(Item(rawValue: tapped) ?? selected)
                        } else {
                            select(highlighted)
                        }
                    }
            )
        }
        .frame(height: 64)
        // 第十四版（Ma 规格）：胶囊背景用系统 .regular 玻璃（非 interactive，
        // 交互弹性在透镜上），和透镜/加号同在 GlassEffectContainer 里融合；
        // 旧系统 UIVisualEffectView 兜底。不用第三方库，无黑块。
        .ddBottomGlassCapsule(interactive: false)
        .overlay(Capsule().stroke(lensEdge, lineWidth: 0.8))
        .overlay(alignment: .top) {
            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(height: 18)
                .padding(.horizontal, 24)
                .padding(.top, 2)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
    }

    /// 右边单独圆形玻璃 + 按钮
    private var plusButton: some View {
        Button(action: onPlus) {
            // 第十三版（Ma 规格6）：整个圆钮（底+高光+描边+图标）都在 label 里，
            // 按下整圆挤压回弹，不是只有图标动
            ZStack {
                Circle().fill(Color.white.opacity(0.04))
                Circle()
                    .fill(LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(height: 26)
                    .padding(.horizontal, 12)
                    .offset(y: -16)
                Circle().stroke(lensEdge, lineWidth: 0.8)
                Image(systemName: "plus")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(ink)
                    .shadow(color: .black.opacity(overVideo ? 0.4 : 0), radius: 3, y: 1)
            }
            .frame(width: 64, height: 64)
            .contentShape(Circle())
            // 第十四版（Ma 规格）：加号用系统 .regular.interactive() 圆形玻璃，
            // 玻璃加在整个圆钮容器上（加在底圆上会把 + 图标压暗，截图已验证）
            .ddBottomGlassCircle()
        }
        .buttonStyle(DDPlusPressStyle())
        .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
        .accessibilityLabel("发布作品")
        .accessibilityIdentifier("douyin.glassTab.plus")
    }

    /// 透镜滑到目标槽位：先按距离/当前速度给水滴拉长量，再弹簧滑过去并回 1:1
    private func animateLens(to target: Double) {
        let distance = abs(target - capsuleSlot)
        if distance > 0.01 {
            velocityNorm = target > capsuleSlot ? 1 : -1
            let s = max(stretch, min(0.66 + 0.17 * max(distance - 1, 0), 1))
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { stretch = s }
        }
        withAnimation(lensSpring) {
            capsuleSlot = target
            stretch = 0
            velocityNorm = 0
        }
    }

    private func select(_ item: Item) {
        // 先通知外层切页，再滑透镜；外层没切成（排队/拒绝）时滑回真实选中，
        // 透镜位置永远以 selected 为准，不乐观假装已切换
        switch item {
        case .home: onHome()
        case .friends: onFriends()
        case .messages: onMessages()
        case .mine: onMine()
        }
        animateLens(to: Double(item.rawValue))
        selectGeneration += 1
        let generation = selectGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard generation == selectGeneration, !dragging,
                  selectedMirror != item else { return }
            animateLens(to: Double(selectedMirror.rawValue))
        }
    }

    private func label(_ title: String, _ symbol: String, _ target: Item, badge: Int = 0) -> some View {
        let active = highlighted == target
        // 透镜放大：透镜越靠近这个标签，图标文字越大、略上浮
        let proximity = 1 - min(abs(capsuleSlot - Double(target.rawValue)), 1)
        return VStack(spacing: 2) {
            Image(systemName: active ? symbol + ".fill" : symbol)
                .font(.system(size: 21, weight: active ? .semibold : .regular))
            Text(title)
                .font(.system(size: 11, weight: active ? .bold : .regular))
        }
        .scaleEffect(1 + 0.16 * proximity)
        .offset(y: -2 * proximity)
        .foregroundStyle(active ? ink : ink.opacity(0.92))
        .shadow(color: .black.opacity(overVideo ? 0.45 : 0), radius: 3, y: 1)
        .overlay(alignment: .topTrailing) {
            if badge > 0 {
                Text(badge > 99 ? "99+" : String(badge))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 17, minHeight: 17)
                    .background(Capsule().fill(Color.pink))
                    .fixedSize()
                    .offset(x: 16, y: -6)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .contentShape(Rectangle())
        .accessibilityIdentifier("douyin.glassTab.\(title)")
        .accessibilityValue(selected == target ? "已选择" : "")
    }
}

// MARK: - 顶部液态玻璃频道栏（第十三版，Ma 录屏规格）

/// 原版抖音首页顶部：汉堡 + 横滑频道列表 + 搜索。
/// 频道列表装在液态玻璃悬浮胶囊条里（clear 玻璃+高光描边+顶部镜面反光，
/// 透出视频、无黑块无深色底），玻璃条不动、频道在里面横滑；
/// 汉堡/搜索是独立透明圆形玻璃按钮，按下挤压回弹；
/// 选中频道白色加粗 + 透镜底 + 下方白线。默认选中「推荐」并滚到可见位置。
struct DDGlassTopBar: View {
    static let channels = ["直播", "团购", "商城", "同城", "关注", "推荐", "精选", "短剧", "热点"]
    let selected: String
    let onSelect: (String) -> Void
    let onMenu: () -> Void
    let onSearch: () -> Void

    private var edge: LinearGradient {
        LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.25), .white.opacity(0.55)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        HStack(spacing: 10) {
            circleButton("line.3.horizontal", label: "菜单", id: "douyin.top.menu", action: onMenu)
            channelCapsule
            circleButton("magnifyingglass", label: "搜索", id: "douyin.search", action: onSearch)
        }
        .padding(.horizontal, 12)
    }

    private func circleButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.white.opacity(0.04))
                    .glassEffect(.clear, in: .circle)
                Circle().stroke(edge, lineWidth: 0.8)
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(DDPressSpringStyle())
        .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var channelCapsule: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Self.channels, id: \.self) { title in
                        Button { onSelect(title) } label: {
                            VStack(spacing: 2) {
                                Text(title)
                                    .font(.system(size: 16, weight: selected == title ? .bold : .medium))
                                    .foregroundStyle(.white.opacity(selected == title ? 1 : 0.72))
                                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                                    .lineLimit(1).fixedSize()
                                Capsule().fill(.white)
                                    .frame(width: 16, height: 3)
                                    .opacity(selected == title ? 1 : 0)
                            }
                            .frame(width: 54, height: 44)
                            .background {
                                if selected == title {
                                    Capsule().fill(Color.white.opacity(0.16))
                                        .overlay(Capsule().stroke(edge, lineWidth: 0.7))
                                        .padding(.vertical, 3)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(title)
                        .accessibilityIdentifier("douyin.channel.\(title)")
                        .accessibilityValue(selected == title ? "已选择" : "")
                    }
                }
                .padding(.horizontal, 6)
            }
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
            .onChange(of: selected) { _, new in
                withAnimation(.spring(response: 0.45, dampingFraction: 0.62)) {
                    proxy.scrollTo(new, anchor: .center)
                }
            }
        }
        .frame(height: 50)
        .background {
            Capsule().fill(Color.white.opacity(0.07))
                .glassEffect(.clear, in: .capsule)
        }
        .clipShape(Capsule())
        .overlay(Capsule().stroke(edge, lineWidth: 0.8))
        .overlay(alignment: .top) {
            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(height: 16)
                .padding(.horizontal, 28)
                .padding(.top, 2)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
    }
}
