import Foundation

// Contract for a future isolated erase preview. No shipping issuer or PencilKit binding.
@MainActor
final class ProvisionalErase {
    final class Source {
        private init() {}
        #if os(Linux)
        static func synthetic() -> Source { Source() }
        #endif
    }

    struct Target: Equatable {
        var owner: ObjectIdentifier
        var canvas: ObjectIdentifier
        var visit: UUID
        var page: UUID
        var revision: UInt64
        var archive: Data
    }

    final class Contact {
        fileprivate let target: Target
        fileprivate init(_ target: Target) { self.target = target }
    }

    enum Terminal { case cancelled, completed(Data) }
    enum Decision: Equatable { case ignored, discarded, commit(Data) }

    private let source: Source?
    private var active: Contact?
    private var preview: Data?
    private var ended = false

    init(source: Source? = nil) { self.source = source }

    func begin(on target: Target) -> Contact? {
        guard source != nil, active == nil else { return nil }
        let contact = Contact(target)
        active = contact
        return contact
    }

    // Samples never reach the authoritative canvas. A restore may arrive even after End.
    func observe(_ data: Data, for contact: Contact) {
        if contact === active { preview = data }
    }

    func end(_ contact: Contact) {
        if contact === active { ended = true }
    }

    func retire() {
        active = nil
        preview = nil
        ended = false
    }

    // The owner must fence later callbacks before sending a terminal event. Consume
    // the contact even on disagreement. Never infer success from silence or End.
    func finish(_ contact: Contact, from issuer: Source, on current: Target,
                with terminal: Terminal) -> Decision {
        guard issuer === source, contact === active else { return .ignored }
        defer { retire() }
        guard case let .completed(bytes) = terminal, ended, contact.target == current,
              bytes == preview, bytes != current.archive else { return .discarded }
        return .commit(bytes)
    }
}
