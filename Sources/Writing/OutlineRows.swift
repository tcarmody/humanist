import Foundation

/// A line of the outline as it is listed.
public struct OutlineRow: Identifiable, Equatable, Sendable {
    public let item: OutlineItem
    /// 0 at the top.
    public let depth: Int
    public let hasChildren: Bool
    public var id: UUID { item.id }
}

extension WritingProject {

    /// The outline as a list, without what is below `collapsed` items.
    public func rows(collapsed: Set<UUID> = []) -> [OutlineRow] {
        func rows(_ nodes: [Node], _ depth: Int) -> [OutlineRow] {
            nodes.flatMap { node in
                [OutlineRow(item: node.item, depth: depth, hasChildren: !node.children.isEmpty)]
                    + (collapsed.contains(node.id) ? [] : rows(node.children, depth + 1))
            }
        }
        return rows(outline, 0)
    }

    /// Move an item in front of a row of the list, or to the end of it. It
    /// goes to the same level as that row. Returns false if it can't.
    @discardableResult
    public mutating func move(
        _ id: UUID, before row: Int, in rows: [OutlineRow], by mac: String
    ) -> Bool {
        let inside = Set(below(id))
        // The first row from there on that stays where it is.
        if let next = rows.dropFirst(row).first(where: { !inside.contains($0.id) }) {
            return place(id, beside: next.id, after: false, by: mac)
        }
        guard let last = rows.last(where: { !inside.contains($0.id) }) else { return false }
        return place(id, beside: last.id, after: true, by: mac)
    }

    private mutating func place(
        _ id: UUID, beside other: UUID, after: Bool, by mac: String
    ) -> Bool {
        let parent = parent(of: other)
        let siblings = children(of: parent).filter { $0.id != id }
        guard let index = siblings.firstIndex(where: { $0.id == other }) else { return false }
        return move(id, under: parent, at: after ? index + 1 : index, by: mac)
    }

    /// The item it is listed under. Nil at the top.
    public func parent(of id: UUID) -> UUID? {
        func find(_ nodes: [Node], _ parent: UUID?) -> UUID?? {
            for node in nodes {
                if node.id == id { return .some(parent) }
                if let found = find(node.children, node.id) { return found }
            }
            return nil
        }
        return find(outline, nil) ?? nil
    }

    public enum Step: Sendable {
        case up, down
        /// Under the item above it.
        case inward
        /// Beside the item it is under.
        case outward
    }

    /// Where a step would take an item. Nil if it can't go that way.
    private func place(of id: UUID, after step: Step) -> (parent: UUID?, index: Int?)? {
        guard items[id] != nil else { return nil }
        let parent = parent(of: id)
        let siblings = children(of: parent)
        guard let index = siblings.firstIndex(where: { $0.id == id }) else { return nil }
        switch step {
        case .up: return index > 0 ? (parent, index - 1) : nil
        case .down: return index + 1 < siblings.count ? (parent, index + 1) : nil
        case .inward: return index > 0 ? (siblings[index - 1].id, nil) : nil
        case .outward:
            guard let parent else { return nil }
            let grandparent = self.parent(of: parent)
            let above = children(of: grandparent).firstIndex { $0.id == parent }
            return (grandparent, above.map { $0 + 1 })
        }
    }

    public func canMove(_ id: UUID, _ step: Step) -> Bool { place(of: id, after: step) != nil }

    public mutating func move(_ id: UUID, _ step: Step, by mac: String) {
        guard let place = place(of: id, after: step) else { return }
        move(id, under: place.parent, at: place.index, by: mac)
    }
}
