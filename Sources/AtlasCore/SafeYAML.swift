import Yams

/// YAML loading that can't be crashed or stalled by a skill file.
///
/// `Yams.load` and `Node.any` force-unwrap every mapping key as a string, so frontmatter such as
/// `[a]: b` or `{a: b}: c` aborts the process. They also expand aliases without limit, so a few lines
/// of `&a [*b, *b, …]` grow exponentially. This copies the composed tree first, dropping entries
/// whose key isn't text and giving up past a node and depth budget, then constructs values from it.
enum SafeYAML {
    static let maxNodes = 20_000
    static let maxDepth = 64

    /// Like `Yams.load(yaml:)`. Throws on invalid YAML; nil for an empty document or one over budget.
    static func load(_ yaml: String) throws -> Any? {
        try Yams.compose(yaml: yaml).flatMap(construct)
    }

    /// Like `node.any`, or nil when the node is over budget.
    static func construct(_ node: Node) -> Any? {
        var budget = maxNodes
        return copy(node, depth: 0, budget: &budget)?.any
    }

    private static func copy(_ node: Node, depth: Int, budget: inout Int) -> Node? {
        budget -= 1
        guard budget >= 0, depth <= maxDepth else { return nil }
        switch node {
        case .mapping(let mapping):
            var pairs: [(Node, Node)] = []
            for (key, value) in mapping where key.scalar != nil {
                guard let value = copy(value, depth: depth + 1, budget: &budget) else { return nil }
                pairs.append((key, value))
            }
            return .mapping(Node.Mapping(pairs, mapping.tag, mapping.style, mapping.mark))
        case .sequence(let sequence):
            var nodes: [Node] = []
            for item in sequence {
                guard let item = copy(item, depth: depth + 1, budget: &budget) else { return nil }
                nodes.append(item)
            }
            return .sequence(Node.Sequence(nodes, sequence.tag, sequence.style, sequence.mark))
        case .scalar:
            return node
        case .alias:
            // Yams resolves aliases while composing; an unresolved one would hit a precondition in `any`.
            return nil
        }
    }
}
