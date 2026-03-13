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

    // Search
    private var searchBar: UITextField!
    private var searchBarContainer: UIView!
    private var searchToggleButton: UIButton!
    private var isSearchExpanded = false
    private var searchQuery: String?

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        setupToolbar()
        setupSearchBar()
        setupClipsCarousel()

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

        if let query = searchQuery, !query.isEmpty {
            clips = store.searchClips(query: query, limit: 50)
        } else {
            clips = store.fetchRecentClips(limit: 50)
        }
        collectionView?.reloadData()
    }

    // MARK: - Toolbar (Globe + Search Toggle)

    private func setupToolbar() {
        // Globe button (keyboard switch)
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

        // Search toggle button
        searchToggleButton = UIButton(type: .system)
        searchToggleButton.translatesAutoresizingMaskIntoConstraints = false
        searchToggleButton.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
        searchToggleButton.addTarget(self, action: #selector(toggleSearch), for: .touchUpInside)

        view.addSubview(searchToggleButton)

        NSLayoutConstraint.activate([
            searchToggleButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            searchToggleButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            searchToggleButton.widthAnchor.constraint(equalToConstant: 40),
            searchToggleButton.heightAnchor.constraint(equalToConstant: 40),
        ])
    }

    // MARK: - Search Bar

    private func setupSearchBar() {
        searchBarContainer = UIView()
        searchBarContainer.translatesAutoresizingMaskIntoConstraints = false
        searchBarContainer.backgroundColor = .secondarySystemBackground
        searchBarContainer.layer.cornerRadius = 8
        searchBarContainer.isHidden = true

        searchBar = UITextField()
        searchBar.translatesAutoresizingMaskIntoConstraints = false
        searchBar.placeholder = "Search clips..."
        searchBar.font = .systemFont(ofSize: 13)
        searchBar.clearButtonMode = .whileEditing
        searchBar.returnKeyType = .search
        searchBar.delegate = self
        searchBar.addTarget(self, action: #selector(searchTextChanged), for: .editingChanged)

        let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
        searchIcon.tintColor = .secondaryLabel
        searchIcon.frame = CGRect(x: 0, y: 0, width: 24, height: 16)
        searchIcon.contentMode = .scaleAspectFit
        let leftPadding = UIView(frame: CGRect(x: 0, y: 0, width: 28, height: 16))
        leftPadding.addSubview(searchIcon)
        searchBar.leftView = leftPadding
        searchBar.leftViewMode = .always

        searchBarContainer.addSubview(searchBar)
        view.addSubview(searchBarContainer)

        NSLayoutConstraint.activate([
            searchBarContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            searchBarContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            searchBarContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
            searchBarContainer.heightAnchor.constraint(equalToConstant: 34),

            searchBar.topAnchor.constraint(equalTo: searchBarContainer.topAnchor),
            searchBar.bottomAnchor.constraint(equalTo: searchBarContainer.bottomAnchor),
            searchBar.leadingAnchor.constraint(equalTo: searchBarContainer.leadingAnchor, constant: 4),
            searchBar.trailingAnchor.constraint(equalTo: searchBarContainer.trailingAnchor, constant: -4),
        ])
    }

    @objc private func toggleSearch() {
        isSearchExpanded.toggle()

        if isSearchExpanded {
            searchBarContainer.isHidden = false
            searchBar.becomeFirstResponder()
            searchToggleButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        } else {
            searchBarContainer.isHidden = true
            searchBar.resignFirstResponder()
            searchBar.text = nil
            searchQuery = nil
            searchToggleButton.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
            refreshClips()
        }
    }

    @objc private func searchTextChanged() {
        searchQuery = searchBar.text
        refreshClips()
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

    private func insertClipText(_ clip: NSManagedObject, stripNewlines: Bool = false) {
        guard var text = bestTextFromClip(clip), !text.isEmpty else { return }

        if stripNewlines {
            text = text.replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "  ", with: " ")
        }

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

    // MARK: - Context Menu

    private func contextMenuConfiguration(for clip: NSManagedObject) -> UIContextMenuConfiguration {
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self = self else { return UIMenu(title: "", children: []) }

            let insertSingleLine = UIAction(
                title: "Insert as Single Line",
                image: UIImage(systemName: "text.alignleft")
            ) { [weak self] _ in
                self?.insertClipText(clip, stripNewlines: true)
            }

            let insertWithBreaks = UIAction(
                title: "Insert with Line Breaks",
                image: UIImage(systemName: "text.justify")
            ) { [weak self] _ in
                self?.insertClipText(clip)
            }

            let copyToClipboard = UIAction(
                title: "Copy to Clipboard",
                image: UIImage(systemName: "doc.on.doc")
            ) { [weak self] _ in
                if let text = self?.bestTextFromClip(clip) {
                    UIPasteboard.general.string = text
                    let generator = UINotificationFeedbackGenerator()
                    generator.notificationOccurred(.success)
                }
            }

            let openInApp = UIAction(
                title: "Open in App",
                image: UIImage(systemName: "arrow.up.forward.app")
            ) { _ in
                if let clipID = clip.value(forKey: "id") as? UUID,
                   let url = URL(string: "clipcapture://clip/\(clipID.uuidString)") {
                    self.openURL(url)
                }
            }

            return UIMenu(title: "", children: [
                insertSingleLine,
                insertWithBreaks,
                copyToClipboard,
                openInApp,
            ])
        }
    }

    /// Open a URL from a keyboard extension (uses the shared UIApplication workaround)
    private func openURL(_ url: URL) {
        var responder: UIResponder? = self
        while let nextResponder = responder?.next {
            if let application = nextResponder as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = nextResponder
        }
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

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let isProcessing = sharedDefaults?.bool(forKey: AppConstants.UserDefaultsKeys.processingInProgress) ?? false
        let clipIndex = isProcessing ? indexPath.item - 1 : indexPath.item

        guard clipIndex >= 0 && clipIndex < clips.count else { return nil }

        return contextMenuConfiguration(for: clips[clipIndex])
    }
}

// MARK: - UITextFieldDelegate

extension KeyboardViewController: UITextFieldDelegate {

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
