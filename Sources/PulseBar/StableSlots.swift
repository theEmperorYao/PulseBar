/// Membership follows each fresh top-N sample. Only vacated slots are reassigned,
/// so a rank change does not move a process to a different click target.
struct StableSlots<Item: Identifiable> {
    private(set) var items: [Item?]

    init(count: Int) {
        items = Array(repeating: nil, count: count)
    }

    mutating func update(_ ranked: [Item]) {
        let leaders = ranked.prefix(items.count)
        var fresh = Dictionary(leaders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in items.indices {
            items[index] = items[index].flatMap { fresh.removeValue(forKey: $0.id) }
        }
        var vacancies = items.indices.filter { items[$0] == nil }.makeIterator()
        for leader in leaders where fresh.removeValue(forKey: leader.id) != nil {
            if let index = vacancies.next() { items[index] = leader }
        }
    }
}
