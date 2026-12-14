import QuartzCore

private final class TransactionCompletionBox {
    var handlers: [() -> Void] = []
    var didRun = false
}

extension CATransaction {
    private static let completionChainKey = "com.fluidvoice.CATransaction.completionChain"

    /// Appends a completion handler to the current Core Animation transaction chain.
    /// Registers only a single `CATransaction.setCompletionBlock` for the active chain
    /// so earlier handlers are neither displaced early nor executed multiple times.
    ///
    /// Note: QuartzCore inherits `CATransaction.value(forKey:)` and `completionBlock()`
    /// from outer transactions into nested `CATransaction.begin()` scopes, so calling this
    /// inside a nested scope appends to the enclosing transaction's completion chain when
    /// one is already active.
    static func appendCompletionBlock(_ next: @escaping () -> Void) {
        if self.completionBlock() != nil,
           let box = self.value(forKey: completionChainKey) as? TransactionCompletionBox,
           !box.didRun
        {
            box.handlers.append(next)
            return
        }
        let box = TransactionCompletionBox()
        box.handlers.append(next)
        self.setValue(box, forKey: Self.completionChainKey)
        self.setCompletionBlock {
            box.didRun = true
            let handlers = box.handlers
            box.handlers.removeAll()
            for handler in handlers {
                handler()
            }
        }
    }
}
