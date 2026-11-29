//
//  Sequence+Duplicates.swift
//  Shared
//

public extension Sequence {
    /// The values of `key` that occur more than once, sorted.
    func duplicates<Key: Hashable & Comparable>(of key: (Element) -> Key) -> [Key] {
        Dictionary(grouping: self, by: key).filter { $0.value.count > 1 }.keys.sorted()
    }
}
