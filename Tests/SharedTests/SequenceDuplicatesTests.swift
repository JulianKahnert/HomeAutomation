import Shared
import Testing

struct SequenceDuplicatesTests {
    @Test func listsEachRepeatedKeyOnceSorted() {
        #expect(["b", "a", "b", "c", "a", "b"].duplicates(of: { $0 }) == ["a", "b"])
    }

    @Test func usesTheKey() {
        #expect([(1, "x"), (2, "y"), (3, "x")].duplicates(of: \.1) == ["x"])
    }

    @Test func noRepeatGivesNothing() {
        #expect(["a", "b"].duplicates(of: { $0 }).isEmpty)
    }
}
