import AppKit
import ImageIO
import SQLite3
import Vision

enum HistoryKind: String, Codable, CaseIterable {
    case question, translation

    var title: String {
        switch self {
        case .question: "提问"
        case .translation: "翻译"
        }
    }
}

enum HistoryTurnStatus: String, Codable {
    case pending, completed, cancelled, failed, interrupted

    var title: String {
        switch self {
        case .pending: "进行中"
        case .completed: "已完成"
        case .cancelled: "已取消"
        case .failed: "失败"
        case .interrupted: "已中断"
        }
    }
}

struct HistoryTurn: Codable, Identifiable {
    let id: String
    let kind: HistoryKind
    let question: String
    let language: String?
    let date: Date
    var answer: String
    var status: HistoryTurnStatus
    var error: String?
}

struct HistoryRecord: Codable, Identifiable {
    let id: UUID
    let createdAt: Date
    var updatedAt: Date
    let imageName: String
    var ocrText: String
    var starredAt: Date?
    var turns: [HistoryTurn]

    var kind: HistoryKind { turns.first?.kind ?? .question }

    var title: String {
        if kind == .translation, let firstLine = ocrText.split(whereSeparator: \.isNewline).first {
            return String(firstLine.prefix(200))
        }
        return turns.first?.question ?? imageName
    }

    var shortAnswer: String {
        guard let turn = turns.last else { return "" }
        let preview = turn.answer.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !preview.isEmpty { return String(preview.prefix(200)) }
        return turn.error ?? turn.status.title
    }
}

private enum HistoryStorageError: LocalizedError {
    case database(String)
    case missingRecord
    case missingTurn
    case invalidImage

    var errorDescription: String? {
        switch self {
        case .database(let message): "历史数据库操作失败：\(message)"
        case .missingRecord: "找不到该历史记录。"
        case .missingTurn: "找不到该问答。"
        case .invalidImage: "无法保存历史截图。"
        }
    }
}

/// One database row contains the conversation for one screenshot. Replacing the row is atomic.
/// The original screenshot is copied out of the transient model-request directory at first submission.
@MainActor
final class HistoryStore {
    private let imageDirectory: URL
    private var database: OpaquePointer?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let thumbnails = NSCache<NSUUID, NSImage>()
    private let ocrQueue = DispatchQueue(label: "local.screenask.history.ocr", qos: .utility)
    private var ocrComplete: Set<UUID> = []
    private var ocrScheduled: Set<UUID> = []
    private(set) var records: [HistoryRecord] = []
    var onChange: (() -> Void)?

    init(directory: URL? = nil) throws {
        let manager = FileManager.default
        let root = try directory ?? manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
            .appendingPathComponent("ScreenAsk/History", isDirectory: true)
        imageDirectory = root.appendingPathComponent("Images", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.createDirectory(at: imageDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        thumbnails.totalCostLimit = 12 * 1024 * 1024
        let path = root.appendingPathComponent("History.sqlite3").path
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开数据库"
            sqlite3_close(handle)
            throw HistoryStorageError.database(message)
        }
        database = handle
        do {
            sqlite3_busy_timeout(handle, 2500)
            try execute("PRAGMA journal_mode=WAL;")
            try execute("PRAGMA synchronous=FULL;")
            try execute("""
                CREATE TABLE IF NOT EXISTS history_records (
                    id TEXT PRIMARY KEY NOT NULL,
                    payload BLOB NOT NULL,
                    ocr_complete INTEGER NOT NULL DEFAULT 0
                );
                """)
            try loadRecords()
            try recoverInterruptedTurns()
        } catch {
            sqlite3_close(handle)
            database = nil
            throw error
        }
        for record in records { scheduleOCR(for: record.id) }
    }

    deinit { sqlite3_close(database) }

    func record(_ id: UUID) -> HistoryRecord? {
        records.first { $0.id == id }
    }

    func imageURL(for id: UUID) -> URL {
        imageDirectory.appendingPathComponent(id.uuidString + ".png")
    }

    func image(for id: UUID) -> NSImage? {
        NSImage(contentsOf: imageURL(for: id))
    }

    func thumbnail(for id: UUID) -> NSImage? {
        let key = id as NSUUID
        if let cached = thumbnails.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(imageURL(for: id) as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 160,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let size = NSSize(width: thumbnail.width, height: thumbnail.height)
        let image = NSImage(cgImage: thumbnail, size: size)
        thumbnails.setObject(image, forKey: key, cost: thumbnail.width * thumbnail.height * 4)
        return image
    }

    /// Idempotently add a submitted question/translation to an existing conversation or start one.
    func begin(recordID: UUID, imageFile: URL, imageName: String, turn: HistoryTurn) throws {
        let existing = record(recordID)
        if existing?.turns.contains(where: { $0.id == turn.id }) == true { return }
        var updated = existing ?? HistoryRecord(id: recordID, createdAt: turn.date, updatedAt: turn.date,
                                                imageName: imageName, ocrText: "", starredAt: nil, turns: [])
        updated.turns.append(turn)
        updated.updatedAt = max(updated.updatedAt, turn.date)

        let destination = imageURL(for: recordID)
        let needsImage = !FileManager.default.fileExists(atPath: destination.path)
        if needsImage {
            let data = try Data(contentsOf: imageFile)
            guard !data.isEmpty else { throw HistoryStorageError.invalidImage }
            try data.write(to: destination, options: .atomic)
        }
        do {
            try save(updated)
        } catch {
            // Remove a newly written orphan if we failed to create its record. Keep images
            // belonging to existing records available even if this turn could not be saved.
            if needsImage && existing == nil { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
        publish(updated)
        scheduleOCR(for: recordID)
    }

    /// Update the submitted turn only; its ID keeps completion and cancellation safe to retry.
    func finish(recordID: UUID, turnID: String, answer: String, status: HistoryTurnStatus, error: String?) throws {
        guard var record = record(recordID) else { throw HistoryStorageError.missingRecord }
        guard let index = record.turns.firstIndex(where: { $0.id == turnID }) else { throw HistoryStorageError.missingTurn }
        guard record.turns[index].status == .pending else { return }
        record.turns[index].answer = answer
        record.turns[index].status = status
        record.turns[index].error = error
        record.updatedAt = max(record.updatedAt, Date())
        try save(record)
        publish(record)
    }

    func setStarred(_ id: UUID, starred: Bool) throws {
        guard var record = record(id) else { throw HistoryStorageError.missingRecord }
        guard (record.starredAt != nil) != starred else { return }
        record.starredAt = starred ? Date() : nil
        try save(record)
        publish(record)
    }

    private func publish(_ record: HistoryRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
            sortRecords()
        }
        onChange?()
    }

    private func sortRecords() {
        records.sort {
            if $0.createdAt == $1.createdAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.createdAt > $1.createdAt
        }
    }

    private func databaseError() -> HistoryStorageError {
        let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "数据库未连接"
        return .database(message)
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError() }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw databaseError()
        }
        return statement
    }

    private func save(_ record: HistoryRecord, didCompleteOCR: Bool? = nil) throws {
        let data = try encoder.encode(record)
        let statement = try statement("""
            INSERT INTO history_records (id, payload, ocr_complete) VALUES (?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET payload = excluded.payload, ocr_complete = excluded.ocr_complete;
            """)
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let completed = didCompleteOCR ?? ocrComplete.contains(record.id)
        guard sqlite3_bind_text(statement, 1, record.id.uuidString, -1, transient) == SQLITE_OK,
              data.withUnsafeBytes({ sqlite3_bind_blob64(statement, 2, $0.baseAddress, UInt64($0.count), transient) }) == SQLITE_OK,
              sqlite3_bind_int(statement, 3, completed ? 1 : 0) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
    }

    private func loadRecords() throws {
        let statement = try statement("SELECT payload, ocr_complete FROM history_records;")
        defer { sqlite3_finalize(statement) }
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { throw databaseError() }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            let record = try decoder.decode(HistoryRecord.self, from: data)
            records.append(record)
            if sqlite3_column_int(statement, 1) != 0 { ocrComplete.insert(record.id) }
        }
        sortRecords()
    }

    private func recoverInterruptedTurns() throws {
        for index in records.indices where records[index].turns.contains(where: { $0.status == .pending }) {
            var record = records[index]
            for turn in record.turns.indices where record.turns[turn].status == .pending {
                record.turns[turn].status = .interrupted
                record.turns[turn].error = "上次退出时此任务尚未完成。"
            }
            try save(record)
            records[index] = record
        }
    }

    private func scheduleOCR(for id: UUID) {
        guard !ocrComplete.contains(id), !ocrScheduled.contains(id) else { return }
        let url = imageURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        ocrScheduled.insert(id)
        ocrQueue.async { [weak self] in
            let recognized = Self.recognizeText(at: url)
            Task { @MainActor [weak self] in self?.completeOCR(for: id, text: recognized) }
        }
    }

    // Vision reads the stored image directly, never a transient screenshot nor a remote service.
    nonisolated private static func recognizeText(at url: URL) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(url: url).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        } catch {
            return nil
        }
    }

    private func completeOCR(for id: UUID, text: String?) {
        ocrScheduled.remove(id)
        guard let text, var record = record(id) else { return }
        record.ocrText = text
        do {
            try save(record, didCompleteOCR: true)
            ocrComplete.insert(id)
            publish(record)
        } catch {
            // Leave OCR pending for a future launch if persistence was temporarily unavailable.
            NSLog("ScreenAsk history OCR could not be saved: %@", error.localizedDescription)
        }
    }
}
