import Foundation

/// A visible exchange survives retries. A single attempt never survives cancellation.
struct ChronicleConversation {
    struct Exchange: Identifiable {
        let id = UUID()
        let question: String
        var answer: CampaignChronicle.Answer?
        var error: String?
    }
    struct Attempt {
        let id = UUID()
        let exchange: Exchange
    }

    private(set) var messages: [Exchange] = []
    private(set) var active: Attempt?
    private(set) var scrollOnCompletion = false

    mutating func begin(draft: String, retry: UUID? = nil) -> Attempt? {
        guard active == nil else { return nil }
        let exchange: Exchange
        if let retry {
            guard let index = messages.firstIndex(where: { $0.id == retry && $0.error != nil }) else { return nil }
            exchange = messages[index]
            messages[index].error = nil
        } else {
            let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty, question.count <= 4000 else { return nil }
            exchange = Exchange(question: question)
            messages.append(exchange)
        }
        scrollOnCompletion = retry == nil
        active = Attempt(exchange: exchange)
        return active
    }

    mutating func finish(_ id: UUID, result: Result<CampaignChronicle.Answer, Error>) {
        guard let active, active.id == id,
              let index = messages.firstIndex(where: { $0.id == active.exchange.id }) else { return }
        switch result {
        case .success(let answer): messages[index].answer = answer
        case .failure(let error):
            messages[index].error = (error as? CampaignChronicle.Failure)?.errorDescription
                ?? "Не удалось получить подтверждённый ответ. Попробуйте ещё раз."
        }
        self.active = nil
    }

    mutating func cancel() -> String? {
        guard let active, let index = messages.firstIndex(where: { $0.id == active.exchange.id }) else { return nil }
        self.active = nil
        scrollOnCompletion = false
        if active.exchange.error != nil {
            messages[index] = active.exchange
            return nil
        }
        return messages.remove(at: index).question
    }
}
