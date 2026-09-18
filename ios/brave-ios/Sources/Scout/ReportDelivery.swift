// Copyright 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What to do with a batch of activity reports after one attempt to send it.
///
/// The activity log is the one record a parent reads, and the phone holds
/// nothing waiting to be sent on disk — a browser must not carry a list of
/// everywhere it has been. So a batch that is thrown away is gone, and rows
/// that never arrive read exactly like a quiet afternoon. Which failures are
/// worth another attempt is therefore a decision about whether a parent sees
/// what happened, not a networking detail.
public enum ReportDelivery: String, Equatable, Sendable, CaseIterable {
  /// The server took it.
  case sent
  /// Worth another attempt, in memory: offline, a timeout, a rate limit, a
  /// server error, or a credential that needs replacing.
  case retry
  /// This batch will never be accepted. Holding it only delays the events
  /// behind it, and it is counted as lost instead.
  case unsendable

  /// What an HTTP status means for the batch that earned it.
  public static func of(status: Int) -> ReportDelivery {
    switch status {
    case 200..<300:
      return .sent
    case 401:
      // The credential, not the batch. A device token expires, and turning
      // sharing off burns it — the phone mints another and these events are
      // still perfectly good.
      return .retry
    case 408, 425, 429:
      // Too many reports, or too slow, not a bad one. The report route allows
      // sixty a minute per address, which every supervised phone behind one
      // home connection shares.
      return .retry
    case 400..<500:
      // The server read the batch and would not have it. Another attempt sends
      // the same bytes to the same answer.
      return .unsendable
    default:
      // 5xx, and anything a proxy invents. The batch says nothing about it.
      return .retry
    }
  }

  /// How many enqueued events are no longer anywhere in memory, and so are
  /// lost however they were lost.
  ///
  /// Worked out by subtraction rather than counted where the loss happens,
  /// because the commonest loss is the app being killed — and nothing runs
  /// then to do any counting. `unsent` is on disk before that happens;
  /// `pending` and `inFlight` are what is still here to account for.
  ///
  /// Only ever a count. It says some visits are missing, never which.
  public static func lost(unsent: Int, pending: Int, inFlight: Int) -> Int {
    max(0, unsent - max(0, pending) - max(0, inFlight))
  }
}
