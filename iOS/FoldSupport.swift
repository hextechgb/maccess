import SwiftUI

// iPhone Duo (iOS 27.1+). Apple's guidance: lay out around the *active division region*
// (the fold while the device is partly folded), not around the hinge angle.
//
// The fold APIs only exist in the iOS 27.1 SDK (Xcode 27.1+). They're behind the
// DESKPORT_FOLD_APIS compilation condition (on in project.yml). Building with an older Xcode:
// remove it there, and the app simply has no tabletop/book layouts.

enum FoldPosture: Equatable {
    /// Flat, closed (outer display) or not a foldable.
    case none
    /// Folded along a horizontal line, standing like a small laptop. `fold` is the crease
    /// including its margins, in the reader's coordinate space.
    case tabletop(fold: CGRect)
    /// Folded along a vertical line, held like a book.
    case book(fold: CGRect)
}

extension GeometryProxy {
    var foldPosture: FoldPosture {
        #if DESKPORT_FOLD_APIS
        if #available(iOS 27.1, *) {
            // Only active regions: there's none while the device is flat or closed.
            if let fold = reservedRegions(kind: .division).first?.frame, !fold.isEmpty {
                return fold.width > fold.height ? .tabletop(fold: fold) : .book(fold: fold)
            }
        }
        #endif
        return .none
    }
}
