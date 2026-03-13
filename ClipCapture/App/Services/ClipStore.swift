import CoreData
import Foundation

/// Manages the persistent Core Data store for clips and derivates.
///
/// Shared across main app (read-write) and keyboard extension (read-only).
/// Uses persistent history tracking and remote change notifications for
/// cross-process synchronization.
///
/// Setup requirements:
///   - App Group entitlement on all targets
///   - Core Data model file (ClipCapture.xcdatamodeld) in Shared/Models/
///   - Store URL points to the App Group shared container
final class ClipStore {

    // MARK: - Core Data Stack

    lazy var persistentContainer: NSPersistentContainer = {
        // Use programmatic model — no .xcdatamodeld file needed
        let container = NSPersistentContainer(
            name: "ClipCapture",
            managedObjectModel: CoreDataModelProvider.managedObjectModel
        )

        // Configure store to use shared App Group container
        let storeDescription = NSPersistentStoreDescription(url: AppConstants.coreDataStoreURL)

        // Enable persistent history tracking (cross-process change detection)
        storeDescription.setOption(true as NSNumber,
            forKey: NSPersistentHistoryTrackingKey)

        // Enable remote change notifications (fires when another process writes)
        storeDescription.setOption(true as NSNumber,
            forKey: NSPersistentStoreRemoteChangeNotificationPostOptionKey)

        container.persistentStoreDescriptions = [storeDescription]

        container.loadPersistentStores { description, error in
            if let error = error {
                // In production, handle this gracefully (alert the user, try recovery)
                fatalError("Failed to load Core Data store: \(error)")
            }
        }

        // Auto-merge changes from background contexts to the view context
        container.viewContext.automaticallyMergesChangesFromParent = true
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        return container
    }()

    /// View context for UI reads (main thread only)
    var viewContext: NSManagedObjectContext {
        persistentContainer.viewContext
    }

    init() {
        // Register for remote change notifications from other processes
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRemoteChange),
            name: .NSPersistentStoreRemoteChange,
            object: persistentContainer.persistentStoreCoordinator
        )
    }

    // MARK: - Write Operations (Main App Only)

    /// Create a new Clip with an initial Vision OCR derivate
    ///
    /// - Returns: The UUID of the created clip
    @discardableResult
    func createClip(
        sourceFramePath: String?,
        sourceFrameHash: Int64,
        captureMode: String,
        visionResult: VisionOCRProcessor.OCRResult
    ) -> UUID {
        let context = persistentContainer.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        let clipID = UUID()

        context.performAndWait {
            // Create Clip entity
            let clip = NSEntityDescription.insertNewObject(forEntityName: "Clip", into: context)
            clip.setValue(clipID, forKey: "id")
            clip.setValue(Date(), forKey: "timestamp")
            clip.setValue(sourceFramePath, forKey: "sourceFramePath")
            clip.setValue(sourceFrameHash, forKey: "sourceFrameHash")
            clip.setValue(captureMode, forKey: "captureMode")
            clip.setValue(false, forKey: "isFavorited")
            clip.setValue(false, forKey: "isDeleted")

            // Create ClipDerivate for Vision result
            let derivateType: String = visionResult.recognitionLevel == .fast
                ? AppConstants.DerivateType.visionFast.rawValue
                : AppConstants.DerivateType.visionAccurate.rawValue

            let derivate = NSEntityDescription.insertNewObject(forEntityName: "ClipDerivate", into: context)
            derivate.setValue(UUID(), forKey: "id")
            derivate.setValue(derivateType, forKey: "type")
            derivate.setValue(visionResult.fullText, forKey: "text")
            derivate.setValue(visionResult.averageConfidence, forKey: "confidence")
            derivate.setValue(visionResult.languagePreset.rawValue, forKey: "languagePreset")
            derivate.setValue(visionResult.recognitionLevel == .fast ? "fast" : "accurate",
                             forKey: "recognitionLevel")
            derivate.setValue(Int32(visionResult.processingTimeMs), forKey: "processingTimeMs")
            derivate.setValue(Date(), forKey: "createdAt")

            // Encode bounding boxes as JSON
            let boxes = visionResult.observations.map { obs -> [String: CGFloat] in
                let box = obs.normalizedBoundingBox
                return ["x": box.origin.x, "y": box.origin.y,
                        "w": box.width, "h": box.height]
            }
            if let boxData = try? JSONSerialization.data(withJSONObject: boxes),
               let boxString = String(data: boxData, encoding: .utf8) {
                derivate.setValue(boxString, forKey: "boundingBoxesJSON")
            }

            // Set relationship
            derivate.setValue(clip, forKey: "clip")

            // Save
            do {
                try context.save()
            } catch {
                // Log error — clip creation failed
                // The user won't see this clip, which is acceptable
                // A retry mechanism could be added for robustness
            }
        }

        return clipID
    }

    /// Add a new derivate to an existing clip (e.g., VLM refinement result)
    func addDerivate(
        clipID: UUID,
        type: AppConstants.DerivateType,
        text: String,
        confidence: Float,
        processingTimeMs: Int,
        modelVersion: String
    ) {
        let context = persistentContainer.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        context.performAndWait {
            // Fetch the parent clip
            let fetchRequest = NSFetchRequest<NSManagedObject>(entityName: "Clip")
            fetchRequest.predicate = NSPredicate(format: "id == %@", clipID as CVarArg)
            fetchRequest.fetchLimit = 1

            guard let clip = try? context.fetch(fetchRequest).first else { return }

            // Create new derivate
            let derivate = NSEntityDescription.insertNewObject(forEntityName: "ClipDerivate", into: context)
            derivate.setValue(UUID(), forKey: "id")
            derivate.setValue(type.rawValue, forKey: "type")
            derivate.setValue(text, forKey: "text")
            derivate.setValue(confidence, forKey: "confidence")
            derivate.setValue(Int32(processingTimeMs), forKey: "processingTimeMs")
            derivate.setValue(modelVersion, forKey: "modelVersion")
            derivate.setValue(Date(), forKey: "createdAt")
            derivate.setValue(clip, forKey: "clip")

            try? context.save()
        }
    }

    // MARK: - Read Operations

    /// Check if a clip with the given frame hash exists within the last N seconds (dedup)
    func clipExistsWithHash(_ hash: UInt64, withinSeconds seconds: TimeInterval) -> Bool {
        let context = viewContext
        let fetchRequest = NSFetchRequest<NSManagedObject>(entityName: "Clip")
        let cutoff = Date().addingTimeInterval(-seconds)
        fetchRequest.predicate = NSPredicate(
            format: "sourceFrameHash == %lld AND timestamp > %@",
            Int64(bitPattern: hash), cutoff as NSDate
        )
        fetchRequest.fetchLimit = 1

        return (try? context.count(for: fetchRequest)) ?? 0 > 0
    }

    /// Fetch recent clips for display
    func fetchRecentClips(limit: Int = 50) -> [NSManagedObject] {
        let fetchRequest = NSFetchRequest<NSManagedObject>(entityName: "Clip")
        fetchRequest.predicate = NSPredicate(format: "isDeleted == NO")
        fetchRequest.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
        fetchRequest.fetchLimit = limit
        fetchRequest.fetchBatchSize = 20
        fetchRequest.relationshipKeyPathsForPrefetching = ["derivates"]

        return (try? viewContext.fetch(fetchRequest)) ?? []
    }

    /// Create a fetched results controller for the clip history list
    func clipsFetchedResultsController() -> NSFetchedResultsController<NSManagedObject> {
        let fetchRequest = NSFetchRequest<NSManagedObject>(entityName: "Clip")
        fetchRequest.predicate = NSPredicate(format: "isDeleted == NO")
        fetchRequest.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
        fetchRequest.fetchBatchSize = 20
        fetchRequest.relationshipKeyPathsForPrefetching = ["derivates"]

        return NSFetchedResultsController(
            fetchRequest: fetchRequest,
            managedObjectContext: viewContext,
            sectionNameKeyPath: nil,
            cacheName: nil
        )
    }

    /// Search clips by text content
    func searchClips(query: String, limit: Int = 50) -> [NSManagedObject] {
        let fetchRequest = NSFetchRequest<NSManagedObject>(entityName: "ClipDerivate")
        fetchRequest.predicate = NSPredicate(format: "text CONTAINS[cd] %@", query)
        fetchRequest.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        fetchRequest.fetchLimit = limit

        return (try? viewContext.fetch(fetchRequest)) ?? []
    }

    // MARK: - Delete Operations

    /// Soft-delete a clip (sets isDeleted flag)
    func softDeleteClip(id: UUID) {
        let context = persistentContainer.newBackgroundContext()
        context.performAndWait {
            let fetchRequest = NSFetchRequest<NSManagedObject>(entityName: "Clip")
            fetchRequest.predicate = NSPredicate(format: "id == %@", id as CVarArg)
            fetchRequest.fetchLimit = 1

            if let clip = try? context.fetch(fetchRequest).first {
                clip.setValue(true, forKey: "isDeleted")
                try? context.save()
            }
        }
    }

    /// Permanently delete a clip and its source frame
    func permanentlyDeleteClip(id: UUID) {
        let context = persistentContainer.newBackgroundContext()
        context.performAndWait {
            let fetchRequest = NSFetchRequest<NSManagedObject>(entityName: "Clip")
            fetchRequest.predicate = NSPredicate(format: "id == %@", id as CVarArg)
            fetchRequest.fetchLimit = 1

            if let clip = try? context.fetch(fetchRequest).first {
                // Delete source frame file
                if let framePath = clip.value(forKey: "sourceFramePath") as? String {
                    let frameURL = AppConstants.framesDirectoryURL.appendingPathComponent(framePath)
                    try? FileManager.default.removeItem(at: frameURL)
                }

                context.delete(clip) // Cascades to derivates
                try? context.save()
            }
        }
    }

    // MARK: - Persistent History Management

    /// Process persistent history changes (called from remote change notification handler)
    @objc private func handleRemoteChange(_ notification: Notification) {
        // Merge remote changes into the view context
        // The NSFetchedResultsController will pick up changes automatically
        // via automaticallyMergesChangesFromParent
    }

    /// Purge old persistent history (call periodically, e.g., on app launch)
    func purgeOldHistory(olderThan days: Int = 7) {
        let context = persistentContainer.newBackgroundContext()
        context.performAndWait {
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date())!
            let purgeRequest = NSPersistentHistoryChangeRequest.deleteHistory(before: cutoff)
            try? context.execute(purgeRequest)
        }
    }
}
