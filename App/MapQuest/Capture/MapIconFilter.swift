import Foundation
import MapQuestCore

/// Which icons the maps show (menu › Map icons): stations by system, sights by their
/// state (captured, discovered, a question mark, not discovered yet) and by category.
/// A sight is shown if both its state and its category are; a question mark keeps its
/// kind to itself, so only its state counts. Hidden icons are left off the 2D and 3D
/// maps only; the list of sights shows everything.
struct MapIconFilter: Codable, Equatable {
    /// How far a sight of the game is, as its icon shows it.
    enum SightState: String, Codable, CaseIterable {
        /// Photographed.
        case captured
        /// Been there (its entry unlocked), not photographed yet.
        case discovered
        /// Came near: a question mark.
        case nearby
        /// None of these yet: shown on the 3D map (and with all sights shown on the 2D map).
        case undiscovered
    }

    var hiddenSystems: Set<TransitSystem> = []
    var hiddenCategories: Set<SightCategory> = []
    var hiddenStates: Set<SightState> = []

    var hiddenCount: Int { hiddenSystems.count + hiddenCategories.count + hiddenStates.count }

    /// Places of remembrance have no states in the game: only their category hides them.
    /// Categories a package declares go with the core category they belong to.
    func shows(_ pin: SightPin) -> Bool {
        let category = !hiddenCategories.contains(pin.sight.category.core)
        guard !pin.sight.isPlaceOfRemembrance else { return category }
        let state = pin.state
        return !hiddenStates.contains(state) && (state == .nearby || category)
    }

    func shows(_ station: Station) -> Bool {
        !hiddenSystems.contains(station.system)
    }

    init() {}

    // MARK: Codable (before the states, only question marks could be hidden)

    private enum CodingKeys: String, CodingKey {
        case hiddenSystems, hiddenCategories, hiddenStates, hidesQuestionMarks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hiddenSystems = try c.decodeIfPresent(Set<TransitSystem>.self, forKey: .hiddenSystems) ?? []
        hiddenCategories = try c.decodeIfPresent(Set<SightCategory>.self, forKey: .hiddenCategories) ?? []
        if let states = try c.decodeIfPresent([Lenient<SightState>].self, forKey: .hiddenStates) {
            hiddenStates = Set(states.compactMap(\.value))
        } else if try c.decodeIfPresent(Bool.self, forKey: .hidesQuestionMarks) == true {
            hiddenStates = [.nearby]
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hiddenSystems, forKey: .hiddenSystems)
        try c.encode(hiddenCategories, forKey: .hiddenCategories)
        try c.encode(hiddenStates.map(\.rawValue).sorted(), forKey: .hiddenStates)
        // Read by versions before the states (settings in an export).
        try c.encode(hiddenStates.contains(.nearby), forKey: .hidesQuestionMarks)
    }

    /// A value that may be unknown to this version (a state added later): skipped.
    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    private static let key = "MapIconFilter" // not localized

    static func load(from defaults: UserDefaults = .standard) -> MapIconFilter {
        guard let data = defaults.data(forKey: key), let filter = try? JSONDecoder().decode(MapIconFilter.self, from: data) else {
            return MapIconFilter()
        }
        return filter
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

extension SightPin {
    /// How far it is, as its icon shows it.
    var state: MapIconFilter.SightState {
        isCaptured ? .captured : isDiscovered ? .discovered : isNearby ? .nearby : .undiscovered
    }
}
