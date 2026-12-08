/// FNV-1a 64 over integers: a digest that is the same in every process and on every platform, unlike `Hasher`,
/// which is seeded per process (D26). An integer goes in as the eight bytes of its `Int64`, least significant
/// first.
struct StableDigest {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func add(_ int: Int) {
        let bits = UInt64(bitPattern: Int64(int))
        for shift in stride(from: 0, to: 64, by: 8) {
            value = (value ^ (bits >> UInt64(shift) & 0xff)) &* 0x0000_0100_0000_01b3
        }
    }
}
