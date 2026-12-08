@testable import ServerKit
import Testing

struct CommandRuntimeTests {
    @Test(arguments: [["Server"], ["Server", "serve"], ["Server", "--hostname", "0.0.0.0"], ["Server", "serve", "--port", "1"]])
    func theServerRuns(arguments: [String]) {
        #expect(startsRuntime(arguments: arguments))
    }

    @Test(arguments: ["migrate", "migrate-history", "import-inventory", "routes"])
    func aOneOffCommandStartsNoRuntime(command: String) {
        #expect(!startsRuntime(arguments: ["Server", command]))
    }
}
