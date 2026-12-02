/// アーティストやプレイリストの取得を、候補の順番と同時取得数を保ちながら進める。
enum MusicRecommendationRequests {
    static func loadInOrder<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], limit: Int, fetch: @escaping @Sendable (Input) async -> Output
    ) async -> [Output] {
        let initialCount = min(inputs.count, limit)
        guard initialCount > 0, !Task.isCancelled else { return [] }
        return await withTaskGroup(of: (Int, Output).self) { group in
            for index in 0..<initialCount {
                _ = group.addTaskUnlessCancelled { (index, await fetch(inputs[index])) }
            }
            var nextIndex = initialCount
            var responses = [Output?](repeating: nil, count: inputs.count)
            for await (index, output) in group {
                guard !Task.isCancelled else { return [] }
                responses[index] = output
                if nextIndex < inputs.count {
                    let next = nextIndex
                    nextIndex += 1
                    _ = group.addTaskUnlessCancelled { (next, await fetch(inputs[next])) }
                }
            }
            return Task.isCancelled ? [] : responses.compactMap { $0 }
        }
    }
}
