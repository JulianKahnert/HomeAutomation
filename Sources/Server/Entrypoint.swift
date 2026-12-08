import ServerKit

/// The public server: `ServerKit` without plugins.
@main
enum Entrypoint {
    static func main() async throws {
        try await runServer(plugins: [])
    }
}
