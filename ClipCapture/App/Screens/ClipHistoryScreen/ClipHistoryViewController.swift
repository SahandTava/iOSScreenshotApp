import UIKit
import CoreData

/// Chronological list of all captured clips with search, swipe actions, and detail navigation.
final class ClipHistoryViewController: UIViewController {

    private let clipStore: ClipStore
    private var fetchedResultsController: NSFetchedResultsController<NSManagedObject>!
    private var tableView: UITableView!
    private let searchController = UISearchController(searchResultsController: nil)
    private var searchResults: [NSManagedObject] = []
    private var isSearching: Bool { searchController.isActive && !(searchController.searchBar.text?.isEmpty ?? true) }

    init(clipStore: ClipStore) {
        self.clipStore = clipStore
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Clips"
        view.backgroundColor = .systemBackground

        setupTableView()
        setupSearchController()
        setupFetchedResultsController()
        setupToolbar()

        // Listen for new clips
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.storeUpdated
        ) { [weak self] in
            DispatchQueue.main.async { self?.refreshData() }
        }
    }

    // MARK: - Setup

    private func setupTableView() {
        tableView = UITableView(frame: .zero, style: .plain)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.delegate = self
        tableView.dataSource = self
        tableView.register(ClipTableViewCell.self, forCellReuseIdentifier: ClipTableViewCell.reuseID)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 80

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupSearchController() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Search clips..."
        navigationItem.searchController = searchController
        definesPresentationContext = true
    }

    private func setupFetchedResultsController() {
        fetchedResultsController = clipStore.clipsFetchedResultsController()
        fetchedResultsController.delegate = self

        do {
            try fetchedResultsController.performFetch()
        } catch {
            // Handle error
        }
    }

    private func setupToolbar() {
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "trash"),
            style: .plain,
            target: self,
            action: #selector(clearAllTapped)
        )
    }

    private func refreshData() {
        try? fetchedResultsController.performFetch()
        tableView.reloadData()
    }

    // MARK: - Helpers

    private func clip(at indexPath: IndexPath) -> NSManagedObject {
        if isSearching {
            return searchResults[indexPath.row]
        }
        return fetchedResultsController.object(at: indexPath)
    }

    private func bestText(for clipObj: NSManagedObject) -> String {
        guard let derivates = clipObj.value(forKey: "derivates") as? Set<NSManagedObject> else {
            return "(no text)"
        }
        let priority = ["vlmRefined", "documentStructured", "visionAccurate", "visionFast"]
        for type in priority {
            if let d = derivates.first(where: { ($0.value(forKey: "type") as? String) == type }),
               let text = d.value(forKey: "text") as? String, !text.isEmpty {
                return text
            }
        }
        return "(no text)"
    }

    // MARK: - Actions

    @objc private func clearAllTapped() {
        let alert = UIAlertController(
            title: "Delete All Clips",
            message: "This will permanently delete all clips and source frames.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete All", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            let clips = self.clipStore.fetchRecentClips(limit: 100000)
            for clip in clips {
                if let id = clip.value(forKey: "id") as? UUID {
                    self.clipStore.permanentlyDeleteClip(id: id)
                }
            }
            self.refreshData()
        })
        present(alert, animated: true)
    }

    deinit {
        DarwinNotificationCenter.shared.removeObserver(name: AppConstants.Notifications.storeUpdated)
    }
}

// MARK: - UITableViewDataSource

extension ClipHistoryViewController: UITableViewDataSource {

    func numberOfSections(in tableView: UITableView) -> Int {
        return isSearching ? 1 : (fetchedResultsController.sections?.count ?? 0)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if isSearching {
            return searchResults.count
        }
        return fetchedResultsController.sections?[section].numberOfObjects ?? 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: ClipTableViewCell.reuseID, for: indexPath
        ) as! ClipTableViewCell

        let clipObj = clip(at: indexPath)
        let text = bestText(for: clipObj)
        let timestamp = clipObj.value(forKey: "timestamp") as? Date ?? Date()
        let mode = clipObj.value(forKey: "captureMode") as? String ?? "snap"
        let isFav = clipObj.value(forKey: "isFavorited") as? Bool ?? false

        // Load thumbnail if available
        var thumbnail: UIImage?
        if let framePath = clipObj.value(forKey: "sourceFramePath") as? String {
            let url = AppConstants.framesDirectoryURL.appendingPathComponent(framePath)
            if let data = try? Data(contentsOf: url) {
                thumbnail = UIImage(data: data)
            }
        }

        cell.configure(text: text, timestamp: timestamp, mode: mode, thumbnail: thumbnail, isFavorited: isFav)
        return cell
    }
}

// MARK: - UITableViewDelegate

extension ClipHistoryViewController: UITableViewDelegate {

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        let clipObj = clip(at: indexPath)
        let detailVC = ClipDetailViewController(clip: clipObj, clipStore: clipStore)
        navigationController?.pushViewController(detailVC, animated: true)
    }

    func tableView(
        _ tableView: UITableView,
        leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let clipObj = clip(at: indexPath)
        let text = bestText(for: clipObj)

        let copyAction = UIContextualAction(style: .normal, title: "Copy") { _, _, completion in
            UIPasteboard.general.string = text
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
            completion(true)
        }
        copyAction.backgroundColor = .systemBlue
        copyAction.image = UIImage(systemName: "doc.on.doc")

        return UISwipeActionsConfiguration(actions: [copyAction])
    }

    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let clipObj = clip(at: indexPath)

        let deleteAction = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, completion in
            if let id = clipObj.value(forKey: "id") as? UUID {
                self?.clipStore.softDeleteClip(id: id)
            }
            completion(true)
        }
        deleteAction.image = UIImage(systemName: "trash")

        let favAction = UIContextualAction(style: .normal, title: "Favorite") { [weak self] _, _, completion in
            guard let self = self else { return completion(false) }
            let isFav = clipObj.value(forKey: "isFavorited") as? Bool ?? false
            let context = self.clipStore.persistentContainer.newBackgroundContext()
            context.performAndWait {
                let fetchReq = NSFetchRequest<NSManagedObject>(entityName: "Clip")
                fetchReq.predicate = NSPredicate(format: "id == %@", (clipObj.value(forKey: "id") as! UUID) as CVarArg)
                fetchReq.fetchLimit = 1
                if let obj = try? context.fetch(fetchReq).first {
                    obj.setValue(!isFav, forKey: "isFavorited")
                    try? context.save()
                }
            }
            completion(true)
        }
        favAction.backgroundColor = .systemYellow
        favAction.image = UIImage(systemName: "star")

        return UISwipeActionsConfiguration(actions: [deleteAction, favAction])
    }
}

// MARK: - UISearchResultsUpdating

extension ClipHistoryViewController: UISearchResultsUpdating {

    func updateSearchResults(for searchController: UISearchController) {
        guard let query = searchController.searchBar.text, !query.isEmpty else {
            searchResults = []
            tableView.reloadData()
            return
        }

        // Search derivates and map back to clips
        let derivates = clipStore.searchClips(query: query, limit: 50)
        var seen = Set<UUID>()
        var clips: [NSManagedObject] = []
        for derivate in derivates {
            if let clip = derivate.value(forKey: "clip") as? NSManagedObject,
               let id = clip.value(forKey: "id") as? UUID,
               !seen.contains(id) {
                seen.insert(id)
                clips.append(clip)
            }
        }
        searchResults = clips
        tableView.reloadData()
    }
}

// MARK: - NSFetchedResultsControllerDelegate

extension ClipHistoryViewController: NSFetchedResultsControllerDelegate {

    func controllerDidChangeContent(_ controller: NSFetchedResultsController<any NSFetchRequestResult>) {
        tableView.reloadData()
    }
}
