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
    /// The id of each slot: how a frame's used slots are read back against the table it pinned (E-BATCH-6).
    let ids: [TextureID]

    static let empty = TextureTable(slots: [], index: [:], ids: [])

    init(slots: [ResidentTexture?], index: [TextureID: Int], ids: [TextureID]) {
        self.slots = slots
        self.index = index
        self.ids = ids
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
        self.init(slots: slots, index: index, ids: ids)
    }

    enum Lookup {
        case unknown
        case nonResident(slot: Int)
        case resident(slot: Int, ResidentTexture)
    }

    func lookup(_ id: TextureID) -> Lookup {
        guard let slot = index[id] else { return .unknown }
        guard let resident = slots[slot] else { return .nonResident(slot: slot) }
        return .resident(slot: slot, resident)
    }
}

/// The slots of one `TextureTable` a frame named: a bit per slot, so recording a use costs no hash and no
/// allocation per quad (E-BATCH-6). It means something only beside the table it was made for.
struct SlotSet: Sendable, Equatable {
    private(set) var words: [UInt64]

    /// An empty set over `count` slots.
    init(count: Int) {
        words = [UInt64](repeating: 0, count: (max(count, 0) + 63) / 64)
    }

    /// Adds `slot`; one outside the table is ignored.
    mutating func insert(_ slot: Int) {
        guard slot >= 0, slot / 64 < words.count else { return }
        words[slot / 64] |= 1 << UInt64(slot % 64)
    }

    func contains(_ slot: Int) -> Bool {
        slot >= 0 && slot / 64 < words.count && words[slot / 64] & (1 << UInt64(slot % 64)) != 0
    }

    /// The slots in the set, ascending.
    var slots: [Int] {
        (0..<words.count * 64).filter(contains)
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
        /// Whether a frame has named this id since its page landed. A page that lands (a first load, a reload,
        /// a replace) is one no frame has named, and a warning keeps it (E-MEM-6).
        var named = false
    }

    /// Test switches. The defaults are the product. The library sets none of its own: it hands on what its
    /// internal initialiser is given, and only a test gives any.
    struct Controls: Sendable {
        /// A warning keeps a page no frame has named yet. Off is the rule before HE-70, E-MEM-6's negative
        /// control: every resident outside the last frame's set is released.
        var keepsUnnamed = true
        /// `takeEvictions` clears what it hands out. Off is E-MEM-7's negative control: the same evictions are
        /// handed out again.
        var clearsEvictions = true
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
    var controls = Controls()
    /// Bytes of pages: residents and loads still uploading. Layers are apart from these (`layerBytes`).
    private(set) var bytes = 0
    /// What each tile layer accounted in this library holds (E-LAYER-5), by the layer's identity. Never evicted:
    /// a layer is not regenerable, so it shrinks the room textures have and nothing else.
    private(set) var layers: [ObjectIdentifier: Int] = [:]
    /// The sum of `layers`.
    private(set) var layerBytes = 0
    private(set) var table = TextureTable.empty
    /// How often a new table was published; a frame never publishes (challenge 5).
    private(set) var publishes = 0
    /// The ids the last planned frame named; `purge(.unused)` keeps them, and every page no frame has named.
    private(set) var lastUsed = Set<TextureID>()
    /// The ids the budget evicted (`admit`) that `takeEvictions` has not handed out yet and nothing has overtaken:
    /// an id leaves when a load, replace or install of it starts, when a replace that was running lands, and when
    /// it is unloaded. A purge neither adds to it nor takes from it. Every id in it is in state `.evicted` (E-MEM-7).
    private(set) var evictedUnreported = Set<TextureID>()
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
        // The caller is bringing the id back itself: its eviction is no news to it (E-MEM-7).
        evictedUnreported.remove(id)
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

    /// Accounts `need` bytes for the page of load `token`, evicting least-recently-used residents until it fits
    /// beside the layers' bytes, which are never evicted (E-LAYER-5). Returns `false` when the load was superseded
    /// or unloaded meanwhile (nothing accounted), and throws `textureOverBudget`, evicting nothing, when the page
    /// cannot fit. The error names the room the page was judged against: the budget less the layers' bytes, and
    /// 0 once the layers have outgrown the budget. What it evicts is kept for `takeEvictions` (E-MEM-7).
    mutating func admit(_ id: TextureID, token: UInt64, bytes need: Int) throws(EngineError) -> Bool {
        guard entries[id]?.token == token else { return false }
        let room = budget - layerBytes
        let left = max(room, 0)
        guard need <= room else { throw .textureOverBudget(id: id, bytes: need, budget: left) }
        var victims = [TextureID]()
        var total = bytes
        let candidates = entries.compactMap { key, entry -> (TextureID, UInt64, Int)? in
            guard key != id, case .resident(let resident) = entry.state else { return nil }
            return (key, entry.lastUse, resident.page.allocatedSize)
        }.sorted { $0.1 < $1.1 }
        for (key, _, size) in candidates where total + need > room {
            victims.append(key)
            total -= size
        }
        guard total + need <= room else { throw .textureOverBudget(id: id, bytes: need, budget: left) }
        for key in victims {
            evict(key)
            evictedUnreported.insert(key)
        }
        reserved[token] = need
        bytes += need
        if !victims.isEmpty {
            publish()
        }
        return true
    }

    /// Lands load `token`: the page becomes resident and replaces what the id held. It is a page no frame has
    /// named, whatever the id held before (E-MEM-6). Returns `false`, releasing the accounted bytes, when the
    /// load was superseded or the id unloaded.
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
        // A replace that was running when the budget evicted its id has brought it back (E-MEM-7).
        evictedUnreported.remove(id)
        entry.named = false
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

    /// Sets what the layer `layer` holds to `bytes`: on its creation and after every edit. Never refused and
    /// never evicts: the next load makes room among textures (E-LAYER-5).
    mutating func accountLayer(_ layer: ObjectIdentifier, bytes: Int) {
        layerBytes += bytes - (layers[layer] ?? 0)
        layers[layer] = bytes
    }

    /// Takes a released layer's bytes out of the account.
    mutating func releaseLayer(_ layer: ObjectIdentifier) {
        layerBytes -= layers.removeValue(forKey: layer) ?? 0
    }

    mutating func unload(_ id: TextureID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        if case .resident(let resident) = entry.state {
            bytes -= resident.page.allocatedSize
        }
        evictedUnreported.remove(id)
        publish()
    }

    /// The ids the budget evicted since this was last called, less those overtaken since (`evictedUnreported`),
    /// in name order, and forgets them: each eviction is handed out once (E-MEM-7). Publishes nothing.
    mutating func takeEvictions() -> [TextureID] {
        let ids = evictedUnreported.sorted { $0.name < $1.name }
        if controls.clearsEvictions {
            evictedUnreported.removeAll(keepingCapacity: true)
        }
        return ids
    }

    /// Records that a frame planned against `table` named the slots in `used`: their ids are the most recently
    /// used (LRU), the last frame's set, which `purge(.unused)` keeps, and from now on named, so a later frame
    /// without them leaves them to a warning. The slots are read against `table`, the one the frame pinned, so a
    /// table published since does not move them to other ids. An id unloaded since the pin is not recorded: a
    /// later load under its name is another texture, which no frame has named. Publishes nothing.
    mutating func recordUse(_ used: SlotSet, of table: TextureTable) {
        let now = tick()
        lastUsed.removeAll(keepingCapacity: true)
        for slot in used.slots where slot < table.ids.count {
            let id = table.ids[slot]
            guard entries[id] != nil else { continue }
            lastUsed.insert(id)
            entries[id]?.lastUse = now
            entries[id]?.named = true
        }
    }

    enum PurgeLevel {
        case unused
        case all
    }

    /// Evicts every resident (`all`), or (`unused`) every resident a frame has named since its page landed
    /// that the last planned frame did not name. A page no frame has named yet is kept at `unused`: a warning
    /// before the first frame that names textures, or while a preload runs, releases none of what was loaded
    /// for the frames to come (E-MEM-6). Returns the bytes released.
    mutating func purge(_ level: PurgeLevel) -> Int {
        let before = bytes
        let victims = entries.compactMap { id, entry -> TextureID? in
            guard case .resident = entry.state else { return nil }
            if level == .all { return id }
            let named = entry.named || !controls.keepsUnnamed
            return named && !lastUsed.contains(id) ? id : nil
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
