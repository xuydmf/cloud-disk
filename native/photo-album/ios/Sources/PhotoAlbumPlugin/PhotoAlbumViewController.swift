import UIKit
import Photos

/// 相册视觉主题常量，与 Web 工作台设计系统保持一致。
private enum AlbumTheme {
    static let accent = UIColor(red: 91 / 255, green: 91 / 255, blue: 214 / 255, alpha: 1)
    static let accentSoft = UIColor(red: 91 / 255, green: 91 / 255, blue: 214 / 255, alpha: 0.12)
    static let canvas = UIColor(red: 247 / 255, green: 247 / 255, blue: 249 / 255, alpha: 1)
    static let textPrimary = UIColor(red: 20 / 255, green: 22 / 255, blue: 26 / 255, alpha: 1)
    static let textSecondary = UIColor(red: 82 / 255, green: 88 / 255, blue: 100 / 255, alpha: 1)
    static let disabledFill = UIColor(red: 230 / 255, green: 232 / 255, blue: 238 / 255, alpha: 1)
    static let disabledText = UIColor(red: 104 / 255, green: 112 / 255, blue: 125 / 255, alpha: 1)
    static let cellBorder = UIColor(red: 16 / 255, green: 18 / 255, blue: 22 / 255, alpha: 0.06)
}

/// 扩展触控热区的按钮，保证小图标按钮在视觉紧凑的同时满足 iOS 44pt 最小点击区域规范。
private final class HitAreaButton: UIButton {
    private let minTouchSize: CGFloat = 44

    /**
     * @author xuyaodong&ant
     * @date 2026/12/09 11:38
     * @description: 扩展按钮可点击区域至至少 44x44pt，提升移动端触控命中率。
     */
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (minTouchSize - bounds.width) / 2)
        let dy = max(0, (minTouchSize - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}

/// 自定义相册：按日期分组、三列缩略图、多选、LIVE/视频角标。
final class PhotoAlbumViewController: UIViewController {

    var onDone: (([PHAsset]) -> Void)?
    var onCancel: (() -> Void)?

    private let limit: Int
    private let imageManager = PHCachingImageManager()
    private var sections: [(day: Date, title: String, assets: [PHAsset])] = []
    private var selected: [PHAsset] = []
    private var selectedIDs = Set<String>()
    private var thumbnailSize = CGSize.zero
    private var finishing = false
    // 滑动多选：长按进入后，手指滑过的照片按同一方向连续勾选/取消
    private var slideSelecting = false
    private var slideSelectMode = true
    private var slideTouched = Set<String>()
    private let longPress = UILongPressGestureRecognizer()
    private let selectionFeedback = UISelectionFeedbackGenerator()

    private let layout: UICollectionViewFlowLayout
    private let collectionView: UICollectionView
    private let header = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let titleLabel = UILabel()
    private let closeButton = HitAreaButton(type: .system)
    private let bottomBar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let countLabel = UILabel()
    private let doneButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let emptyStack = UIStackView()

    private let headerBarHeight: CGFloat = 54
    private let bottomBarHeight: CGFloat = 64

    init(limit: Int) {
        self.limit = max(1, limit)
        let flow = UICollectionViewFlowLayout()
        self.layout = flow
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: flow)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .light
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        imageManager.stopCachingImagesForAllAssets()
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        imageManager.stopCachingImagesForAllAssets()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AlbumTheme.canvas
        setupUI()
        loadAssets()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        guard width > 0 else { return }

        updateCollectionInsets()

        let spacing: CGFloat = 4
        let columns = CGFloat(gridColumnCount(for: width))
        let itemWidth = floor((width - spacing * (columns + 1)) / columns)
        if abs(layout.itemSize.width - itemWidth) > 0.5 {
            layout.minimumLineSpacing = spacing
            layout.minimumInteritemSpacing = spacing
            layout.sectionInset = UIEdgeInsets(top: spacing, left: spacing, bottom: 12, right: spacing)
            layout.itemSize = CGSize(width: itemWidth, height: itemWidth)
            layout.headerReferenceSize = CGSize(width: width, height: 44)
            layout.invalidateLayout()
            thumbnailSize = CGSize(width: itemWidth * UIScreen.main.scale,
                                   height: itemWidth * UIScreen.main.scale)
            collectionView.reloadData()
        }
    }

    /**
     * @author xuyaodong&ant
     * @date 2026/12/09 11:38
     * @description: 根据当前容器宽度自适应相册网格列数，兼容竖屏手机、横屏及 iPad 视口。
     */
    private func gridColumnCount(for width: CGFloat) -> Int {
        if width >= 900 { return 6 }
        if width >= 680 { return 5 }
        if width >= 500 { return 4 }
        return 3
    }

    // MARK: - UI

    /**
     * @author xuyaodong&ant
     * @date 2026/11/30 17:41
     * @description: 同步列表上下安全区内边距，使相册内容在毛玻璃顶底栏下方平滑滚动。
     */
    private func updateCollectionInsets() {
        let topInset = view.safeAreaInsets.top + headerBarHeight
        let bottomInset = view.safeAreaInsets.bottom + bottomBarHeight
        if collectionView.contentInset.top != topInset || collectionView.contentInset.bottom != bottomInset {
            let wasAtTop = collectionView.contentOffset.y <= -collectionView.contentInset.top + 1
            collectionView.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
            collectionView.verticalScrollIndicatorInsets = collectionView.contentInset
            if wasAtTop {
                collectionView.contentOffset = CGPoint(x: 0, y: -topInset)
            }
        }
    }

    private func setupUI() {
        layout.minimumLineSpacing = 3
        layout.minimumInteritemSpacing = 3
        layout.sectionInset = UIEdgeInsets(top: 3, left: 3, bottom: 10, right: 3)
        layout.headerReferenceSize = CGSize(width: view.bounds.width, height: 42)

        collectionView.backgroundColor = AlbumTheme.canvas
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.alwaysBounceVertical = true
        collectionView.register(PhotoAlbumCell.self, forCellWithReuseIdentifier: PhotoAlbumCell.reuseID)
        collectionView.register(PhotoAlbumHeader.self,
                                forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                                withReuseIdentifier: PhotoAlbumHeader.reuseID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        longPress.minimumPressDuration = 0.2
        longPress.cancelsTouchesInView = true
        longPress.addTarget(self, action: #selector(handleLongPress(_:)))
        collectionView.addGestureRecognizer(longPress)

        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        titleLabel.text = "本地相册"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = AlbumTheme.textPrimary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        header.contentView.addSubview(titleLabel)

        let closeImage = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        closeButton.setImage(closeImage, for: .normal)
        closeButton.tintColor = AlbumTheme.textSecondary
        closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.06)
        closeButton.layer.cornerRadius = 16
        closeButton.accessibilityLabel = "关闭相册"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        header.contentView.addSubview(closeButton)

        let hairline = UIView()
        hairline.backgroundColor = UIColor.black.withAlphaComponent(0.08)
        hairline.translatesAutoresizingMaskIntoConstraints = false
        header.contentView.addSubview(hairline)

        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomBar)

        let barLine = UIView()
        barLine.backgroundColor = UIColor.black.withAlphaComponent(0.08)
        barLine.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.contentView.addSubview(barLine)

        countLabel.text = "已选 0 项"
        countLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        countLabel.textColor = AlbumTheme.textSecondary
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.contentView.addSubview(countLabel)

        doneButton.setTitle("添加", for: .normal)
        doneButton.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        doneButton.setTitleColor(.white, for: .normal)
        doneButton.setTitleColor(AlbumTheme.disabledText, for: .disabled)
        doneButton.backgroundColor = AlbumTheme.disabledFill
        doneButton.layer.cornerRadius = 21
        doneButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 22, bottom: 0, right: 22)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneButton.isEnabled = false
        doneButton.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.contentView.addSubview(doneButton)

        spinner.color = AlbumTheme.accent
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        setupEmptyView()

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: headerBarHeight),

            titleLabel.centerXAnchor.constraint(equalTo: header.contentView.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: header.contentView.bottomAnchor, constant: -headerBarHeight / 2),

            closeButton.trailingAnchor.constraint(equalTo: header.contentView.trailingAnchor, constant: -16),
            closeButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 32),
            closeButton.heightAnchor.constraint(equalToConstant: 32),

            hairline.leadingAnchor.constraint(equalTo: header.contentView.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: header.contentView.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: header.contentView.bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -bottomBarHeight),

            barLine.leadingAnchor.constraint(equalTo: bottomBar.contentView.leadingAnchor),
            barLine.trailingAnchor.constraint(equalTo: bottomBar.contentView.trailingAnchor),
            barLine.topAnchor.constraint(equalTo: bottomBar.contentView.topAnchor),
            barLine.heightAnchor.constraint(equalToConstant: 0.5),

            countLabel.leadingAnchor.constraint(equalTo: bottomBar.contentView.leadingAnchor, constant: 18),
            countLabel.centerYAnchor.constraint(equalTo: bottomBar.contentView.topAnchor, constant: bottomBarHeight / 2),

            doneButton.trailingAnchor.constraint(equalTo: bottomBar.contentView.trailingAnchor, constant: -16),
            doneButton.centerYAnchor.constraint(equalTo: countLabel.centerYAnchor),
            doneButton.heightAnchor.constraint(equalToConstant: 42),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            emptyStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    /**
     * @author xuyaodong&ant
     * @date 2026/11/30 17:41
     * @description: 构建相册空态视图，包含系统图标与主副提示文案。
     */
    private func setupEmptyView() {
        let iconView = UIImageView(image: UIImage(
            systemName: "photo.on.rectangle.angled",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 38, weight: .light)
        ))
        iconView.tintColor = AlbumTheme.disabledText

        let title = UILabel()
        title.text = "相册里还没有照片"
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = AlbumTheme.textPrimary

        let sub = UILabel()
        sub.text = "拍摄或保存照片后将自动显示在这里"
        sub.font = .systemFont(ofSize: 13)
        sub.textColor = AlbumTheme.textSecondary

        emptyStack.axis = .vertical
        emptyStack.alignment = .center
        emptyStack.spacing = 6
        emptyStack.isHidden = true
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStack.addArrangedSubview(iconView)
        emptyStack.setCustomSpacing(12, after: iconView)
        emptyStack.addArrangedSubview(title)
        emptyStack.addArrangedSubview(sub)
        view.addSubview(emptyStack)
    }

    // MARK: - Data

    private func loadAssets() {
        spinner.startAnimating()
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                        PHAssetMediaType.image.rawValue,
                                        PHAssetMediaType.video.rawValue)

        let result = PHAsset.fetchAssets(with: options)
        var buckets: [Date: [PHAsset]] = [:]
        result.enumerateObjects { asset, _, _ in
            let day = Calendar.current.startOfDay(for: asset.creationDate ?? Date())
            buckets[day, default: []].append(asset)
        }
        sections = buckets.keys.sorted(by: >).map { day in
            (day, Self.dayFormatter.string(from: day), buckets[day] ?? [])
        }
        spinner.stopAnimating()
        emptyStack.isHidden = !sections.isEmpty
        collectionView.reloadData()
    }

    private func updateBar(flash: Bool = false) {
        let count = selected.count
        let enabled = count > 0
        countLabel.text = "已选 \(count) 项"
        countLabel.textColor = enabled ? AlbumTheme.textPrimary : AlbumTheme.textSecondary
        doneButton.isEnabled = enabled
        doneButton.backgroundColor = enabled ? AlbumTheme.accent : AlbumTheme.disabledFill
        doneButton.setTitle(enabled ? "添加 \(count)" : "添加", for: .normal)
        if flash {
            countLabel.textColor = .systemRed
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.countLabel.textColor = self.selected.isEmpty ? AlbumTheme.textSecondary : AlbumTheme.textPrimary
            }
        }
    }

    @objc private func closeTapped() {
        guard !finishing else { return }
        finishing = true
        imageManager.stopCachingImagesForAllAssets()
        sections.removeAll()
        selected.removeAll()
        selectedIDs.removeAll()
        dismiss(animated: true) { [weak self] in
            self?.onCancel?()
        }
    }

    @objc private func doneTapped() {
        guard !finishing, !selected.isEmpty else { return }
        finishing = true
        let assets = selected
        imageManager.stopCachingImagesForAllAssets()
        sections.removeAll()
        selected.removeAll()
        selectedIDs.removeAll()
        // 关键：先关窗，再在插件里按需导出
        dismiss(animated: true) { [weak self] in
            self?.onDone?(assets)
        }
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    // MARK: - 多选辅助

    /// 切换某一张的选中态（不再有张数上限）
    private func setSelected(_ flag: Bool, at indexPath: IndexPath, animated: Bool = true) {
        let asset = sections[indexPath.section].assets[indexPath.item]
        if flag {
            guard !selectedIDs.contains(asset.localIdentifier) else { return }
            selected.append(asset)
            selectedIDs.insert(asset.localIdentifier)
        } else {
            if let idx = selected.firstIndex(where: { $0.localIdentifier == asset.localIdentifier }) {
                selected.remove(at: idx)
            }
            selectedIDs.remove(asset.localIdentifier)
        }
        if let cell = collectionView.cellForItem(at: indexPath) as? PhotoAlbumCell {
            cell.setSelected(selectedIDs.contains(asset.localIdentifier), animated: animated)
        }
        updateBar()
    }

    /// 长按进入滑动多选：按第一张的当前状态决定「选」还是「取消」，滑过即连续应用
    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            guard let ip = collectionView.indexPathForItem(at: point) else { return }
            let asset = sections[ip.section].assets[ip.item]
            slideSelectMode = !selectedIDs.contains(asset.localIdentifier)
            slideTouched.removeAll()
            slideSelecting = true
            collectionView.isScrollEnabled = false
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            applySlideSelection(at: point)
        case .changed:
            guard slideSelecting else { return }
            applySlideSelection(at: point)
        case .ended, .cancelled, .failed:
            slideSelecting = false
            collectionView.isScrollEnabled = true
            slideTouched.removeAll()
            updateBar()
        default:
            break
        }
    }

    private func applySlideSelection(at point: CGPoint) {
        guard let ip = collectionView.indexPathForItem(at: point) else { return }
        let asset = sections[ip.section].assets[ip.item]
        guard !slideTouched.contains(asset.localIdentifier) else { return }
        slideTouched.insert(asset.localIdentifier)
        setSelected(slideSelectMode, at: ip, animated: false)
    }

    /// 「全选当天」：该日期分组里全选或全部取消
    private func toggleDaySelection(section: Int) {
        let assets = sections[section].assets
        guard !assets.isEmpty else { return }
        let allSelected = assets.allSatisfy { selectedIDs.contains($0.localIdentifier) }
        if allSelected {
            for a in assets {
                if let idx = selected.firstIndex(where: { $0.localIdentifier == a.localIdentifier }) {
                    selected.remove(at: idx)
                }
                selectedIDs.remove(a.localIdentifier)
            }
        } else {
            for a in assets {
                if !selectedIDs.contains(a.localIdentifier) {
                    selected.append(a)
                    selectedIDs.insert(a.localIdentifier)
                }
            }
        }
        selectionFeedback.selectionChanged()
        collectionView.reloadSections(IndexSet(integer: section))
        updateBar()
    }
}

// MARK: - UICollectionView

extension PhotoAlbumViewController: UICollectionViewDataSource, UICollectionViewDelegate {

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        sections.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[section].assets.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PhotoAlbumCell.reuseID, for: indexPath) as! PhotoAlbumCell
        let asset = sections[indexPath.section].assets[indexPath.item]
        cell.configure(asset: asset,
                       selected: selectedIDs.contains(asset.localIdentifier),
                       imageManager: imageManager,
                       targetSize: thumbnailSize)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind,
                                                                     withReuseIdentifier: PhotoAlbumHeader.reuseID,
                                                                     for: indexPath) as! PhotoAlbumHeader
        let section = indexPath.section
        let assets = sections[section].assets
        header.title = sections[section].title
        header.countText = "\(assets.count)"
        let allSelected = !assets.isEmpty && assets.allSatisfy { selectedIDs.contains($0.localIdentifier) }
        header.selectAllTitle = allSelected ? "取消全选" : "全选"
        header.onSelectAll = { [weak self] in
            self?.toggleDaySelection(section: section)
        }
        return header
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        let asset = sections[indexPath.section].assets[indexPath.item]
        selectionFeedback.selectionChanged()
        setSelected(!selectedIDs.contains(asset.localIdentifier), at: indexPath)
    }
}

// MARK: - Cell

final class PhotoAlbumCell: UICollectionViewCell {

    static let reuseID = "PhotoAlbumCell"

    private let imageView = UIImageView()
    private let selectedOverlay = UIView()
    private let badgeContainer = UIView()
    private let badgeLabel = UILabel()
    private let checkCircle = UIView()
    private let checkImage = UIImageView()

    private(set) var assetID = ""
    private weak var manager: PHCachingImageManager?
    private var requestID: PHImageRequestID = PHInvalidImageRequestID

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.clipsToBounds = true
        contentView.layer.cornerRadius = 6
        contentView.layer.borderWidth = 0.5
        contentView.layer.borderColor = AlbumTheme.cellBorder.cgColor
        contentView.backgroundColor = UIColor(red: 235 / 255, green: 236 / 255, blue: 240 / 255, alpha: 1)
        isAccessibilityElement = true
        accessibilityTraits = .button

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(imageView)

        selectedOverlay.backgroundColor = AlbumTheme.accent.withAlphaComponent(0.14)
        selectedOverlay.layer.borderColor = AlbumTheme.accent.cgColor
        selectedOverlay.layer.borderWidth = 2.5
        selectedOverlay.layer.cornerRadius = 6
        selectedOverlay.isHidden = true
        selectedOverlay.isUserInteractionEnabled = false
        selectedOverlay.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(selectedOverlay)

        badgeContainer.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        badgeContainer.layer.cornerRadius = 5
        badgeContainer.isHidden = true
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(badgeContainer)

        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badgeLabel)

        checkCircle.layer.cornerRadius = 12
        checkCircle.layer.borderWidth = 1.75
        checkCircle.layer.borderColor = UIColor.white.cgColor
        checkCircle.layer.shadowColor = UIColor.black.cgColor
        checkCircle.layer.shadowOpacity = 0.28
        checkCircle.layer.shadowRadius = 3
        checkCircle.layer.shadowOffset = CGSize(width: 0, height: 1)
        checkCircle.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(checkCircle)

        checkImage.image = UIImage(systemName: "checkmark",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.5, weight: .bold))
        checkImage.tintColor = .white
        checkImage.isHidden = true
        checkImage.translatesAutoresizingMaskIntoConstraints = false
        checkCircle.addSubview(checkImage)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            selectedOverlay.topAnchor.constraint(equalTo: contentView.topAnchor),
            selectedOverlay.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            selectedOverlay.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            selectedOverlay.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            badgeContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            badgeContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            badgeContainer.heightAnchor.constraint(equalToConstant: 18),

            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 6),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -6),
            badgeLabel.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor),

            checkCircle.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            checkCircle.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            checkCircle.widthAnchor.constraint(equalToConstant: 24),
            checkCircle.heightAnchor.constraint(equalToConstant: 24),

            checkImage.centerXAnchor.constraint(equalTo: checkCircle.centerXAnchor),
            checkImage.centerYAnchor.constraint(equalTo: checkCircle.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if requestID != PHInvalidImageRequestID {
            manager?.cancelImageRequest(requestID)
        }
        requestID = PHInvalidImageRequestID
        imageView.image = nil
        assetID = ""
        badgeContainer.isHidden = true
        selectedOverlay.isHidden = true
        checkCircle.transform = .identity
    }

    /// 只更新勾选态，不重新请求缩略图（避免点一下闪一下）
    func setSelected(_ selected: Bool, animated: Bool = false) {
        selectedOverlay.isHidden = !selected
        checkCircle.backgroundColor = selected ? AlbumTheme.accent : UIColor.black.withAlphaComponent(0.28)
        checkImage.isHidden = !selected
        checkCircle.layer.borderColor = (selected ? UIColor.white : UIColor.white.withAlphaComponent(0.92)).cgColor
        accessibilityTraits = selected ? [.button, .selected] : .button

        guard animated else { return }
        UIView.animate(withDuration: 0.12, animations: {
            self.checkCircle.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
        }, completion: { _ in
            UIView.animate(withDuration: 0.24,
                           delay: 0,
                           usingSpringWithDamping: 0.58,
                           initialSpringVelocity: 0.8,
                           options: .allowUserInteraction) {
                self.checkCircle.transform = .identity
            }
        })
    }

    func configure(asset: PHAsset, selected: Bool, imageManager: PHCachingImageManager, targetSize: CGSize) {
        assetID = asset.localIdentifier
        manager = imageManager

        if asset.mediaType == .video {
            let total = Int(asset.duration.rounded())
            badgeLabel.text = String(format: "%d:%02d", total / 60, total % 60)
        } else if asset.mediaSubtypes.contains(.photoLive) {
            badgeLabel.text = "LIVE"
        } else {
            badgeLabel.text = nil
        }
        badgeContainer.isHidden = (badgeLabel.text ?? "").isEmpty
        setSelected(selected, animated: false)

        if requestID != PHInvalidImageRequestID {
            imageManager.cancelImageRequest(requestID)
        }
        guard targetSize.width > 0 else { return }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let id = asset.localIdentifier
        requestID = imageManager.requestImage(for: asset,
                                              targetSize: targetSize,
                                              contentMode: .aspectFill,
                                              options: options) { [weak self] image, _ in
            guard let self, self.assetID == id, let image else { return }
            self.imageView.image = image
        }
    }
}

// MARK: - Section header

final class PhotoAlbumHeader: UICollectionReusableView {

    static let reuseID = "PhotoAlbumHeader"

    private let label = UILabel()
    private let countLabel = UILabel()
    private let selectAllButton = HitAreaButton(type: .system)

    var title: String = "" {
        didSet { label.text = title }
    }
    var countText: String = "" {
        didSet { countLabel.text = countText }
    }
    var selectAllTitle: String = "全选" {
        didSet { selectAllButton.setTitle(selectAllTitle, for: .normal) }
    }
    var onSelectAll: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = AlbumTheme.canvas

        label.font = .systemFont(ofSize: 13.5, weight: .semibold)
        label.textColor = AlbumTheme.textPrimary
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = AlbumTheme.disabledText
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(countLabel)

        selectAllButton.setTitle("全选", for: .normal)
        selectAllButton.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
        selectAllButton.setTitleColor(AlbumTheme.accent, for: .normal)
        selectAllButton.backgroundColor = AlbumTheme.accentSoft
        selectAllButton.layer.cornerRadius = 12
        selectAllButton.contentEdgeInsets = UIEdgeInsets(top: 4, left: 11, bottom: 4, right: 11)
        selectAllButton.addTarget(self, action: #selector(selectAllTapped), for: .touchUpInside)
        selectAllButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(selectAllButton)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
            countLabel.centerYAnchor.constraint(equalTo: label.centerYAnchor),

            selectAllButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            selectAllButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            selectAllButton.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func selectAllTapped() {
        onSelectAll?()
    }
}
