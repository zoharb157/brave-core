// Copyright 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Onboarding
import Preferences
import Scout
import Shared
import Web

/// Retains the guard for a tab.
///
/// `AnyTabPolicyDecider` holds deciders **weakly**, so a decider nothing else
/// owns is silently dropped and the guard never runs — a failure that looks
/// exactly like "the browser isn't checking anything". Storing the helper in
/// `TabDataValues` is how Brave's own helpers stay alive; we follow that.
extension TabDataValues {
  private struct ScoutTabHelperKey: TabDataKey {
    static var defaultValue: ScoutTabHelper?
  }
  public var scoutTabHelper: ScoutTabHelper? {
    get { self[ScoutTabHelperKey.self] }
    set { self[ScoutTabHelperKey.self] = newValue }
  }
}

@MainActor
public class ScoutTabHelper: TabPolicyDecider, @preconcurrency TabObserver {
  weak var tab: (any TabState)?
  /// For the engines someone added, which Scout cannot filter.
  weak var searchEngines: SearchEngines?

  public init(tab: some TabState, searchEngines: SearchEngines?) {
    self.tab = tab
    self.searchEngines = searchEngines
    tab.addPolicyDecider(self)
    // For pages that change their address without loading — see
    // `tabDidCommitSameDocumentNavigation`. The policy decider never hears
    // about those.
    tab.addObserver(self)
  }

  public func tab(
    _ tab: some TabState,
    shouldAllowRequest request: URLRequest,
    requestInfo: WebRequestInfo
  ) async -> WebPolicyDecision {
    guard let requestURL = request.url else { return .allow }

    // Only gate top-level document loads. `requestInfo.isMainFrame` is the
    // reliable test — Brave's Shields decider documents that
    // `sourceFrame.isMainFrame` is unreliable on session restore.
    guard ["http", "https", "data", "blob", "file"].contains(requestURL.scheme),
      requestInfo.isMainFrame
    else { return .allow }

    // Never gate internal pages (our own interstitial, error pages, NTP).
    if InternalURL(requestURL) != nil {
      return .allow
    }

    // "Continue anyway" covers the navigation the user chose and the redirects
    // it follows — nothing further. It used to write the site's registrable
    // domain into Brave's per-tab "user proceeded" set, which waved through
    // every later navigation to that domain in that tab: continuing past one
    // block unchecked the whole site for the life of the tab, and unchecked it
    // per domain, so continuing on one encyclopedia article unchecked every
    // article. Choosing to see one page says nothing about the next.
    if continueApproval.allows(requestURL, origin: Self.origin(of: requestInfo)) {
      return .allow
    }

    // The navigation we re-issued ourselves after an allow. Let it through
    // exactly once — even a fail-open allow, which is never cached.
    if approvedURL == requestURL {
      approvedURL = nil
      return .allow
    }

    // A results page is a wall of thumbnails and snippets: unfiltered, it shows
    // explicit material before anything is clicked. Someone who blocks adult
    // content gets the engine's own filter pinned on.
    if Preferences.Scout.safeSearch.value,
      let filtered = SafeSearch.enforced(requestURL)
    {
      tab.loadRequest(URLRequest(url: filtered))
      return .cancel
    }

    // YouTube's own Restricted Mode, asserted before the page loads. Re-asserted
    // on every visit rather than set once: YouTube rewrites this cookie when
    // anyone turns the switch off inside the site, and a filter a child can
    // switch off from the page it is filtering is not one.
    if Preferences.Scout.safeSearch.value, RestrictedMode.governs(requestURL),
      !restrictedURLs.contains(requestURL),
      await restrictYouTube(in: tab)
    {
      // Re-issue at most once per URL per tab. The cookie is expected to stick
      // and the second pass then goes straight through — but if it ever didn't
      // (a store that drops it, YouTube rewriting PREF as the page loads), an
      // unbounded re-issue would be an endless reload on the site it is
      // supposed to be protecting.
      noteRestricted(requestURL)
      tab.loadRequest(request)
      return .cancel
    }

    // Results from an engine whose filter Scout cannot pin on. Nothing about
    // the address can be changed to fix them, so there is no way on offered.
    if let decision = ScoutSearchFilter.block(for: requestURL, engines: searchEngines) {
      stopUnfilteredSearch(decision, for: requestURL, in: tab)
      return .cancel
    }

    let services = ScoutServices.shared

    // A site first seen in a private tab is checked like any other, but its
    // verdict is never written to disk.
    if tab.isPrivate {
      services.notePrivateNavigation(to: requestURL)
    }

    // Known already (policy list or cached verdict): no checking page at all.
    if let decision = services.guard_.decideImmediately(requestURL) {
      // Nothing was fetched for this one; say so, since "did the cache decide
      // this?" is the first question when a page gets through it shouldn't.
      ScoutActivityReporter.shared.record(
        decision, for: requestURL,
        source: decision.verdict == nil ? .none : .cache, isPrivate: tab.isPrivate)
      // The verdict was past its life but inside the grace window: it decided
      // this navigation, and a fresh one lands before the next.
      if decision.isStale {
        let isPrivate = tab.isPrivate
        Task { await services.refresh(requestURL, isPrivate: isPrivate) }
      }
      if decision.type == .allow { return .allow }
      Self.note(decision, for: requestURL, in: tab)
      ScoutPages.record(decision, for: requestURL)
      showScoutPage(for: requestURL, in: tab)
      return .cancel
    }

    // Nothing is known about this site, so a check has to run: it fetches and
    // AI-analyses the page, which takes seconds. What happens during those
    // seconds is the one place a supervised phone and a self-supervised one
    // part ways.
    // An address already shaped like a trap takes the waiting path whoever is
    // using the phone. That is not a block and not a second opinion: the real
    // verdict still decides, and a legitimate page at an odd address opens a
    // few seconds later than it would have. What it stops is a phishing page
    // being readable — and typeable into — for the whole time its verdict is
    // in flight, which is the only time it needs.
    let behaviour =
      NavigationGuard.mayRenderWhileChecking(requestURL)
      ? NavigationGuard.missBehaviour(supervised: ScoutSupervision.shared.isOn)
      : .wait
    switch behaviour {

    // Supervised: nothing renders until the verdict lands. Show that work
    // rather than freezing the tab — cancel, show the checking page, and hand
    // the site over only once it has been judged. Not rendering before a
    // verdict is the promise supervision is sold on, and it is not tradeable
    // for speed.
    case .wait:
      ScoutPages.beginCheck(requestURL)
      showScoutPage(for: requestURL, in: tab)

      // Read now, while the tab is certainly alive: a private tab closed
      // during the check must still have its visit treated as private.
      let isPrivate = tab.isPrivate
      Task { @MainActor [weak self, weak tab] in
        let decision = await services.decide(requestURL, isPrivate: isPrivate)
        Self.settle(decision, for: requestURL, in: tab, isPrivate: isPrivate)
        // Only act if the tab is still showing this site's checking page; if
        // the user has moved on, the recorded decision just waits in the cache.
        guard let self, let tab, ScoutPages.siteURL(fromPageURL: tab.visibleURL) == requestURL
        else { return }

        if decision.type == .allow {
          approvedURL = requestURL
          handOver(request, in: tab)
        } else {
          // Same URL as the checking page, so it replaces it in history; the
          // page handler now serves the recorded result.
          showScoutPage(for: requestURL, in: tab)
        }
      }
      return .cancel

    // Unsupervised: this person chose their own blocked categories, for
    // themselves. They get the page now, and lose it if the verdict is bad.
    case .renderOptimistically:
      // Captured now, synchronously, while the tab is certainly alive — not
      // read off `tab` when the verdict lands. A private tab's store dies with
      // the tab, and the tab can be gone by then: closed by the user, or
      // closed by supervision being switched on, which shuts every private tab
      // (`ScoutSupervision.supervisionDidBegin`). Reading it late would hand
      // the shred a nil store; with no store there is nothing to delete, which
      // is the right answer, and `shredOrigin` refuses to substitute the
      // default one for it.
      let dataStore = tab.configuration?.websiteDataStore
      // The same goes for whether the visit was private.
      let isPrivate = tab.isPrivate

      Task { @MainActor [weak self, weak tab] in
        let decision = await services.decide(requestURL, isPrivate: isPrivate)
        Self.settle(decision, for: requestURL, in: tab, isPrivate: isPrivate)
        // Anything the checking page would have stopped is stopped here too.
        // `.warn` and `.block` are both stops; letting a warn through only on
        // this path would mean a suspicious site, or a failed check on a phone
        // set to ask, quietly stayed open because the answer happened to be
        // slow.
        guard decision.type != .allow else { return }

        // Swap the view — but only if the tab is still on this site. If the
        // user has already moved on, replacing what they went to next would
        // take back a page nobody judged.
        //
        // `baseDomain` is nil for an address literal, and two nils comparing
        // equal would match this tab against any other hostless URL.
        if let self, let tab, let site = requestURL.baseDomain,
          tab.visibleURL?.baseDomain == site
        {
          // Note: this pushes a history entry over the live page rather than
          // replacing it, so Back returns to the blocked address and the check
          // runs again. The waiting path can use `location.replace` because it
          // is scripting its own internal page; here the live page is the
          // site's, and a web origin cannot `location.replace` to
          // `internal://`. A cached block simply blocks again on the way back;
          // an `.unavailable` warn, which is never cached, is re-checked and
          // — per the gate below — deletes nothing either way.
          showScoutPage(for: requestURL, in: tab)
        }

        // Then shred, whatever the tab ended up showing. The page ran while
        // the check was in flight — it executed its scripts, set its cookies
        // and filled its storage — and all of that exists whether or not the
        // tab is still on it. Swapping the view does not undo any of it;
        // deleting it is what makes "taken back" mean something.
        //
        // The gate is narrower than the swap above, deliberately. Stopping is
        // right for any non-allow, but deleting someone's cookies, storage and
        // saved credentials is only right when something actually judged the
        // page. A timeout or a lost signal on a phone set to "ask when a check
        // fails" stops the page and offers "Continue anyway", without
        // shredding anything, and the user is not logged out for no reason.
        //
        // `type == .block` used to carry that on its own, because a failed
        // check could only come back `.allow` or `.warn`. It can come back a
        // block now: `resolveFailure` reads the address, and a trap-shaped one
        // is refused whatever the fail mode says. That is still a page nothing
        // read — the address was recognised, not judged — so it is named here
        // beside `.unavailable` rather than left to fall through. Note the
        // asymmetry is only on this path: the waiting path never deletes
        // anything on a warn either, because there the page never ran.
        guard decision.type == .block,
          decision.reason != .unavailable, decision.reason != .uncheckedAddress,
          let dataStore
        else { return }

        // Twice, a beat apart. `showScoutPage` only *starts* a navigation;
        // nothing awaits its commit, and `dataRecords` → `removeData` is
        // itself read-then-delete — so a response still in flight can land
        // between the read and the delete and write a fresh entry for the site
        // just cleared (observed on williamhill.com, which came back in Manage
        // Website Data with a cache entry after a shred-then-swap ordering).
        // The swap-first ordering shrank that window; it did not close it. The
        // second pass is the same answer `TabManager.forgetDataDelayed` gives
        // to the same problem, and after it the tab is long since off the site
        // and has nothing left in flight.
        await services.shredOrigin(requestURL, in: dataStore)
        try? await Task.sleep(seconds: 2)

        // The second pass exists only to catch a response still in flight
        // when the first one ran — it is not meant to catch a user who has
        // since decided, deliberately, to keep browsing this site. If
        // "Continue anyway" (or "Always allow") fired in the gap, or the tab
        // is simply sitting on the site again, deleting cookies/storage now
        // would yank the rug out from under a page the user just chose to
        // keep, possibly logging them out right after they logged in.
        //
        // `baseDomain` is nil for an address literal; as above, two nils
        // comparing equal would false-match against any other hostless URL,
        // so the skip only applies when there is an actual domain to compare.
        //
        // `continuedPage` is what carries "Continue anyway fired in the gap".
        // Asking the tab what it is showing is not enough on its own: the
        // continue only *starts* a navigation, and if that load has not
        // committed within the two seconds — a slow site, a slow network —
        // the tab is still on the interstitial and the skip would miss,
        // deleting the cookies of the page the user just chose to keep.
        if let site = requestURL.baseDomain,
          tab?.visibleURL?.baseDomain == site
            || continuedPage?.baseDomain == site
            || ScoutServices.shared.siteRules.rule(for: requestURL) == .allow
        {
          return
        }

        await services.shredOrigin(requestURL, in: dataStore)
      }
      return .allow
    }
  }

  /// The bookkeeping a settled check does, whichever path it came down: the
  /// activity log, the record of what was stopped, the result the page handler
  /// will serve, and the mark in the URL bar.
  ///
  /// The notification is posted even when the user has moved on. It says a
  /// verdict was stored, which is true regardless of what is on screen, and
  /// the toolbar simply re-reads the site it is actually showing.
  ///
  /// `isPrivate` is read when the navigation was decided, never off `tab`
  /// here. The tab is held weakly and a private tab closed during the check is
  /// nil by now; reading it then reported the visit as a normal one.
  private static func settle(
    _ decision: Scout.Decision, for url: URL, in tab: (any TabState)?, isPrivate: Bool
  ) {
    ScoutActivityReporter.shared.record(
      decision, for: url, source: .service, isPrivate: isPrivate)
    if decision.type != .allow, tab != nil {
      note(decision, for: url, isPrivate: isPrivate)
    }
    ScoutPages.record(decision, for: url)
    // The mark in the URL bar reads the stored verdict; tell it there is one.
    NotificationCenter.default.post(name: ScoutServices.verdictDidChange, object: nil)
  }

  private func stopUnfilteredSearch(
    _ decision: Scout.Decision, for url: URL, in tab: some TabState
  ) {
    ScoutActivityReporter.shared.record(decision, for: url, source: .none, isPrivate: tab.isPrivate)
    Self.note(decision, for: url, in: tab)
    ScoutPages.record(decision, for: url)
    showScoutPage(for: url, in: tab)
  }

  /// Records a stopped navigation, so Settings → Protection can show what
  /// happened. A private tab is excluded: the point of one is that the visit
  /// leaves no trace, and a log naming the site would be exactly that trace.
  private static func note(_ decision: Scout.Decision, for url: URL, in tab: some TabState) {
    note(decision, for: url, isPrivate: tab.isPrivate)
  }

  private static func note(_ decision: Scout.Decision, for url: URL, isPrivate: Bool) {
    guard !isPrivate, let host = url.host else { return }
    ScoutServices.shared.blockLog.record(
      site: host, reason: decision.reason, categories: decision.matchedCategories)
  }

  // MARK: - Pages that change their address without loading

  /// The page key last looked at in this tab, so a fragment, or a page
  /// rewriting its own address to the same page, does not ask again.
  private var lastPageKey: String?

  private static func pageKey(_ url: URL?) -> String? {
    url.map { VerdictCache.cacheKey(for: $0, perPageHosts: ScoutServices.perPageHosts) }
  }

  public func tabDidCommitNavigation(_ tab: some TabState) {
    lastPageKey = Self.pageKey(tab.visibleURL)
    takeBackIfCertificateIsWrong(tab)
  }

  /// The certificate's standing is settled after the page commits, not with
  /// it, so this is where a page that went on past the warning is caught.
  public func tabDidChangeVisibleSecurityState(_ tab: some TabState) {
    takeBackIfCertificateIsWrong(tab)
  }

  /// Answers a page that loaded over a certificate that did not check out.
  ///
  /// A certificate that fails brings up the browser's own warning, and behind
  /// "Advanced" is a button that goes on anyway — the exact tap that makes an
  /// intercepted connection or a fake hotspot work. Nothing is asked of the
  /// guard along that path: the page commits, and this is the first thing to
  /// hear about it.
  ///
  /// Supervised, it is taken back, the way the optimistic path takes back a
  /// page whose verdict arrived late.
  ///
  /// Unsupervised, the choice stands. It was made at an explicit warning by
  /// someone the phone belongs to, and Scout's rule everywhere else is that
  /// the user's own answer wins — `decideImmediately` consults their allow
  /// list before it consults the threat lists, for the same reason.
  ///
  /// But it is written down. This used to return before recording anything, so
  /// the one tap that undoes HTTPS left no trace in the log the user can read
  /// — and a browser that counts what it checked and what it let through
  /// should not be silent about the most consequential thing it let through.
  /// The row says warned and continued, which is what happened.
  private func takeBackIfCertificateIsWrong(_ tab: some TabState) {
    guard tab.visibleSecureContentState == .invalidCertificate,
      let url = tab.visibleURL, InternalURL(url) == nil
    else { return }

    let supervised = ScoutSupervision.shared.isOn
    let decision = Scout.Decision(
      type: supervised ? .block : .warn, reason: .insecureCertificate)
    ScoutActivityReporter.shared.record(
      decision, for: url, source: .none, isPrivate: tab.isPrivate, continued: !supervised)
    guard supervised else { return }
    Self.note(decision, for: url, in: tab)
    ScoutPages.record(decision, for: url)
    showScoutPage(for: url, in: tab)
  }

  /// A page changed its address from script: the next short, a subreddit
  /// opened inside the app. No navigation happened, so the decider above never
  /// ran, and on the sites Scout checks page by page only the first page of a
  /// visit was ever checked.
  ///
  /// The page is already on screen by the time this runs, so this can only
  /// take it back, as the optimistic path does — a supervised phone cannot
  /// hold these the way it holds a load. Unlike that path it does not delete
  /// the site's data on a block: for one bad short that would sign the user
  /// out of the whole site.
  public func tabDidCommitSameDocumentNavigation(_ tab: some TabState) {
    guard let url = tab.visibleURL else { return }
    // A results page that searches again without loading.
    if let decision = ScoutSearchFilter.block(for: url, engines: searchEngines) {
      stopUnfilteredSearch(decision, for: url, in: tab)
      return
    }
    guard let key = InPageNavigation.keyToCheck(
        url, perPageHosts: ScoutServices.perPageHosts, lastKey: lastPageKey)
    else { return }
    lastPageKey = key
    // The page the user chose to continue into is theirs to see.
    if continuedPage == url { return }

    let services = ScoutServices.shared
    if tab.isPrivate {
      services.notePrivateNavigation(to: url)
    }

    if let decision = services.guard_.decideImmediately(url) {
      ScoutActivityReporter.shared.record(
        decision, for: url,
        source: decision.verdict == nil ? .none : .cache, isPrivate: tab.isPrivate)
      if decision.isStale {
        let isPrivate = tab.isPrivate
        Task { await services.refresh(url, isPrivate: isPrivate) }
      }
      guard decision.type != .allow else { return }
      Self.note(decision, for: url, in: tab)
      ScoutPages.record(decision, for: url)
      showScoutPage(for: url, in: tab)
      return
    }

    let isPrivate = tab.isPrivate
    Task { @MainActor [weak self, weak tab] in
      let decision = await services.decide(url, isPrivate: isPrivate)
      Self.settle(decision, for: url, in: tab, isPrivate: isPrivate)
      // Only if the tab is still on this page: a feed scrolled on while the
      // check ran must not lose the page the user moved to.
      guard decision.type != .allow, let self, let tab, Self.pageKey(tab.visibleURL) == key
      else { return }
      self.showScoutPage(for: url, in: tab)
    }
  }

  /// One-shot pass for the navigation this helper re-issues after an allow.
  private var approvedURL: URL?

  /// The navigation responded, which spends any "Continue anyway" permit.
  ///
  /// This is the whole reason the permit is bounded in time rather than by the
  /// look of a request. WebKit reports an address typed into the URL bar the
  /// same way it reports a redirect — programmatic, type `.other` — so nothing
  /// about the request tells them apart. When they happen does: a redirect
  /// arrives before the navigation responds, and the next thing the user asks
  /// for arrives after it. Without this the next address typed inherited the
  /// permit and opened unchecked, which is exactly what shipped.
  public func tab(
    _ tab: some TabState,
    shouldAllowResponse response: URLResponse,
    responseInfo: WebResponseInfo
  ) async -> WebPolicyDecision {
    continueApproval.noteArrival(isMainFrame: responseInfo.isForMainFrame)
    return .allow
  }

  /// The navigation failed or was stopped, so any permit it held is spent.
  ///
  /// A continued page that never responds — no DNS, a timeout — never
  /// reaches the response check above, and its permit used to outlive it:
  /// the next address typed arrived as `.other`, was taken for its redirect,
  /// and opened unchecked. A user stop is reported here too, as a cancelled
  /// navigation.
  public func tab(_ tab: some TabState, didFailNavigationWithError error: Error) {
    continueApproval.noteFailure()
  }

  /// A load that ends without a response and without an error still ends.
  /// Only the continued navigation's own end counts: `noteFailure` ignores
  /// anything before the permit has let its navigation through.
  public func tabDidStopLoading(_ tab: some TabState) {
    continueApproval.noteFailure()
  }

  /// What this tab remembers about a "Continue anyway": permission to finish
  /// that one navigation, and the page the user chose to see.
  private var continueApproval = ContinueApproval()

  /// The page the user chose to see despite a block, for the title check —
  /// never permission to navigate.
  var continuedPage: URL? { continueApproval.chosenPage }

  /// Approves exactly this navigation. Called by the interstitial's
  /// "Continue anyway".
  func approveContinue(to url: URL) {
    continueApproval.approve(url)
  }

  /// The user asked for a page from the address bar or a bookmark. WebKit
  /// reports that load the way it reports a redirect, so without this a
  /// continued page still loading would hand its permit to the address typed
  /// over it.
  func userDidRequestPage() {
    continueApproval.noteNewRequest()
  }

  /// Who asked for this navigation.
  ///
  /// Anything the user did counts as the user asking. A redirect, a meta
  /// refresh or a script navigation is the page continuing what is already
  /// under way, and only those extend a permit.
  private static func origin(of info: WebRequestInfo) -> NavigationOrigin {
    if info.isUserInitiated { return .user }
    switch info.navigationType {
    case .linkActivated, .formSubmitted, .formResubmitted, .backForward, .reload:
      return .user
    case .other:
      return .page
    }
  }

  /// Navigations already re-issued to carry YouTube's Restricted Mode cookie.
  ///
  /// Bounded, and ordered oldest-first so the oldest goes when it is full. It
  /// exists only to stop a reload loop on the page being re-issued, which is a
  /// question about the last few navigations; kept as a plain set it grew for
  /// every distinct video watched in a tab and was never emptied.
  private var restrictedURLs: Set<URL> = []
  private var restrictedOrder: [URL] = []
  /// Far more than a loop needs, far less than a long watching session makes.
  private static let maxRestrictedURLs = 50

  private func noteRestricted(_ url: URL) {
    guard restrictedURLs.insert(url).inserted else { return }
    restrictedOrder.append(url)
    if restrictedOrder.count > Self.maxRestrictedURLs {
      restrictedURLs.remove(restrictedOrder.removeFirst())
    }
  }

  /// Writes YouTube's Restricted Mode into the cookie the site itself reads.
  ///
  /// - Returns: whether anything changed, and so whether the navigation has to
  ///   be made again to carry the new cookie. A visit that is already
  ///   restricted returns false and goes straight through.
  private func restrictYouTube(in tab: some TabState) async -> Bool {
    guard let store = tab.configuration?.websiteDataStore.httpCookieStore else { return false }
    let existing = await store.allCookies().first {
      $0.name == RestrictedMode.cookieName && $0.domain.hasSuffix("youtube.com")
    }
    if let existing, RestrictedMode.isRestricted(existing.value) { return false }

    let value = RestrictedMode.restricting(existing?.value ?? "")
    guard
      let cookie = HTTPCookie(properties: [
        .name: RestrictedMode.cookieName,
        .value: value,
        .domain: RestrictedMode.cookieDomain,
        .path: "/",
        .secure: true,
        // Two years, which is what YouTube itself sets. A session cookie would
        // drop the setting the next time the app is relaunched.
        .expires: Date().addingTimeInterval(2 * 365 * 24 * 3600),
      ])
    else { return false }
    await store.setCookie(cookie)
    return true
  }

  private func showScoutPage(for siteURL: URL, in tab: some TabState) {
    guard let request = ScoutPages.pageRequest(for: siteURL) else { return }
    tab.loadRequest(request)
  }

  /// Makes the navigation the checking page stood in for, now that it is
  /// allowed.
  ///
  /// A plain page load is handed over by address, in place of the checking
  /// page. A form post cannot be: an address carries no method and no body, so
  /// re-issuing one by address turned it into a GET, and the sign-in, payment
  /// check or OAuth step it was posting to got an empty request and failed.
  /// Those are made again from the original request, method, body and
  /// headers intact. The checking page then stays behind it in history, which
  /// is the lesser cost; Back from a posted page asks to resend it anyway.
  private func handOver(_ request: URLRequest, in tab: some TabState) {
    guard let url = request.url else { return }
    let method = request.httpMethod?.uppercased() ?? "GET"
    guard method != "GET" || request.httpBody != nil || request.httpBodyStream != nil else {
      replaceCheckingPage(with: url, in: tab)
      return
    }
    var replay = request
    // The web view takes a body as data only, and asserts on a stream. The
    // original request was cancelled, so nothing else will read this one;
    // read it here. A stream that cannot be read is dropped rather than left
    // to crash the tab, and the load then goes out without a body, as every
    // allowed post did before.
    if let stream = replay.httpBodyStream {
      replay.httpBodyStream = nil
      replay.httpBody = Self.readAll(stream)
    }
    tab.loadRequest(replay)
  }

  /// A request body handed over as a stream, as data. Capped, since it is
  /// held in memory: a form post is small, and one that is not is better
  /// failed than read without limit.
  ///
  /// Read until the stream says it has ended, which is `read` returning zero
  /// — not until `hasBytesAvailable` goes false, which only says no bytes are
  /// ready *yet*. WebKit hands over a bound pair whose producer is still
  /// filling it, and such a stream commonly starts out not-ready: looping on
  /// that read the body as empty and the upload this whole hand-over exists
  /// to preserve went out with nothing in it, which is the failure it was
  /// written to fix.
  private static func readAll(_ stream: InputStream) -> Data? {
    let limit = 32 * 1024 * 1024
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = stream.read(&buffer, maxLength: buffer.count)
      if count < 0 { return nil }
      if count == 0 { break }
      data.append(buffer, count: count)
      if data.count > limit { return nil }
    }
    return data.isEmpty ? nil : data
  }

  /// Hand the allowed site over in place of the checking page, so Back skips
  /// the checking page.
  private func replaceCheckingPage(with siteURL: URL, in tab: some TabState) {
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: siteURL.absoluteString, options: .fragmentsAllowed),
      let literal = String(data: data, encoding: .utf8)
    else {
      tab.loadRequest(URLRequest(url: siteURL))
      return
    }
    tab.evaluateJavaScriptUnsafe("location.replace(\(literal))")

    // The script does not always take. Once a link preview has been opened in
    // a tab, the web view drops navigations the checking page starts itself —
    // before any decider sees them — and the page sat on "Checking" for good
    // while the site had long been allowed. If the tab is still idle on this
    // checking page a moment later, reload it: it is now served as the result,
    // whose immediate refresh also takes the checking page's place in history.
    Task { @MainActor [weak tab] in
      try? await Task.sleep(for: Self.handOffGrace)
      guard let tab, !tab.isLoading,
        ScoutPages.siteURL(fromPageURL: tab.visibleURL) == siteURL
      else { return }
      tab.reload()
    }
  }

  /// How long the page's own hand-off gets before it is taken as lost.
  private static let handOffGrace = Duration.seconds(1.5)
}

