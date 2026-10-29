// Copyright 2022 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Data
import Foundation

/// Rperesents a blocked ad or tracker.
struct PrivacyReportsTracker: Identifiable {
  let name: String
  let count: Int

  var id: String {
    name
  }

  /// The trackers Brave Shields blocked, most frequent first.
  static func sorted(shieldItems: Set<CountableEntity>) -> [PrivacyReportsTracker] {
    shieldItems
      .map { PrivacyReportsTracker(name: $0.name, count: $0.count) }
      .sorted(by: { $0.count > $1.count })
  }
}
