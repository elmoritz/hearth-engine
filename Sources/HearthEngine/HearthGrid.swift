// D26, E-API-5: the grid's vocabulary (`GridPoint`, `LatticePoint`, `LevelMap`, line of sight) lives in
// `HearthGrid`, which a simulation imports without the renderer. The engine re-exports it here and nowhere else,
// so `import HearthEngine` finds those names as it always did. This file is where the engine meets that module:
// the re-export, and the one number the two share.
@_exported import HearthGrid

extension Tile {
    /// The highest level a tile can have. A cliff is one draw per level step and facing edge, so the bound is
    /// what keeps the draws of one tile bounded. It is the level model's bound, `LevelMap.maximumLevel` (255),
    /// by construction: every level a `LevelMap` holds is a level a tile is drawn at.
    public static var maximumLevel: Int { LevelMap.maximumLevel }
}
