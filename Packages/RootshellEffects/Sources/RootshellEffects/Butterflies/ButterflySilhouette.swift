// ButterflySilhouette.swift
// rootshell

import SwiftUI

/// Right-hand wing outlines for small drawings, a forewing one unit long, with
/// the head toward the top.
public struct ButterflySilhouette {
    public let forewing: Path
    public let hindwing: Path

    public static let monarch = ButterflySilhouette(.monarch)
    public static let morpho = ButterflySilhouette(.morpho)
    public static let swallowtail = ButterflySilhouette(.swallowtail)

    private init(_ species: ButterflySpecies) {
        func path(_ shape: ButterflyWingShape, hind: Bool) -> Path {
            Path { path in
                path.addLines(ButterflyWingPlan(shape, hind: hind).outline.map { CGPoint(x: CGFloat($0.x), y: CGFloat(-$0.y)) })
                path.closeSubpath()
            }
        }
        forewing = path(species.forewing, hind: false)
        hindwing = path(species.hindwing, hind: true)
    }
}
