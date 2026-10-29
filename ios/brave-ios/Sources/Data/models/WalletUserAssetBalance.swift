// Copyright 2023 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreData
import Foundation

/// A token balance Brave Wallet cached for the user.
///
/// Scout does not offer the wallet, so nothing reads or writes these any more. The entity stays
/// because it is part of the store's schema on people's devices.
public final class WalletUserAssetBalance: NSManagedObject {
  @NSManaged public var contractAddress: String
  @NSManaged public var symbol: String
  @NSManaged public var chainId: String
  @NSManaged public var tokenId: String
  @NSManaged public var balance: String
  @NSManaged public var accountAddress: String
}
