// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Shared
import UIKit

extension URL {
  public enum Brave {
    // Scout: links shown in Scout's own UI go to Scout's pages; the rest belong
    // to Brave features Scout hides (see ScoutFeatures).
    public static let community = ScoutContact.supportURL
    public static let privacy = ScoutContact.privacyURL
    public static let braveNews = URL(string: "https://brave.com/brave-news/")!
    public static let braveNewsPrivacy = URL(string: "https://brave.com/privacy/#brave-news")!
    public static let braveOffers = URL(string: "https://offers.brave.com/")!
    public static let playlist = URL(string: "https://brave.com/playlist")!
    public static let rewardsOniOS = URL(string: "https://brave.com/rewards-ios/")!
    public static let rewardsUnverifiedPublisherLearnMoreURL = URL(
      string: "https://brave.com/faq-rewards/#unclaimed-funds"
    )!
    public static let termsOfUse = ScoutContact.termsURL
    public static let batTermsOfUse = URL(
      string: "https://basicattentiontoken.org/user-terms-of-service/"
    )!
    public static let ntpTutorialPage = URL(string: "https://brave.com/ja/ntp-tutorial")!
    public static let privacyFeatures = ScoutContact.privacyURL
    public static let support = ScoutContact.supportURL
    public static let p3aHelpArticle = ScoutContact.supportURL
    public static let safeBrowsingHelp = ScoutContact.supportURL
    public static let screenTimeHelp = URL(
      string: "https://support.apple.com/guide/security/secd8831e732/web"
    )!
    public static let newTabTakeoverLearnMoreLinkUrl = URL(
      string:
        "https://support.brave.app/hc/en-us/articles/35182999599501"
    )!
    public static let surveyPanelistLearnMoreLinkUrl = URL(
      string:
        "https://support.brave.app/hc/en-us/articles/36550092449165"
    )!
  }
  public enum Apple {
    public static let manageSubscriptions = URL(
      string: "https://apps.apple.com/account/subscriptions"
    )

    public static let dataImportSupport = URL(
      string: "https://support.apple.com/en-ca/guide/iphone/iph1852764a6/18.0/ios/18.0"
    )!
  }
  public enum WebUI {
    public enum Wallet {
      public static let home = URL(string: "brave://wallet/crypto/portfolio/assets")!
      public static let buy = URL(string: "brave://wallet/crypto/buy")!
      public static let send = URL(string: "brave://wallet/crypto/send")!
      public static let swap = URL(string: "brave://wallet/crypto/swap")!
      public static let deposit = URL(string: "brave://wallet/crypto/deposit")!
      public static let activity = URL(string: "brave://wallet/crypto/portfolio/activity")!
    }
    public static let wallet = Wallet.self
  }
  public static let brave = Brave.self
  public static let apple = Apple.self
  public static let webUI = WebUI.self
}

public struct AppURLScheme {
  /// The apps URL scheme for the current build channel
  public static var appURLScheme: String {
    Bundle.main.infoDictionary?["BRAVE_URL_SCHEME"] as? String ?? "scout"
  }
}
