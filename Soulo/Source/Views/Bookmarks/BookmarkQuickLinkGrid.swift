import SwiftUI
import UIKit

/// Snapshot-backed so an iCloud edit or deletion cannot fault a stale cell or menu.
struct BookmarkQuickLinkGrid: UIViewControllerRepresentable {
    var items: [BookmarkListEntry]
    var foreground: Color
    var appearance = QuickLinkAppearance()
    var onOpen: (BookmarkListEntry) -> Void
    var onReorder: ([UUID]) -> Void
    var onAdd: (() -> Void)? = nil
    var onHold: ((BookmarkListEntry) -> Void)? = nil

    var onMenu: ((BookmarkListEntry, CGRect) -> Void)? = nil

    // The editable grid and the sheet must agree on the row count, including the Add cell.
    private struct Metrics {
        static let gap: CGFloat = 10
        static let inset: CGFloat = 16
        let cell: CGSize
        let columns: Int

        init(width: CGFloat, appearance: QuickLinkAppearance) {
            let font = UIFont.preferredFont(forTextStyle: .caption2)
            let usable = max(1, width - 2 * Self.inset)
            let labelWidth = appearance.showsNames ? font.pointSize * 4 : 0
            let minimum = max(44, appearance.tileWidth, labelWidth)
            columns = max(1, Int((usable + Self.gap) / (minimum + Self.gap)))
            cell = CGSize(width: max(1, floor((usable + Self.gap) / CGFloat(columns) - Self.gap)),
                          height: max(44, appearance.iconSize + (appearance.showsNames ? ceil(font.lineHeight) + 8 : 0)))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: UICollectionViewController, context: Context) -> CGSize? {
        guard onAdd != nil, let width = proposal.width, width.isFinite else { return nil }
        let metrics = Metrics(width: width, appearance: appearance)
        let rows = CGFloat(min(3, items.count / metrics.columns + 1))
        return CGSize(width: width, height: 2 * Metrics.inset + rows * metrics.cell.height + (rows - 1) * Metrics.gap)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UICollectionViewController {
        let layout = UICollectionViewFlowLayout()
        layout.minimumLineSpacing = 16; layout.minimumInteritemSpacing = 12
        if onAdd != nil {
            layout.minimumLineSpacing = Metrics.gap
            layout.minimumInteritemSpacing = Metrics.gap
            layout.sectionInset = UIEdgeInsets(top: Metrics.inset, left: Metrics.inset, bottom: Metrics.inset, right: Metrics.inset)
            layout.itemSize = CGSize(width: 44, height: 44)
        }
        let controller = UICollectionViewController(collectionViewLayout: layout)
        controller.installsStandardGestureForInteractiveMovement = false
        controller.view.backgroundColor = .clear
        let view: UICollectionView = controller.collectionView
        view.contentInsetAdjustmentBehavior = .never
        view.backgroundColor = .clear; view.isScrollEnabled = onAdd != nil
        view.dragInteractionEnabled = false
        view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "bookmark")
        view.dataSource = context.coordinator; view.delegate = context.coordinator
        let coordinator = context.coordinator
        view.addGestureRecognizer(coordinator.holdRecognizer)
        return controller
    }
    func updateUIViewController(_ controller: UICollectionViewController, context: Context) {
        let view: UICollectionView = controller.collectionView
        let old = context.coordinator.owner
        context.coordinator.owner = self
        guard items != context.coordinator.items || old.foreground != foreground || old.appearance != appearance else { return }
        context.coordinator.cancelMovement(in: view)
        context.coordinator.items = items
        view.reloadData(); view.collectionViewLayout.invalidateLayout()
    }

    @MainActor final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        lazy var holdRecognizer: UILongPressGestureRecognizer = {
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(Coordinator.hold(_:)))
            hold.minimumPressDuration = 0.3
            return hold
        }()
        var owner: BookmarkQuickLinkGrid
        var items: [BookmarkListEntry]
        private var pressed: (index: IndexPath, location: CGPoint)?
        private var moving = false
        init(_ owner: BookmarkQuickLinkGrid) { self.owner = owner; items = owner.items }

        func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count + (owner.onAdd == nil ? 0 : 1) }
        func collectionView(_ view: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier: "bookmark", for: indexPath)
            let managing = owner.onAdd != nil
            let item = items.indices.contains(indexPath.item) ? items[indexPath.item] : nil
            let foreground = owner.foreground
            let appearance = owner.appearance
            cell.contentConfiguration = UIHostingConfiguration {
                VStack(spacing: managing ? 6 : 8) {
                    if let item {
                        BookmarkFaviconView(urlString: item.urlString, size: appearance.iconSize, fillsTile: managing, title: item.title)
                            .frame(width: managing ? appearance.iconSize : 40, height: managing ? appearance.iconSize : 40)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: appearance.iconSize * 0.58, weight: .medium))
                            .foregroundStyle(Color.themePrimary)
                            .frame(width: appearance.iconSize, height: appearance.iconSize)
                            .background(Color.themePrimary.opacity(0.1), in: RoundedRectangle(cornerRadius: appearance.iconSize / 4))
                    }
                    if appearance.showsNames {
                        Text(item?.title ?? ToolText.text("cross_domain_add"))
                            .font(managing ? .caption2.weight(.medium) : .system(size: 11, weight: .medium))
                            .foregroundStyle(item == nil ? Color.themePrimary : foreground)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)
            }.margins(.all, 0)
            cell.backgroundColor = .clear
            cell.isAccessibilityElement = true
            cell.accessibilityTraits = .button
            cell.accessibilityLabel = item?.title ?? FeatureText.text("Add to Quick Links")
            cell.accessibilityIdentifier = item.map { (managing ? "quick-links.item." : "new-tab.quick-link.") + $0.id.uuidString } ?? "quick-links.add"
            cell.accessibilityCustomActions = nil
            if let item, let onHold = owner.onHold {
                var actions = [UIAccessibilityCustomAction(name: FeatureText.text("Remove from Quick Links")) { _ in
                    onHold(item)
                    return true
                }]
                for (offset, key) in [(-1, "layout_move_earlier"), (1, "layout_move_later")] {
                    let name = String(format: CustomizationText.text(key), item.title)
                    actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                        guard let self, let index = self.items.firstIndex(where: { $0.id == item.id }),
                              self.items.indices.contains(index + offset) else { return false }
                        var order = self.items.map(\.id)
                        order.swapAt(index, index + offset)
                        self.owner.onReorder(order)
                        return true
                    })
                }
                cell.accessibilityCustomActions = actions
            } else if let item, owner.onMenu != nil {
                cell.accessibilityCustomActions = [UIAccessibilityCustomAction(name: AppLocalization.string("show_more")) {
                    [weak self, weak view] _ in
                    guard let self, let view, let index = self.items.firstIndex(where: { $0.id == item.id }) else { return false }
                    self.showMenu(in: view, at: IndexPath(item: index, section: 0))
                    return true
                }]
            }
            return cell
        }
        func collectionView(_ view: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
            if owner.onAdd != nil {
                return Metrics(width: view.bounds.width, appearance: owner.appearance).cell
            }
            return CGSize(width: max(1, floor((view.bounds.width - 36) / 4)), height: owner.appearance.newTabHeight)
        }
        func collectionView(_ view: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            view.deselectItem(at: indexPath, animated: false)
            guard items.indices.contains(indexPath.item) else { owner.onAdd?(); return }
            owner.onOpen(items[indexPath.item])
        }
        private func showMenu(in view: UICollectionView, at index: IndexPath) {
            guard items.indices.contains(index.item), let cell = view.cellForItem(at: index) else { return }
            let frame = cell.frame.offsetBy(dx: -view.bounds.minX, dy: -view.bounds.minY)
            owner.onMenu?(items[index.item], frame)
        }

        // Use one recognizer for both actions in the manager. A system context
        // menu can consume the drag when the finger pauses before moving.
        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view as? UICollectionView else { return }
            let point = gesture.location(in: view)
            switch gesture.state {
            case .began:
                guard let index = view.indexPathForItem(at: point), items.indices.contains(index.item) else { return }
                pressed = (index, point)
                BrowserSwipeFeedback.menuOpened()
            case .changed:
                guard let pressed else { return }
                if !moving, hypot(point.x - pressed.location.x, point.y - pressed.location.y) > 6 {
                    moving = view.beginInteractiveMovementForItem(at: pressed.index)
                }
                if moving { view.updateInteractiveMovementTargetPosition(point) }
            case .ended:
                guard let pressed else { return }
                self.pressed = nil
                if moving {
                    moving = false
                    view.endInteractiveMovement()
                } else if items.indices.contains(pressed.index.item) {
                    let item = items[pressed.index.item]
                    if let onHold = owner.onHold {
                        onHold(item)
                    } else {
                        showMenu(in: view, at: pressed.index)
                    }
                }
            case .cancelled, .failed: cancelMovement(in: view)
            default: break
            }
        }

        func cancelMovement(in view: UICollectionView) {
            pressed = nil
            if moving { view.cancelInteractiveMovement(); moving = false }
        }

        func collectionView(_ view: UICollectionView, canMoveItemAt indexPath: IndexPath) -> Bool {
            items.indices.contains(indexPath.item)
        }

        func collectionView(_ view: UICollectionView, targetIndexPathForMoveOfItemFromOriginalIndexPath original: IndexPath,
                            atCurrentIndexPath current: IndexPath, toProposedIndexPath proposed: IndexPath) -> IndexPath {
            IndexPath(item: min(proposed.item, max(0, items.count - 1)), section: 0)
        }

        func collectionView(_ view: UICollectionView, moveItemAt source: IndexPath, to destination: IndexPath) {
            guard source != destination, items.indices.contains(source.item), items.indices.contains(destination.item) else { return }
            let item = items.remove(at: source.item)
            items.insert(item, at: destination.item)
            owner.onReorder(items.map(\.id))
        }
    }
}
