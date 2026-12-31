import SwiftUI

/// Isolates the iOS 27.1 hinge API inside one tiny file.
/// If HAS_HINGE_API is not defined, this code is not type-checked at all.
struct HingeBridgeModifier: ViewModifier {
    @ObservedObject var gate: GateModel

    func body(content: Content) -> some View {
        #if HAS_HINGE_API && compiler(>=6.2)
        if #available(iOS 27.1, *) {
            content.onHingeChange { context in
                let hasHinge = (context.hinge != nil)
                var stage = 2
                if let hinge = context.hinge {
                    if hinge.status == .closed {
                        stage = 1
                    } else if hinge.status == .fullyOpen {
                        stage = 3
                    } else {
                        stage = 2
                    }
                }
                gate.handleHingeCallback(hasHinge: hasHinge, stage: stage)
            }
        } else {
            content.onAppear {
                // Running on iOS older than 27.1: physical hinge API unavailable.
                gate.handleHingeCallback(hasHinge: false, stage: 0)
            }
        }
        #else
        content
        #endif
    }
}
