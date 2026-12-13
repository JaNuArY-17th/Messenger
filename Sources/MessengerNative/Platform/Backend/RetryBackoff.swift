struct RetryBackoff {
    private(set) var currentSeconds: Double
    private let initialSeconds: Double
    private let maximumSeconds: Double

    init(initialSeconds: Double = 1, maximumSeconds: Double = 30) {
        self.initialSeconds = max(0.1, initialSeconds)
        self.maximumSeconds = max(self.initialSeconds, maximumSeconds)
        self.currentSeconds = self.initialSeconds
    }

    mutating func nextDelay() -> Double {
        let delay = currentSeconds
        currentSeconds = min(currentSeconds * 2, maximumSeconds)
        return delay
    }

    mutating func reset() {
        currentSeconds = initialSeconds
    }
}
