// Copyright 2023 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreData
import Foundation

/// A group of the tokens Brave Wallet tracked for the user.
///
/// Scout does not offer the wallet, so nothing reads or writes these any more. The entity stays
/// because it is part of the store's schema on people's devices.
public final class WalletUserAssetGroup: NSManagedObject {
  @NSManaged public var groupId: String
  @NSManaged public var walletUserAssets: Set<WalletUserAsset>?
}
