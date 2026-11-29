import Foundation

/// A texture on the GPU and what was read from its container.
struct ResidentTexture: Sendable {
    let page: any TexturePage
    let info: TextureInfo
}

/// The immutable product every frame reads: which ids are known and which are resident (invariant 2).
///
/// A frame pins one table when its plan is built and reads nothing else; the table holds its pages by reference,
/// so a page replaced, evicted or purged after the pin stays alive until that frame is done with it (E-TEX-10).
struct TextureTable: Sendable {
    /// Resident textures by slot; `nil` for a known id that is pending, evicted or failed.
    let slots: [ResidentTexture?]
    let index: [TextureID: Int]

    static let empty = TextureTable(slots: [], index: [:])

    init(slots: [ResidentTexture?], index: [TextureID: Int]) {
        self.slots = slots
        self.index = index
    }

    /// Known ids in name order, so slot numbers do not depend on dictionary order.
    init(entries: [TextureID: TextureRegistry.Entry]) {
        let ids = entries.keys.sorted { $0.name < $1.name }
        var index = [TextureID: Int]()
        var slots = [ResidentTexture?]()
        for id in ids {
            index[id] = slots.count
            if case .resident(let resident) = entries[id]?.state {
                slots.append(resident)
            } else {
                slots.append(nil)
            }
        }
        self.init(slots: slots, index: index)
    }

    enum Lookup {
        case unknown
        case nonResident
        case resident(slot: Int, ResidentTexture)
    }

    func lookup(_ id: TextureID) -> Lookup {
        guard let slot = index[id] else { return .unknown }
        guard let resident = slots[slot] else { return .nonResident }
        return .resident(slot: slot, resident)
    }
}

/// The library's state machine, with no GPU type and no concurrency: entries, accounting, LRU order and the
/// published table. Inputs are events; the library applies them under its lock.
///
/// LRU order is a counter, never a clock (invariant 1). Bytes are what the device allocated, counted from the
/// moment a page is admitted until it is released (E-MEM-1).
struct TextureRegistry: Sendable {
    enum State: Sendable {
        case pending
        case resident(ResidentTexture)
        case evicted
        case failed(EngineError)
    }

    struct Entry: Sendable {
        var state: State
        /// The load or replace whose result this entry is waiting for; older ones are superseded.
        var token: UInt64
        var lastUse: UInt64
        /// Where the texture came from, when it is a file. A `.bytes` payload is never kept (E-MEM-3).
        var sourceURL: URL?
    }

    enum Begin: Equatable {
        /// Already resident: nothing to load.
        case resident(TextureInfo)
        /// A load of this id is running under this token: join it if it is that load's.
        case pending(UInt64)
        /// Start a load with this token.
        case start(UInt64)
    }

    enum Kind: Sendable {
        /// Load if absent, evicted or failed.
        case load
        /// Replace behind the handle (D20): the id must be known; the old resource stays until the new one lands.
        case replace
        /// Install whatever is there (the synchronous `setTexture`).
        case install
    }

    private(set) var entries: [TextureID: Entry] = [:]
    var budget: Int
    private(set) var bytes = 0
    private(set) var table = TextureTable.empty
    /// How often a new table was published; a frame never publishes (challenge 5).
    private(set) var publishes = 0
    /// The ids the last pinned frame named; `purge(.unused)` keeps them.
    private(set) var lastPinned = Set<TextureID>()
    private var reserved: [UInt64: Int] = [:]
    private var clock: UInt64 = 0

    init(budget: Int) {
        self.budget = budget
    }

    private mutating func tick() -> UInt64 {
        clock += 1
        return clock
    }

    private mutating func publish() {
        table = TextureTable(entries: entries)
        publishes += 1
    }

    mutating func begin(_ id: TextureID, sourceURL: URL?, kind: Kind) throws(EngineError) -> Begin {
        let token = tick()
        guard var entry = entries[id] else {
            guard kind != .replace else { throw .missingTexture(id) }
            entries[id] = Entry(state: .pending, token: token, lastUse: 0, sourceURL: sourceURL)
            publish()
            return .start(token)
        }
        if kind == .load {
            switch entry.state {
            case .resident(let resident): return .resident(resident.info)
            case .pending: return .pending(entry.token)
            case .evicted, .failed: entry.state = .pending
            }
        }
        entry.token = token
        entry.sourceURL = sourceURL
        entries[id] = entry
        return .start(token)
    }

    /// Starts a new load of `id`, pending under a token no task of its own runs (a synchronous install, or a load
    /// an install superseded): the new one supersedes it, as a later replace does an earlier one.
    mutating func restart(_ id: TextureID, sourceURL: URL?) -> UInt64 {
        let token = tick()
        entries[id]?.token = token
        entries[id]?.sourceURL = sourceURL
        return token
    }

    /// Accounts `need` bytes for the page of load `token`, evicting least-recently-used residents until it fits.
    /// Returns `false` when the load was superseded or unloaded meanwhile (nothing accounted), and throws
    /// `textureOverBudget`, evicting nothing, when the page cannot fit.
    mutating func admit(_ id: TextureID, token: UInt64, bytes need: Int) throws(EngineError) -> Bool {
        guard entries[id]?.token == token else { return false }
        guard need <= budget else { throw .textureOverBudget(id: id, bytes: need, budget: budget) }
        var victims = [TextureID]()
        var total = bytes
        let candidates = entries.compactMap { key, entry -> (TextureID, UInt64, Int)? in
            guard key != id, case .resident(let resident) = entry.state else { return nil }
            return (key, entry.lastUse, resident.page.allocatedSize)
        }.sorted { $0.1 < $1.1 }
        for (key, _, size) in candidates where total + need > budget {
            victims.append(key)
            total -= size
        }
        guard total + need <= budget else { throw .textureOverBudget(id: id, bytes: need, budget: budget) }
        for key in victims {
            evict(key)
        }
        reserved[token] = need
        bytes += need
        if !victims.isEmpty {
            publish()
        }
        return true
    }

    /// Lands load `token`: the page becomes resident and replaces what the id held. Returns `false`, releasing the
    /// accounted bytes, when the load was superseded or the id unloaded.
    mutating func complete(_ id: TextureID, token: UInt64, _ resident: ResidentTexture) -> Bool {
        let need = reserved.removeValue(forKey: token) ?? 0
        guard var entry = entries[id], entry.token == token else {
            bytes -= need
            return false
        }
        if case .resident(let old) = entry.state {
            bytes -= old.page.allocatedSize
        }
        entry.state = .resident(resident)
        entry.lastUse = tick()
        entries[id] = entry
        publish()
        return true
    }

    /// Ends load `token` with `error`. A failed replace keeps the old resource (E-TEX-11); a failed load leaves
    /// the id known and non-resident.
    mutating func fail(_ id: TextureID, token: UInt64, _ error: EngineError) {
        bytes -= reserved.removeValue(forKey: token) ?? 0
        guard var entry = entries[id], entry.token == token else { return }
        if case .pending = entry.state {
            entry.state = .failed(error)
            entries[id] = entry
        }
    }

    mutating func unload(_ id: TextureID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        if case .resident(let resident) = entry.state {
            bytes -= resident.page.allocatedSize
        }
        publish()
    }

    /// The table a frame reads, recording that it named `ids` (LRU use) without publishing anything.
    mutating func pin(naming ids: Set<TextureID>) -> TextureTable {
        let now = tick()
        for id in ids where entries[id] != nil {
            entries[id]?.lastUse = now
        }
        lastPinned = ids
        return table
    }

    enum PurgeLevel {
        case unused
        case all
    }

    /// Evicts every resident (`all`), or every resident the last pinned frame did not name (`unused`).
    /// Returns the bytes released.
    mutating func purge(_ level: PurgeLevel) -> Int {
        let before = bytes
        let victims = entries.compactMap { id, entry -> TextureID? in
            guard case .resident = entry.state else { return nil }
            return level == .all || !lastPinned.contains(id) ? id : nil
        }
        for id in victims {
            evict(id)
        }
        if !victims.isEmpty {
            publish()
        }
        return before - bytes
    }

    private mutating func evict(_ id: TextureID) {
        guard var entry = entries[id], case .resident(let resident) = entry.state else { return }  // cov:allow - callers pass residents
        bytes -= resident.page.allocatedSize
        entry.state = .evicted
        entries[id] = entry
    }

    var residentCount: Int {
        entries.values.filter { if case .resident = $0.state { true } else { false } }.count
    }

    var pendingCount: Int {
        entries.values.filter { if case .pending = $0.state { true } else { false } }.count
    }

    func resident(_ id: TextureID) -> ResidentTexture? {
        if case .resident(let resident) = entries[id]?.state { resident } else { nil }
    }
}
