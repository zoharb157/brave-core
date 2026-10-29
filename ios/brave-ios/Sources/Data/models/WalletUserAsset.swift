// Copyright 2023 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreData
import Foundation

/// A token Brave Wallet tracked for the user.
///
/// Scout does not offer the wallet, so nothing reads or writes these any more. The entity stays
/// because it is part of the store's schema on people's devices.
public final class WalletUserAsset: NSManagedObject {
  @NSManaged public var contractAddress: String
  @NSManaged public var chainId: String
  @NSManaged public var symbol: String
  @NSManaged public var tokenId: String
  @NSManaged public var visible: Bool
  @NSManaged public var isDeletedByUser: Bool
  @NSManaged public var isSpam: Bool
  @NSManaged public var name: String
  @NSManaged public var logo: String
  @NSManaged public var isCompressed: Bool
  @NSManaged public var isERC20: Bool
  @NSManaged public var isERC721: Bool
  @NSManaged public var isERC1155: Bool
  @NSManaged public var splTokenProgram: NSNumber?
  @NSManaged public var isNFT: Bool
  @NSManaged public var decimals: Int32
  @NSManaged public var coingeckoId: String
  @NSManaged public var coin: Int16
  @NSManaged public var walletUserAssetGroup: WalletUserAssetGroup?
}
