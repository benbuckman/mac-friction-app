import Foundation

/// How Friction dims the screen: three layers that can be stacked, each with an amount from 0 to 1.
/// Saved in UserDefaults. The defaults came from hands-on tests on a built-in display.
final class DimSettings: ObservableObject {
    /// The color curve never goes below this brightness, so the screen stays readable.
    static let curveFloor = 0.1
    /// The dark overlay never gets darker than this, so the screen stays readable.
    static let darkMax = 0.95

    static func curveLevel(_ amount: Double) -> Double { max(1 - amount, curveFloor) }
    static func darkAlpha(_ amount: Double) -> Double { min(amount, darkMax) }

    @Published var curveOn: Bool { didSet { save(curveOn, Key.curveOn) } }
    @Published var curveAmount: Double { didSet { save(curveAmount, Key.curveAmount) } }
    @Published var blurOn: Bool { didSet { save(blurOn, Key.blurOn) } }
    @Published var blurAmount: Double { didSet { save(blurAmount, Key.blurAmount) } }
    @Published var darkOn: Bool { didSet { save(darkOn, Key.darkOn) } }
    @Published var darkAmount: Double { didSet { save(darkAmount, Key.darkAmount) } }
    /// How long the dimming takes to reach full strength when a block starts. 0 dims at once.
    @Published var fadeInSeconds: Double { didSet { save(fadeInSeconds, Key.fadeInSeconds) } }

    var anyOn: Bool { curveOn || blurOn || darkOn }

    private let defaults: UserDefaults

    private enum Key {
        static let curveOn = "dim.curve.on", curveAmount = "dim.curve.amount"
        static let blurOn = "dim.blur.on", blurAmount = "dim.blur.amount"
        static let darkOn = "dim.dark.on", darkAmount = "dim.dark.amount"
        static let fadeInSeconds = "dim.fadeIn.seconds"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.curveOn: false, Key.curveAmount: 0.54,
            Key.blurOn: true, Key.blurAmount: 0.69,
            Key.darkOn: true, Key.darkAmount: 0.75,
            Key.fadeInSeconds: 120.0,
        ])
        curveOn = defaults.bool(forKey: Key.curveOn)
        curveAmount = defaults.double(forKey: Key.curveAmount)
        blurOn = defaults.bool(forKey: Key.blurOn)
        blurAmount = defaults.double(forKey: Key.blurAmount)
        darkOn = defaults.bool(forKey: Key.darkOn)
        darkAmount = defaults.double(forKey: Key.darkAmount)
        fadeInSeconds = defaults.double(forKey: Key.fadeInSeconds)
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
}
