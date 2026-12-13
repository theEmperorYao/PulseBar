import Foundation

/// Turns a wheel step or one deliberate trackpad gesture into a single navigation action.
/// This contains no event taps; callers only pass events from their own overview/header.
public struct ScrollSwitchPolicy {
    private var accumulated = 0.0
    private var switchedInGesture = false
    private var lastEvent = -Double.infinity
    private var lastSwitch = -Double.infinity
    public init() {}

    /// Positive delta means next, negative means previous. Momentum is never navigation.
    public mutating func consume(delta: Double, precise: Bool, began: Bool = false,
                                 ended: Bool = false, momentum: Bool = false,
                                 at time: TimeInterval) -> Int? {
        guard delta.isFinite, time.isFinite else { return nil }
        if momentum { return nil }
        if began || time - lastEvent > 0.28 {
            accumulated = 0
            switchedInGesture = false
        }
        lastEvent = time
        if ended { accumulated = 0; switchedInGesture = false; return nil }
        guard delta != 0 else { return nil }
        if !precise {
            guard time - lastSwitch >= 0.24 else { return nil }
            lastSwitch = time
            return delta > 0 ? 1 : -1
        }
        guard !switchedInGesture else { return nil }
        if accumulated != 0 && (accumulated > 0) != (delta > 0) { accumulated = 0 }
        accumulated += delta
        guard abs(accumulated) >= 24, time - lastSwitch >= 0.18 else { return nil }
        lastSwitch = time
        switchedInGesture = true
        accumulated = 0
        return delta > 0 ? 1 : -1
    }
}
