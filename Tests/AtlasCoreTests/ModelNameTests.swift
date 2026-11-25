import Testing
@testable import AtlasCore

struct ModelNameTests {
    @Test(arguments: [
        ("claude-opus-4-5-20251101", "Claude Opus 4.5"),
        ("claude-sonnet-4-5", "Claude Sonnet 4.5"),
        ("claude-3-5-haiku-20241022", "Claude 3.5 Haiku"),
        ("claude-opus-5-5", "Claude Opus 5.5"),
        ("anthropic/claude-sonnet-4", "Claude Sonnet 4"),
        ("gpt-5.1-codex", "GPT-5.1 Codex"),
        ("gpt-5-codex-max", "GPT-5 Codex Max"),
        ("gpt-4o", "GPT-4o"),
        ("o4-mini", "o4 Mini"),
        ("gemini-2.5-pro", "Gemini 2.5 Pro"),
        ("models/gemini-3-pro-preview", "Gemini 3 Pro Preview"),
        ("", "Unknown model"),
    ])
    func readableNames(_ pair: (String, String)) {
        #expect(ModelName.display(pair.0) == pair.1)
    }
}
