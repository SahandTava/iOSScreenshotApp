import CoreData

/// Programmatic Core Data model definition.
///
/// We define the model in code rather than .xcdatamodeld to avoid binary file
/// conflicts and make the schema visible in source control. The model is
/// loaded via CoreDataModelProvider.managedObjectModel.
///
/// Entities:
///   - Clip: A captured screen frame and its metadata
///   - ClipDerivate: One text extraction result (there can be multiple per Clip)
enum CoreDataModelProvider {

    /// The managed object model for the ClipCapture store
    static let managedObjectModel: NSManagedObjectModel = {
        let model = NSManagedObjectModel()

        // ────────────────────────────────────────
        // Entity: Clip
        // ────────────────────────────────────────
        let clipEntity = NSEntityDescription()
        clipEntity.name = "Clip"
        clipEntity.managedObjectClassName = "Clip"

        let clipID = NSAttributeDescription()
        clipID.name = "id"
        clipID.attributeType = .UUIDAttributeType
        clipID.isOptional = false

        let clipTimestamp = NSAttributeDescription()
        clipTimestamp.name = "timestamp"
        clipTimestamp.attributeType = .dateAttributeType
        clipTimestamp.isOptional = false

        let clipSourceFramePath = NSAttributeDescription()
        clipSourceFramePath.name = "sourceFramePath"
        clipSourceFramePath.attributeType = .stringAttributeType
        clipSourceFramePath.isOptional = true

        let clipSourceFrameHash = NSAttributeDescription()
        clipSourceFrameHash.name = "sourceFrameHash"
        clipSourceFrameHash.attributeType = .integer64AttributeType
        clipSourceFrameHash.isOptional = false
        clipSourceFrameHash.defaultValue = Int64(0)

        let clipCaptureMode = NSAttributeDescription()
        clipCaptureMode.name = "captureMode"
        clipCaptureMode.attributeType = .stringAttributeType
        clipCaptureMode.isOptional = false
        clipCaptureMode.defaultValue = "snap"

        let clipDeviceOrientation = NSAttributeDescription()
        clipDeviceOrientation.name = "deviceOrientation"
        clipDeviceOrientation.attributeType = .integer16AttributeType
        clipDeviceOrientation.isOptional = false
        clipDeviceOrientation.defaultValue = Int16(0)

        let clipIsFavorited = NSAttributeDescription()
        clipIsFavorited.name = "isFavorited"
        clipIsFavorited.attributeType = .booleanAttributeType
        clipIsFavorited.isOptional = false
        clipIsFavorited.defaultValue = false

        let clipIsDeleted = NSAttributeDescription()
        clipIsDeleted.name = "isDeleted"
        clipIsDeleted.attributeType = .booleanAttributeType
        clipIsDeleted.isOptional = false
        clipIsDeleted.defaultValue = false

        // ────────────────────────────────────────
        // Entity: ClipDerivate
        // ────────────────────────────────────────
        let derivateEntity = NSEntityDescription()
        derivateEntity.name = "ClipDerivate"
        derivateEntity.managedObjectClassName = "ClipDerivate"

        let derivateID = NSAttributeDescription()
        derivateID.name = "id"
        derivateID.attributeType = .UUIDAttributeType
        derivateID.isOptional = false

        let derivateType = NSAttributeDescription()
        derivateType.name = "type"
        derivateType.attributeType = .stringAttributeType
        derivateType.isOptional = false

        let derivateText = NSAttributeDescription()
        derivateText.name = "text"
        derivateText.attributeType = .stringAttributeType
        derivateText.isOptional = false
        derivateText.defaultValue = ""

        let derivateConfidence = NSAttributeDescription()
        derivateConfidence.name = "confidence"
        derivateConfidence.attributeType = .floatAttributeType
        derivateConfidence.isOptional = false
        derivateConfidence.defaultValue = Float(0)

        let derivateBoundingBoxesJSON = NSAttributeDescription()
        derivateBoundingBoxesJSON.name = "boundingBoxesJSON"
        derivateBoundingBoxesJSON.attributeType = .stringAttributeType
        derivateBoundingBoxesJSON.isOptional = true

        let derivateStructuredDataJSON = NSAttributeDescription()
        derivateStructuredDataJSON.name = "structuredDataJSON"
        derivateStructuredDataJSON.attributeType = .stringAttributeType
        derivateStructuredDataJSON.isOptional = true

        let derivateLanguagePreset = NSAttributeDescription()
        derivateLanguagePreset.name = "languagePreset"
        derivateLanguagePreset.attributeType = .stringAttributeType
        derivateLanguagePreset.isOptional = true

        let derivateRecognitionLevel = NSAttributeDescription()
        derivateRecognitionLevel.name = "recognitionLevel"
        derivateRecognitionLevel.attributeType = .stringAttributeType
        derivateRecognitionLevel.isOptional = true

        let derivateProcessingTimeMs = NSAttributeDescription()
        derivateProcessingTimeMs.name = "processingTimeMs"
        derivateProcessingTimeMs.attributeType = .integer32AttributeType
        derivateProcessingTimeMs.isOptional = false
        derivateProcessingTimeMs.defaultValue = Int32(0)

        let derivateModelVersion = NSAttributeDescription()
        derivateModelVersion.name = "modelVersion"
        derivateModelVersion.attributeType = .stringAttributeType
        derivateModelVersion.isOptional = true

        let derivateCreatedAt = NSAttributeDescription()
        derivateCreatedAt.name = "createdAt"
        derivateCreatedAt.attributeType = .dateAttributeType
        derivateCreatedAt.isOptional = false

        // ────────────────────────────────────────
        // Relationships
        // ────────────────────────────────────────

        // Clip → ClipDerivate (one-to-many, cascade delete)
        let clipToDerivates = NSRelationshipDescription()
        clipToDerivates.name = "derivates"
        clipToDerivates.destinationEntity = derivateEntity
        clipToDerivates.minCount = 0
        clipToDerivates.maxCount = 0 // to-many
        clipToDerivates.deleteRule = .cascadeDeleteRule
        clipToDerivates.isOptional = true

        // ClipDerivate → Clip (many-to-one, nullify)
        let derivateToClip = NSRelationshipDescription()
        derivateToClip.name = "clip"
        derivateToClip.destinationEntity = clipEntity
        derivateToClip.minCount = 1
        derivateToClip.maxCount = 1 // to-one
        derivateToClip.deleteRule = .nullifyDeleteRule
        derivateToClip.isOptional = false

        // Set inverse relationships
        clipToDerivates.inverseRelationship = derivateToClip
        derivateToClip.inverseRelationship = clipToDerivates

        // ────────────────────────────────────────
        // Assign properties to entities
        // ────────────────────────────────────────

        clipEntity.properties = [
            clipID, clipTimestamp, clipSourceFramePath, clipSourceFrameHash,
            clipCaptureMode, clipDeviceOrientation, clipIsFavorited, clipIsDeleted,
            clipToDerivates
        ]

        derivateEntity.properties = [
            derivateID, derivateType, derivateText, derivateConfidence,
            derivateBoundingBoxesJSON, derivateStructuredDataJSON,
            derivateLanguagePreset, derivateRecognitionLevel,
            derivateProcessingTimeMs, derivateModelVersion, derivateCreatedAt,
            derivateToClip
        ]

        // ────────────────────────────────────────
        // Indexes for performance
        // ────────────────────────────────────────

        // Index on Clip.timestamp for chronological queries
        let timestampIndex = NSFetchIndexDescription(
            name: "byTimestamp",
            elements: [
                NSFetchIndexElementDescription(
                    property: clipTimestamp,
                    collationType: .binary
                )
            ]
        )

        // Index on Clip.sourceFrameHash for dedup
        let hashIndex = NSFetchIndexDescription(
            name: "bySourceFrameHash",
            elements: [
                NSFetchIndexElementDescription(
                    property: clipSourceFrameHash,
                    collationType: .binary
                )
            ]
        )

        clipEntity.indexes = [timestampIndex, hashIndex]

        // ────────────────────────────────────────
        // Assemble model
        // ────────────────────────────────────────
        model.entities = [clipEntity, derivateEntity]

        return model
    }()
}
