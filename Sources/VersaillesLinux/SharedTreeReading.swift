import Synchronization

/// Only the ordinary reading writes here. Its sweep may use an answer already in, but never holds it up.
final class SharedTreeReading: Sendable {
    private struct Answers {
        var finishing = false
        var nodes: [Accessible: AccessibleNode] = [:]
        var words: [Accessible: AccessibleNode] = [:]
        var children: [Accessible: [Accessible]] = [:]
    }
    private let answers = Mutex<Answers?>(Answers())

    func beginText() { answers.withLock { $0?.finishing = true } }
    var finishing: Bool { answers.withLock { $0?.finishing == true } }

    func invalidate() { answers.withLock { $0 = nil } }
    var changed: Bool { answers.withLock { $0 == nil } }

    func keep(_ node: AccessibleNode, children: [Accessible]) {
        answers.withLock {
            $0?.nodes[node.object] = node
            $0?.children[node.object] = children
        }
    }

    func children(of object: Accessible) -> [Accessible]? { answers.withLock { $0?.children[object] } }

    func outline(of object: Accessible, parent: Int, depth: Int) -> AccessibleNode? {
        guard var node = answers.withLock({ $0?.nodes[object] }) else { return nil }
        (node.parent, node.depth) = (parent, depth)
        return node
    }

    func keepWords(_ node: AccessibleNode) {
        guard !node.isSecret, !node.states.contains(.editable) else { return }
        answers.withLock { $0?.words[node.object] = node }
    }

    func filled(_ outline: AccessibleNode) -> AccessibleNode? {
        guard let node = answers.withLock({ $0?.words[outline.object] }),
              node.role == outline.role, node.states == outline.states, node.interfaces == outline.interfaces else { return nil }
        var filled = outline
        (filled.name, filled.description, filled.text) = (node.name, node.description, node.text)
        (filled.placeholder, filled.range) = (node.placeholder, node.range)
        return filled
    }
}
