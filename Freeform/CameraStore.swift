import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One lock per board in an app-private directory. No caller-selected file or writer closure.
actor CameraStore {
    enum Failure: Error { case busy, invalid, exists, stale, reopenRequired }
    struct Snapshot {
        let camera: FreeformViewport
        let ticket = UUID()
    }

    private let files: BoardFiles
    private(set) var snapshot: Snapshot?

    private init(files: BoardFiles, camera: FreeformViewport) {
        self.files = files
        snapshot = Snapshot(camera: camera)
    }

    static func create(in root: URL, camera: FreeformViewport) throws -> CameraStore {
        let files = try BoardFiles(root: root, board: camera.board)
        guard try files.read() == nil else { throw Failure.exists }
        try files.stage(camera.record)
        try files.publish()
        return CameraStore(files: files, camera: camera)
    }

    static func reopen(in root: URL, board: UUID, size: CGSize) throws -> CameraStore {
        let files = try BoardFiles(root: root, board: board)
        guard let bytes = try files.read(),
              let camera = FreeformViewport(record: bytes, board: board, size: size) else {
            throw Failure.invalid
        }
        return CameraStore(files: files, camera: camera)
    }

    func retire() {
        snapshot = nil
        files.release()
    }

    #if CAMERA_STORE_TESTS
    enum Fault { case beforeRename, afterRename, stopAfterStage }
    private var fault: Fault?
    func inject(_ point: Fault?) { fault = point }
    #endif

    /// Serialized through replacement. Never retry an ambiguous publish with the old ticket.
    func commit(_ next: FreeformViewport, ticket: UUID) throws -> Snapshot {
        guard let current = snapshot, current.ticket == ticket,
              current.camera.board == next.board else { throw Failure.stale }
        guard try files.read() == current.camera.record else {
            retire()
            throw Failure.reopenRequired
        }
        try files.stage(next.record)
        #if CAMERA_STORE_TESTS
        if fault == .stopAfterStage { _exit(71) }
        if fault == .beforeRename {
            try files.cleanStage()
            throw CocoaError(.fileWriteUnknown)
        }
        #endif
        do {
            try files.publish()
            #if CAMERA_STORE_TESTS
            if fault == .afterRename { throw CocoaError(.fileWriteUnknown) }
            #endif
        } catch {
            retire()
            throw Failure.reopenRequired
        }
        let saved = Snapshot(camera: next)
        snapshot = saved
        return saved
    }
}

private final class BoardFiles {
    private let lock: FileHandle
    private let destination: String
    private let staging: String

    init(root: URL, board: UUID) throws {
        guard root.isFileURL else { throw CameraStore.Failure.invalid }
        let base = root.appendingPathComponent(board.uuidString).path
        destination = base + ".camera"
        staging = destination + ".pending"
        let fd = open(destination + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.error() }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let reason = errno
            try? lock.close()
            if reason == EWOULDBLOCK { throw CameraStore.Failure.busy }
            throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
        }
        try cleanStage()
    }

    private static func error() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    func release() { try? lock.close() }

    /// At most one reserved file, never a directory walk or a recursive removal.
    func cleanStage() throws {
        if unlink(staging) != 0 && errno != ENOENT { throw Self.error() }
    }

    func read() throws -> Data? {
        let fd = open(destination, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Self.error()
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_size == 85, let bytes = try handle.read(upToCount: 86), bytes.count == 85 else {
            throw CameraStore.Failure.invalid
        }
        return bytes
    }

    func stage(_ bytes: Data) throws {
        let fd = open(staging, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.error() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            try cleanStage()
            throw error
        }
    }

    func publish() throws {
        guard rename(staging, destination) == 0 else {
            try cleanStage()
            throw CameraStore.Failure.reopenRequired
        }
    }
}
