//
//  MigrationListTests.swift
//  HomeAutomationServer
//

import Fluent
@testable import ServerKit
import Testing

struct MigrationListTests {
    @Test("A new database starts from exactly one migration")
    func listHoldsOneMigration() {
        #expect(ServerMigrations.all.count == 1)
    }

    /// Fluent stores these names in `_fluent_migrations`. They come from the time the code lived in the
    /// module `Server`; a changed name makes Fluent run the migration again against a live database.
    @Test("The migrations keep the names production already stored")
    func namesAreStable() {
        #expect(ServerMigrations.all.map(\.name) == ["Server.InitialSchema"])
    }
}
