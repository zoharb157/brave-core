// Copyright 2022 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreData
import Foundation

/// A resource Brave VPN reported blocking.
///
/// Scout does not offer the VPN, so nothing records these any more. The entity stays because it is
/// part of the store's schema on people's devices, and clearing the Privacy Hub data still empties it.
public final class BraveVPNAlert: NSManagedObject, CRUD {
  @NSManaged public var action: Int32
  @NSManaged public var category: Int32
  @NSManaged public var host: String
  @NSManaged public var timestamp: Int64
  @NSManaged public var message: String?
  @NSManaged public var title: String?
  @NSManaged public var uuid: String

  public static func clearData() {
    deleteAll()
  }
}
