import Testing
@testable import Runner

struct RunnerTests {

  /// The Swift algorithm port must stay pixel-identical to the Dart
  /// implementation; both are pinned by test/golden_vectors.json.
  @Test func goldenVectors() {
    #expect(GoldenVectors.verify())
  }
}
