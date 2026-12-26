import SwiftUI
import UIKit

/// The guide: channels down the side, time across.
struct GuideView: View {
    let store: IPTVStore
    @Binding var group: IPTVStore.Group
    @Binding var held: Bool
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var focused: ProgrammeChoice?
    @State private var choice: ProgrammeChoice?

    var body: some View {
        let channels = store.channels(in: group, library: library)
        let back = channels.compactMap { $0.archive?.days }.max() ?? 0
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Menu(group.title) {
                    Picker("קטגוריה", selection: $group) {
                        ForEach([.favorites, .recents, .all] + store.groups.map(IPTVStore.Group.named)) { Text($0.title).tag($0) }
                    }
                }
                Menu(Programme.day(day)) {
                    Picker("יום", selection: $day) { ForEach(guideDays(back: back), id: \.self) { Text(Programme.day($0)).tag($0) } }
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let focused {
                        Text(focused.programme.name).font(.headline).lineLimit(1)
                        Text("\(focused.channel.title) · \(focused.programme.times) · \(focused.programme.details)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
            }
            .focusSection()
            .disabled(held)
            if channels.isEmpty {
                ContentUnavailableView("אין כאן ערוצים", systemImage: "tv")
            } else {
                GuideGrid(store: store, channels: channels, day: day, version: version, covered: router.playing != nil, hold: { held = $0 }, focus: { focused = $0 }, select: { choice = $0 })
                    .environment(\.layoutDirection, .leftToRight)
                    .id(group)
            }
        }
        .programmeDialog($choice) { programme in
            if let channel = choice?.channel { router.play(channel, in: channels, store: store, programme: programme) }
        }
    }

    /// Changes when the grid must be rebuilt.
    private var version: String { "\(store.guideState) \(store.preferences.guideHours) \(store.preferences.channelSort)" }
}

/// UIKit, because the grid can hold thousands of channels and scrolls both ways.
private struct GuideGrid: UIViewRepresentable {
    let store: IPTVStore
    let channels: [Channel]
    let day: Date
    let version: String
    let covered: Bool
    let hold: (Bool) -> Void
    let focus: (ProgrammeChoice) -> Void
    let select: (ProgrammeChoice) -> Void

    func makeUIView(context: Context) -> GuideGridView { GuideGridView() }

    func updateUIView(_ view: GuideGridView, context: Context) {
        view.focusChanged = focus
        view.selected = select
        view.hold = hold
        view.covered = covered
        view.show(channels, day: day, version: version, store: store)
    }
}

/// Time runs from right to left. Positions are mirrored here by hand, so that the pinned column and the
/// scrolling do not depend on how UIKit flips collection views.
final class GuideGridView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    static let rowHeight: CGFloat = 84, minute: CGFloat = 8, column: CGFloat = 330, header: CGFloat = 44
    /// Past midnight, so an evening can be followed to its end.
    static let hours = 30

    var focusChanged: (ProgrammeChoice) -> Void = { _ in }
    var selected: (ProgrammeChoice) -> Void = { _ in }

    private let layout = GuideLayout()
    private let grid: UICollectionView
    private let names = UICollectionView(frame: .zero, collectionViewLayout: NamesLayout())
    private let times = UIScrollView()
    private let nowLine = UIView()
    /// The names cannot be focused, so moving down onto them leads to the programmes.
    private let bridge = UIFocusGuide()
    private var channels: [Channel] = []
    private var rows: [[Programme]] = []
    private var day = Date.distantPast
    private var shown = ""
    private var needsNow = true
    private var clock: Timer?
    private var hadFocus = false
    /// Whether the player is in front.
    var covered = false {
        didSet {
            guard covered != oldValue else { return }
            if covered, hadFocus {
                DispatchQueue.main.async { self.hold(true) }
            } else if !covered {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.hold(false) }
            }
        }
    }
    /// Makes everything outside the grid unfocusable, so that the focus returns here when the player closes.
    var hold: (Bool) -> Void = { _ in }

    override init(frame: CGRect) {
        grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        for view in [grid, names, times] as [UIScrollView] {
            view.semanticContentAttribute = .forceLeftToRight
            view.backgroundColor = .clear
            view.contentInsetAdjustmentBehavior = .never
            view.showsHorizontalScrollIndicator = false
            view.showsVerticalScrollIndicator = false
            view.clipsToBounds = true
            addSubview(view)
        }
        grid.register(GuideCell.self, forCellWithReuseIdentifier: "cell")
        names.register(NameCell.self, forCellWithReuseIdentifier: "cell")
        grid.remembersLastFocusedIndexPath = true
        grid.dataSource = self
        grid.delegate = self
        names.dataSource = self
        names.isUserInteractionEnabled = false
        addLayoutGuide(bridge)
        bridge.preferredFocusEnvironments = [grid]
        NSLayoutConstraint.activate([bridge.topAnchor.constraint(equalTo: topAnchor), bridge.bottomAnchor.constraint(equalTo: bottomAnchor),
                                     bridge.rightAnchor.constraint(equalTo: rightAnchor), bridge.widthAnchor.constraint(equalToConstant: Self.column)])
        times.isUserInteractionEnabled = false
        nowLine.backgroundColor = .systemRed
        nowLine.layer.zPosition = 10
        nowLine.isUserInteractionEnabled = false
        grid.addSubview(nowLine)
        let width = CGFloat(Self.hours * 60) * Self.minute
        times.contentSize = CGSize(width: width, height: Self.header)
        for half in 0..<(Self.hours * 2) {
            let label = UILabel(frame: CGRect(x: width - CGFloat(half) * 30 * Self.minute - 150, y: 0, width: 146, height: Self.header))
            label.tag = half
            label.textAlignment = .right
            label.font = .monospacedDigitSystemFont(ofSize: 24, weight: .medium)
            label.textColor = .lightGray
            times.addSubview(label)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        clock?.invalidate()
        clock = nil
        guard window != nil else { return }
        clock = .scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.placeNow(); self?.recolour() } }
    }

    func show(_ channels: [Channel], day: Date, version: String, store: IPTVStore) {
        let key = "\(day) \(version) \(channels.count) \(channels.first?.id ?? "") \(channels.last?.id ?? "")"
        guard key != shown else { return }
        shown = key
        if self.day != day { needsNow = true }
        self.channels = channels
        self.day = day
        rows = channels.map { store.programmes(on: $0, from: day, to: day + Double(Self.hours) * 3600) }
        layout.day = day
        layout.rows = rows
        (names.collectionViewLayout as? NamesLayout)?.count = channels.count
        for case let label as UILabel in times.subviews { label.text = Programme.clock(day + Double(label.tag) * 1800) }
        grid.reloadData()
        names.reloadData()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width - Self.column, height = bounds.height - Self.header
        grid.frame = CGRect(x: 0, y: Self.header, width: width, height: height)
        names.frame = CGRect(x: width, y: Self.header, width: Self.column, height: height)
        times.frame = CGRect(x: 0, y: 0, width: width, height: Self.header)
        guard width > 0, !channels.isEmpty else { return }
        placeNow()
        if needsNow {
            needsNow = false
            // Today opens at the present, other days in the evening.
            let start = Calendar.current.isDateInToday(day) ? Date.now - 1800 : day + 19 * 3600
            let right = layout.x(start)
            grid.contentOffset = CGPoint(x: min(max(0, right - width), layout.width - width), y: grid.contentOffset.y)
            follow()
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // Inside the grid it would catch moves past the first programme.
        let inside = context.nextFocusedView?.isDescendant(of: grid) ?? false
        bridge.isEnabled = !inside
        // Dialogs and the player are outside the root view, and do not count as leaving the grid.
        if inside { hadFocus = true } else if let next = context.nextFocusedView, let root = window?.rootViewController?.view, next.isDescendant(of: root) { hadFocus = false }
    }

    private func placeNow() {
        let x = layout.x(.now)
        nowLine.isHidden = x < 0 || x > layout.width
        nowLine.frame = CGRect(x: x - 1.5, y: 0, width: 3, height: CGFloat(channels.count) * Self.rowHeight)
    }

    private func recolour() {
        for path in grid.indexPathsForVisibleItems { (grid.cellForItem(at: path) as? GuideCell).map { fill($0, path) } }
    }

    private func follow() {
        names.contentOffset.y = grid.contentOffset.y
        times.contentOffset.x = grid.contentOffset.x
    }

    // MARK: Collection view

    func scrollViewDidScroll(_ scrollView: UIScrollView) { follow() }
    func numberOfSections(in collectionView: UICollectionView) -> Int { collectionView === grid ? channels.count : 1 }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { collectionView === grid ? rows[section].count : channels.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: path)
        if let cell = cell as? GuideCell { fill(cell, path) }
        if let cell = cell as? NameCell { cell.show(channels[path.item]) }
        return cell
    }

    private func fill(_ cell: GuideCell, _ path: IndexPath) {
        guard rows.indices.contains(path.section), rows[path.section].indices.contains(path.item) else { return }
        cell.show(rows[path.section][path.item], replay: channels[path.section].canReplay(rows[path.section][path.item]))
    }

    private func choice(_ path: IndexPath) -> ProgrammeChoice { ProgrammeChoice(channel: channels[path.section], programme: rows[path.section][path.item]) }
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt path: IndexPath) { selected(choice(path)) }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        if let path = context.nextFocusedIndexPath { focusChanged(choice(path)) }
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        let visible = grid.bounds, time = layout.date(min(visible.maxX - 1, max(visible.minX + 1, layout.x(.now) + 1)))
        let row = min(max(0, Int((visible.minY / Self.rowHeight).rounded(.up))), rows.count - 1)
        guard row >= 0, let item = rows[row].firstIndex(where: { $0.contains(time) }) else { return nil }
        return IndexPath(item: item, section: row)
    }
}

private final class GuideAttributes: UICollectionViewLayoutAttributes {
    /// How much of the cell's start is scrolled out of sight, so its title can stay visible.
    var offscreen: CGFloat = 0
    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = super.copy(with: zone)
        (copy as? GuideAttributes)?.offscreen = offscreen
        return copy
    }
    override func isEqual(_ object: Any?) -> Bool { super.isEqual(object) && (object as? GuideAttributes)?.offscreen == offscreen }
}

private final class GuideLayout: UICollectionViewLayout {
    var day = Date.distantPast
    var rows: [[Programme]] = [] { didSet { invalidateLayout() } }
    let width = CGFloat(GuideGridView.hours * 60) * GuideGridView.minute

    func x(_ date: Date) -> CGFloat { width - CGFloat(date.timeIntervalSince(day) / 60) * GuideGridView.minute }
    func date(_ x: CGFloat) -> Date { day + Double((width - x) / GuideGridView.minute) * 60 }

    override class var layoutAttributesClass: AnyClass { GuideAttributes.self }
    override var collectionViewContentSize: CGSize { CGSize(width: width, height: CGFloat(rows.count) * GuideGridView.rowHeight) }
    // Only the title positions follow the scrolling.
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard rows.indices.contains(path.section), rows[path.section].indices.contains(path.item) else { return nil }
        let programme = rows[path.section][path.item], attributes = GuideAttributes(forCellWith: path)
        let right = min(width, x(programme.start)), left = max(0, x(programme.end))
        attributes.frame = CGRect(x: left + 2, y: CGFloat(path.section) * GuideGridView.rowHeight + 2, width: max(2, right - left - 4), height: GuideGridView.rowHeight - 4)
        if let visible = collectionView?.bounds.maxX, attributes.frame.minX < visible { attributes.offscreen = max(0, attributes.frame.maxX - visible) }
        return attributes
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard !rows.isEmpty else { return [] }
        let first = max(0, Int(rect.minY / GuideGridView.rowHeight)), last = min(rows.count - 1, Int(rect.maxY / GuideGridView.rowHeight))
        guard first <= last else { return [] }
        let start = date(rect.maxX), end = date(rect.minX)
        return (first...last).flatMap { row in
            rows[row].indices.filter { rows[row][$0].end > start && rows[row][$0].start < end }.compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: row)) }
        }
    }
}

private final class NamesLayout: UICollectionViewLayout {
    var count = 0 { didSet { invalidateLayout() } }
    override var collectionViewContentSize: CGSize { CGSize(width: GuideGridView.column, height: CGFloat(count) * GuideGridView.rowHeight) }
    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
        attributes.frame = CGRect(x: 8, y: CGFloat(path.item) * GuideGridView.rowHeight + 2, width: GuideGridView.column - 8, height: GuideGridView.rowHeight - 4)
        return attributes
    }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let first = max(0, Int(rect.minY / GuideGridView.rowHeight)), last = min(count - 1, Int(rect.maxY / GuideGridView.rowHeight))
        return first <= last ? (first...last).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) } : []
    }
}

private final class GuideCell: UICollectionViewCell {
    private let title = UILabel(), time = UILabel(), icon = UIImageView(image: UIImage(systemName: "clock.arrow.circlepath"))
    private var offscreen: CGFloat = 0
    private var colour = UIColor.clear, dimmed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 25, weight: .medium)
        time.font = .monospacedDigitSystemFont(ofSize: 19, weight: .regular)
        for label in [title, time] { label.textAlignment = .right; contentView.addSubview(label) }
        contentView.addSubview(icon)
        contentView.layer.cornerRadius = 10
        contentView.clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ programme: Programme, replay: Bool) {
        title.text = programme.name
        time.text = programme.end.timeIntervalSince(programme.start) < 25 * 60 ? Programme.clock(programme.start) : programme.times
        let past = programme.end <= .now
        icon.isHidden = !(past && replay)
        dimmed = programme.isBlank || (past && !replay)
        colour = programme.contains(.now) ? UIColor(red: 0.13, green: 0.35, blue: 0.62, alpha: 1) : UIColor(white: past ? 0.13 : 0.2, alpha: 1)
        accessibilityLabel = "\(programme.name), \(programme.times)"
        isAccessibilityElement = true
        paint()
    }

    override func apply(_ attributes: UICollectionViewLayoutAttributes) {
        super.apply(attributes)
        offscreen = (attributes as? GuideAttributes)?.offscreen ?? 0
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let right = bounds.width - offscreen - 14, width = max(0, right - 14)
        title.frame = CGRect(x: right - width, y: 10, width: width, height: 32)
        time.frame = CGRect(x: right - width, y: 44, width: width, height: 24)
        icon.frame = CGRect(x: 12, y: 47, width: 20, height: 20)
        if width < 210 { icon.frame.origin.x = -40 }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations(paint)
    }

    private func paint() {
        contentView.backgroundColor = isFocused ? .white : colour
        let text: UIColor = isFocused ? .black : dimmed ? .gray : .white
        title.textColor = text
        time.textColor = text.withAlphaComponent(0.7)
        icon.tintColor = time.textColor
    }
}

private final class NameCell: UICollectionViewCell {
    func show(_ channel: Channel) {
        contentConfiguration = UIHostingConfiguration {
            HStack(spacing: 12) {
                Text(channel.number, format: .number.grouping(.never)).font(.system(size: 19)).foregroundStyle(.secondary)
                AsyncImage(url: channel.item.artwork) { $0.resizable().scaledToFit() } placeholder: { Color.clear }.frame(width: channel.item.artwork == nil ? 0 : 64, height: 44)
                Text(channel.title).font(.system(size: 24, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 0)
            }
            .environment(\.layoutDirection, .rightToLeft)
        }
        .margins(.all, 8)
    }
}
