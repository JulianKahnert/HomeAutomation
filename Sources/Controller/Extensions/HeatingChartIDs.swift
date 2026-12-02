//
//  HeatingChartIDs.swift
//  Controller
//

import HAModels

extension HeatingOverviewRoom {
    /// The room as a chart category and selection value (a chart takes text): the id of the room.
    var chartRoom: String { roomID.raw.uuidString }
}

extension HeatingHeatmapCell {
    /// The room as a chart category and selection value (a chart takes text): the id of the room.
    var chartRoom: String { roomID.raw.uuidString }
}
