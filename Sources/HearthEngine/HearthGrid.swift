// D26, E-API-5: the grid's vocabulary (`GridPoint`, `LatticePoint`, `LevelMap`, line of sight) lives in
// `HearthGrid`, which a simulation imports without the renderer. The engine re-exports it here and nowhere else,
// so `import HearthEngine` finds those names as it always did.
@_exported import HearthGrid
