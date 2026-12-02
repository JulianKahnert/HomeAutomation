//
//  WarnedHomes.swift
//  HomeAutomationServer
//

import HAModels

/// Remembers the homes a job has already warned about, so a home without a location is logged once per process and not
/// on every run of a job that runs every minute.
actor WarnedHomes {
    private var homes: Set<HomeName> = []

    /// `true` the first time it is asked for `home`, `false` afterwards.
    func isFirstWarning(for home: HomeName) -> Bool {
        homes.insert(home).inserted
    }
}
