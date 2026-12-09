//
//  DeliveryQueue.swift
//  HomeAutomationKit
//

import Foundation
import HAModels
import Shared

/// Sends ``Delivery`` values through the ``NotificationSender`` in the order they were handed over.
/// It knows no feature: the caller supplies the content.
actor DeliveryQueue: Log {
    private let sender: any NotificationSender
    /// The send that was handed over last; the next one waits for it, also while an earlier send is slow.
    private var tail: Task<Void, Never>?
    /// When each push id was last sent, for rate limits of automations.
    private var pushDates: [String: Date] = [:]
    /// How many deliveries were handed over so far; lets a test wait until one reached the queue.
    private(set) var handedOver = 0

    /// How long one send may take before the next delivery goes ahead without it.
    private let sendTimeout: Duration

    init(sender: any NotificationSender, sendTimeout: Duration = .seconds(30)) {
        self.sender = sender
        self.sendTimeout = sendTimeout
    }

    /// Returns when this delivery was sent or failed; a failure is logged.
    func deliver(_ delivery: Delivery) async {
        handedOver += 1
        // Recorded now, not after the send: a second trigger during a slow send must see this one as sent.
        let previousDate = markHandedOver(delivery)
        let previous = tail
        let task = Task { [self] in
            await previous?.value
            // An APNS send has no deadline of its own: a stalled connection would hold every later delivery and
            // the lane of every run that waits for one. The send that is given up may still arrive late.
            do {
                try await raceTimeout(sendTimeout, timeoutError: { DeliveryTimeout() }, operation: { await self.send(delivery, previousDate: previousDate) })
            } catch {
                log.warning("Delivery timed out, the next one goes ahead", metadata: ["delivery": "\(delivery)"])
            }
        }
        tail = task
        await task.value
    }

    func lastPushDate(id: String) -> Date? {
        pushDates[id]
    }

    /// Records the hand-over date of a delivery that has an id; answers the date it replaced.
    private func markHandedOver(_ delivery: Delivery) -> Date? {
        switch delivery {
        case let .push(_, _, id, _, _), let .liveActivity(_, _, _, id?):
            defer { pushDates[id] = Date() }
            return pushDates[id]
        default:
            return nil
        }
    }

    private func send(_ delivery: Delivery, previousDate: Date?) async {
        switch delivery {
        case let .push(title, message, id, category, interruptionLevel):
            do {
                log.debug("Sending notification", metadata: ["title": "\(title)", "id": "\(id)"])
                try await sender.sendNotification(title: title, message: message, id: id, category: category, interruptionLevel: interruptionLevel)
            } catch {
                // Not sent: the rate limit of this id does not count it.
                pushDates[id] = previousDate
                log.warning("Failed to send notification", metadata: ["id": "\(id)", "error": "\(error)"])
            }
        case .retract(let id):
            do {
                log.debug("Retracting notification", metadata: ["id": "\(id)"])
                try await sender.retractNotification(id: id)
            } catch {
                log.warning("Failed to retract notification", metadata: ["id": "\(id)", "error": "\(error)"])
            }
        case let .liveActivity(contentState, activityName, options, id):
            await sender.startOrUpdateLiveActivity(contentState: contentState, activityName: activityName, options: options)
        case let .endLiveActivities(activityType, finalContentState):
            await sender.endAllLiveActivities(ofActivityType: activityType, finalContentState: finalContentState)
        }
    }
}

private struct DeliveryTimeout: Error {}
