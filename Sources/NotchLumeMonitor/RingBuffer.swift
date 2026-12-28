/// Buffer circular de tamanho fixo: guarda só as últimas `capacity` amostras (sem persistência).
public struct RingBuffer<Element> {
    public let capacity: Int
    private var storage: [Element?]
    private var head = 0          // posição onde entra o próximo elemento
    public private(set) var count = 0

    public init(capacity: Int) {
        precondition(capacity > 0, "a capacidade tem de ser positiva")
        self.capacity = capacity
        storage = Array(repeating: nil, count: capacity)
    }

    public mutating func append(_ element: Element) {
        storage[head] = element
        head = (head + 1) % capacity
        count = min(count + 1, capacity)
    }

    public mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity)
        head = 0
        count = 0
    }

    /// Do mais antigo para o mais recente.
    public var elements: [Element] {
        guard count > 0 else { return [] }
        let start = count == capacity ? head : 0
        return (0..<count).compactMap { storage[(start + $0) % capacity] }
    }

    public var last: Element? { count == 0 ? nil : storage[(head - 1 + capacity) % capacity] }
}
