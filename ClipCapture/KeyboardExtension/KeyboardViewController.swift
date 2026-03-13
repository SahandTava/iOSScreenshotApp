import UIKit
import CoreData

/// Custom keyboard extension that displays recent clips for insertion into any app.
///
/// This is the PRIMARY insertion surface for ClipCapture. It reads clips from
/// the shared Core Data store and lets users tap to insert text via textDocumentProxy.
///
/// Memory rules (30-70MB ceiling):
///   - Use UICollectionView (cell recycling), NEVER LazyVStack
///   - No image thumbnails — text only
///   - Fetch limit 50, batch size 10
///   - Monitor memory with os_proc_available_memory()
///   - [weak self] in ALL closures
class KeyboardViewController: UIInputViewController {

    // MARK: - Properties

    private var clipStore: ClipStore?
    private var collectionView: UICollectionView!
    private var clips: [NSManagedObject] = []
    private let sharedDefaults = UserDefaults(suiteName: AppConstants.appGroupID)

    /// Height of the clips carousel zone
    private let clipsZoneHeight: CGFloat = 70

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        // Set up clips carousel
        setupClipsCarousel()

        // Set up globe (keyboard switch) button
        setupGlobeButton()

        // Initialize Core Data connection (async, don't block keyboard display)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.initializeCoreData()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        // Set keyboard height (standard + clips zone)
        setKeyboardHeight()

        // Refresh clips
        refreshClips()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
    }

    // MARK: - Core Data Setup

    private func initializeCoreData() {
        // Check if Open Access is granted (required for App Group container access)
        guard FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppConstants.appGroupID
        ) != nil else {
            DispatchQueue.main.async { [weak self] in
                self?.showOpenAccessRequired()
            }
            return
        }

        let store = ClipStore()
        self.clipStore = store

        // Register for remote change notifications
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRemoteStoreChange),
            name: .NSPersistentStoreRemoteChange,
            object: store.persistentContainer.persistentStoreCoordinator
        )

        // Also listen for Darwin notification as a fast-path supplement
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.storeUpdated
        ) { [weak self] in
            DispatchQueue.main.async {
                self?.refreshClips()
            }
        }

        // Initial load
        DispatchQueue.main.async { [weak self] in
            self?.refreshClips()
        }
    }

    @objc private func handleRemoteStoreChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.refreshClips()
        }
    }

    // MARK: - Data Loading

    private func refreshClips() {
        guard let store = clipStore else { return }

        clips = store.fetchRecentClips(limit: 50)
        collectionView?.reloadData()
    }

    // MARK: - Clips Carousel Setup

    private func setupClipsCarousel() {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 140, height: 54)
        layout.minimumInteritemSpacing = 8
        layout.sectionInset = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.delegate = self
        collectionView.dataSource = self
        collectionView.register(ClipPillCell.self, forCellWithReuseIdentifier: ClipPillCell.reuseID)

        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.heightAnchor.constraint(equalToConstant: clipsZoneHeight - 8),
        ])
    }

    private func setupGlobeButton() {
        let globeButton = UIButton(type: .system)
        globeButton.translatesAutoresizingMaskIntoConstraints = false
        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        view.addSubview(globeButton)

        NSLayoutConstraint.activate([
            globeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            globeButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            globeButton.widthAnchor.constraint(equalToConstant: 40),
            globeButton.heightAnchor.constraint(equalToConstant: 40),
        ])
    }

    private func setKeyboardHeight() {
        let totalHeight = 216 + clipsZoneHeight // Standard portrait height + clips zone
        let heightConstraint = view.heightAnchor.constraint(equalToConstant: totalHeight)
        heightConstraint.priority = .defaultHigh
        heightConstraint.isActive = true
    }

    // MARK: - Open Access Warning

    private func showOpenAccessRequired() {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = "Enable Full Access in Settings to view clips"
        label.textColor = .secondaryLabel
        label.font = .systemFont(ofSize: 13)
        label.textAlignment = .center

        view.addSubview(label)

        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
        ])
    }

    // MARK: - Text Insertion

    private func insertClipText(_ clip: NSManagedObject) {
        guard let text = bestTextFromClip(clip), !text.isEmpty else { return }

        textDocumentProxy.insertText(text)

        // Light haptic confirmation
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }

    /// Extract the best available text from a clip's derivates
    private func bestTextFromClip(_ clip: NSManagedObject) -> String? {
        guard let derivates = clip.value(forKey: "derivates") as? Set<NSManagedObject> else {
            return nil
        }

        let priority: [String] = [
            AppConstants.DerivateType.vlmRefined.rawValue,
            AppConstants.DerivateType.documentStructured.rawValue,
            AppConstants.DerivateType.visionAccurate.rawValue,
            AppConstants.DerivateType.visionFast.rawValue,
        ]

        for type in priority {
            if let derivate = derivates.first(where: { ($0.value(forKey: "type") as? String) == type }),
               let text = derivate.value(forKey: "text") as? String,
               !text.isEmpty {
                return text
            }
        }

        return nil
    }

    // MARK: - Memory Management

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()

        // Aggressive cleanup under memory pressure
        clips = Array(clips.prefix(10)) // Keep only 10 most recent
        collectionView?.reloadData()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        DarwinNotificationCenter.shared.removeAllObservers()
    }
}

// MARK: - UICollectionViewDataSource

extension KeyboardViewController: UICollectionViewDataSource {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        // Check if there's a processing-in-progress indicator needed
        let isProcessing = sharedDefaults?.bool(forKey: AppConstants.UserDefaultsKeys.processingInProgress) ?? false
        return clips.count + (isProcessing ? 1 : 0)
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: ClipPillCell.reuseID,
            for: indexPath
        ) as! ClipPillCell

        let isProcessing = sharedDefaults?.bool(forKey: AppConstants.UserDefaultsKeys.processingInProgress) ?? false

        if isProcessing && indexPath.item == 0 {
            // Show processing indicator
            cell.configureAsProcessing()
        } else {
            let clipIndex = isProcessing ? indexPath.item - 1 : indexPath.item
            if clipIndex < clips.count {
                let clip = clips[clipIndex]
                let text = bestTextFromClip(clip) ?? ""
                let timestamp = clip.value(forKey: "timestamp") as? Date ?? Date()
                cell.configure(text: text, timestamp: timestamp)
            }
        }

        return cell
    }
}

// MARK: - UICollectionViewDelegate

extension KeyboardViewController: UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let isProcessing = sharedDefaults?.bool(forKey: AppConstants.UserDefaultsKeys.processingInProgress) ?? false
        let clipIndex = isProcessing ? indexPath.item - 1 : indexPath.item

        guard clipIndex >= 0 && clipIndex < clips.count else { return }

        insertClipText(clips[clipIndex])
    }
}
