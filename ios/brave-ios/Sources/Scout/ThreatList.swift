import Foundation

/// Somewhere to look before trusting anything Scout already believes.
public protocol ThreatListProviding {
  func listsAsThreat(_ url: URL) -> Bool
}

/// Hosts that are publicly known to be phishing or serving malware.
///
/// The mirror image of `WarmList`, and deliberately built the same way: a file
/// of host names, refreshed now and then, read before the network check so the
/// phone can answer for itself. What it answers is the opposite. A warm list
/// entry says "this one is fine, don't wait"; an entry here says "this one is
/// known to be an attack, don't open it at all".
///
/// It exists because the two things that decide a page before the network —
/// the cache and the warm list — both say safe, and neither of them can learn
/// otherwise. A site is checked, found clean, cached for a week, and is then
/// compromised or bought by somebody phishing on the Tuesday after. The
/// service's own check can be fooled too: a convincing clone of a bank reads
/// to a model exactly like the bank. A list built from reports of real attacks
/// catches both cases, and catches them without asking the network anything.
///
/// Not part of `VerdictCache`, for the same reason `WarmList` is not: forty
/// thousand entries poured through a two-thousand-entry LRU would evict
/// everything this phone earned by browsing, and these are not verdicts. There
/// is no title, no summary and no reasons here — a listed host is blocked on
/// the fact that it is listed, which is all the file knows.
public final class ThreatList: ThreatListProviding {
  public var count: Int { hosts.count }

  /// How many individual pages are listed, as distinct from whole hosts.
  public var pageCount: Int { pages.prefixes.count + pages.exact.count }

  /// When this data was fetched, so a screen can say how old the protection
  /// it is offering actually is.
  public var downloadedAt: Date { builtAt }

  /// Whether this list is still answering.
  ///
  /// Past `maxAge` `listsAsThreat` returns false for everything, which is the
  /// right answer — stale threat data keeps a cleaned-up site blocked with
  /// nothing on the page to explain it. But it is also protection quietly
  /// ending, and nothing outside this type could tell. The same reading the
  /// lookup does, offered to whatever wants to say so out loud.
  public var isAnswering: Bool {
    let age = now().timeIntervalSince(builtAt)
    return age > -Self.clockSlack && age < maxAge
  }

  private let hosts: Set<String>
  /// Pages on hosts that are otherwise fine. See `pages(fromFilterText:)`.
  private let pages: PageRules
  private let perPageHosts: Set<String>
  private let builtAt: Date
  private let now: () -> Date
  private let maxAge: TimeInterval

  /// How far behind the list's own timestamp this phone's clock may be.
  ///
  /// Same slack, same reason as `WarmList`: a clock set forward makes a fresh
  /// list look ancient, a clock set back makes an ancient one look fresh, and
  /// an age that can be negative is not an age. Here the consequence points
  /// the other way, though — where a warm list that stops answering only costs
  /// a wait, this one stopping means an attack site gets through to the
  /// ordinary check. That is still the right way to fail: the check is what
  /// decided these pages before this list existed.
  private static let clockSlack: TimeInterval = 24 * 3600

  /// - Parameter hosts: lower-cased host names, already parsed. The store
  ///   holds the parsed set and never the file it came from, so a list that
  ///   costs three megabytes to download costs a set of strings to keep.
  /// - Parameter builtAt: when the data was fetched. The lists themselves are
  ///   rebuilt every twelve hours and say so in a comment header, but they do
  ///   not carry a machine-readable build time, so this is the download's own
  ///   timestamp rather than the publisher's.
  /// - Parameter maxAge: how long the data may go on blocking for. Past it the
  ///   list answers `false` to everything and the page takes the ordinary
  ///   route. Stale threat data is worse than no threat data: a site that was
  ///   compromised, cleaned up and delisted would otherwise stay blocked for
  ///   as long as the phone kept the file, with nothing on the page to explain
  ///   why and nothing the user could do about it.
  /// - Parameter perPageHosts: the sites where one host name covers thousands
  ///   of unrelated people's pages, as `VerdictCache` and `WarmList` are given
  ///   them. The browser owns that list; nothing is hard-coded here.
  /// - Parameter pages: individual pages on hosts that are otherwise fine.
  ///   Not subtracted against `perPageHosts` the way `hosts` is, and that is
  ///   the whole point of them: `weebly.com/someones-phishing-page` is a
  ///   statement about one tenant, which is exactly what a bare `weebly.com`
  ///   entry would not be.
  public init(hosts: Set<String>, pages: PageRules = PageRules(), builtAt: Date,
              now: @escaping () -> Date,
              maxAge: TimeInterval, perPageHosts: Set<String> = []) {
    // Refused here as well as at parse time, because a set can also be built
    // by hand. A bare shared-hosting domain in this list blocks every tenant
    // of it, and no report about one tenant justifies that.
    self.hosts = hosts.subtracting(perPageHosts)
    self.pages = pages
    self.perPageHosts = perPageHosts
    self.builtAt = builtAt
    self.now = now
    self.maxAge = maxAge
  }

  /// Whether `url` is on the list — as the exact host, or as any parent of it
  /// down to the registrable domain.
  ///
  /// The parent walk is what makes a listing worth having. Phishing is hosted
  /// on a name registered for it half an hour ago, and the report names
  /// whichever host the victim was sent to; the next victim gets a different
  /// subdomain of the same registration. Walking up covers those without
  /// covering anything else.
  ///
  /// It stops at the registrable domain and goes no further, because the label
  /// above it is a public suffix — one report about a `.com` phishing site
  /// must never come out as "`.com` is a threat". It also walks whole labels
  /// only, so `notbad-example.com` is not a child of `bad-example.com`: it is
  /// a different registration that merely reads like one, which is exactly the
  /// trick these sites are built on.
  ///
  /// It stops at a `perPageHosts` site too, and for the same reason one label
  /// higher. `weebly.com`, `pages.dev` and `vercel.app` are one registration
  /// shared by everybody who signed up for one, so the registrable domain is
  /// not a boundary there — it is the landlord. The lists carry over four
  /// thousand `weebly.com` subdomains today, each named for the page it was
  /// reported for; a single bare `weebly.com` line appearing upstream one
  /// morning would otherwise take every tenant down with it, on every phone
  /// that downloaded the file, with nothing on the page to explain it.
  public func listsAsThreat(_ url: URL) -> Bool {
    let age = now().timeIntervalSince(builtAt)
    guard age > -Self.clockSlack, age < maxAge else { return false }
    guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
    // The page rules first, and outside the walk entirely. The walk answers
    // "is this site reported?", and for a shortener or a document service the
    // answer is no and always will be — it even stops early at exactly those
    // hosts. The link somebody was actually sent is on the list by its path.
    if listsAsThreatPage(url, host: host) { return true }
    let site = eTLDPlusOne(host)
    var candidate = host
    while true {
      if hosts.contains(candidate) { return true }
      // The registrable domain is the last thing worth asking about. Checked
      // before we stop, not after, so a list that names the bare domain
      // catches every page on it.
      if candidate == site { return false }
      guard let dot = candidate.firstIndex(of: ".") else { return false }
      candidate = String(candidate[candidate.index(after: dot)...])
      // A host that ran out of labels without ever reaching `site` means the
      // two disagree about what a site is. Stop rather than loop.
      if candidate.isEmpty { return false }
      // Walking into a shared-hosting name would be asking about the landlord
      // rather than the tenant, so the walk ends one step short of it.
      if perPageHosts.contains(candidate) { return false }
    }
  }

  /// Page rules, split by how each one may be matched.
  public struct PageRules: Sendable, Equatable {
    /// `host/path` — matches that page and anything under it.
    public var prefixes: Set<String>
    /// `host/path?query` — matches that URL and nothing else.
    public var exact: Set<String>

    public init(prefixes: Set<String> = [], exact: Set<String> = []) {
      self.prefixes = prefixes
      self.exact = exact
    }

    public var isEmpty: Bool { prefixes.isEmpty && exact.isEmpty }
  }

  private func listsAsThreatPage(_ url: URL, host: String) -> Bool {
    guard !pages.isEmpty else { return false }
    let path = url.path.lowercased()
    for key in Self.pageKeys(host: host, path: path) where pages.prefixes.contains(key) {
      return true
    }
    guard !pages.exact.isEmpty else { return false }
    let query = url.query.map { "?\($0)" } ?? ""
    return pages.exact.contains("\(host)\(path.isEmpty ? "/" : path)\(query.lowercased())")
  }

  /// The keys a URL could be listed under as a prefix, longest first: the page
  /// itself, then each directory above it. Stops short of the bare host, which
  /// the host set already answers for.
  ///
  /// This is how `||host/path^` is honoured without a pattern matcher — a rule
  /// matches its own page and anything under it, and cannot match a longer
  /// sibling. `bit.ly/4qabm4S` must not answer for `bit.ly/4qabm4S2`.
  static func pageKeys(host: String, path: String) -> [String] {
    var candidate = path
    while candidate.hasSuffix("/") { candidate.removeLast() }
    guard candidate.count > 1 else { return [] }
    var keys: [String] = []
    while candidate.count > 1 {
      keys.append("\(host)\(candidate)")
      guard let slash = candidate.lastIndex(of: "/"), slash != candidate.startIndex else { break }
      candidate = String(candidate[candidate.startIndex..<slash])
    }
    return keys
  }

  // MARK: - Reading the published files

  /// Host names from one of the published filter files.
  ///
  /// The files are adblock syntax, and are written for a content blocker that
  /// can match a whole URL. Scout can only decide a host, so it reads the
  /// lines that are about a host and ignores the rest:
  ///
  /// - `||host^` is the shape this understands: a whole host, nothing else.
  /// - A bare host on its own line is the same statement without the syntax,
  ///   and the published files carry thousands of them.
  /// - Anything carrying `/`, `*`, `$` or `#` is dropped, and dropping it is
  ///   the point rather than a simplification. Those rules name a *page* —
  ///   `||0.gravatar.com/avatar/…^$all`, `||1drv.ms/o/…^$all` — and the host
  ///   in front of the slash is an ordinary site someone hosted one attack
  ///   page on. Taking the host off those lines would block Gravatar,
  ///   OneDrive, Weebly and every other host anybody has ever been phished
  ///   through. A page-level rule needs page-level matching, which is the
  ///   service's job, not this file's.
  /// - `!` comments, exception rules (`@@`), and anything that does not read
  ///   as a host name are dropped as well.
  ///
  /// Nothing here trusts the file to be well formed. It is downloaded from the
  /// internet, it can arrive truncated or be something else entirely, and a
  /// junk line has to cost one skipped line rather than a wrong block.
  public static func hosts(fromFilterText text: String) -> Set<String> {
    var found: Set<String> = []
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { continue }
      // One test for every option, path, wildcard and cosmetic rule at once,
      // applied before anything is unwrapped so no shape can slip past by
      // being unwrapped first.
      if line.contains("/") || line.contains("*") || line.contains("$")
        || line.contains("#") || line.contains("@")
      {
        continue
      }
      var candidate = Substring(line)
      if candidate.hasPrefix("||") {
        candidate = candidate.dropFirst(2)
        guard candidate.hasSuffix("^") else { continue }
        candidate = candidate.dropLast()
      } else if candidate.hasSuffix("^") {
        // `host^` without the anchor is not a rule these files emit, and
        // guessing at what it meant is how a parser starts accepting things
        // nobody wrote.
        continue
      }
      let host = candidate.lowercased()
      guard isHostName(host) else { continue }
      found.insert(host)
    }
    return found
  }

  /// The pages named by one of the published filter files.
  ///
  /// Two fifths of the phishing list is this shape — 27,935 of 67,944 rules
  /// the day it was counted — and all of it used to be dropped here, under a
  /// comment saying page-level matching was the service's job. It is the
  /// service's job, and the service does it now; this is the same reading on
  /// the phone, so the answer arrives before the network does and survives a
  /// check that times out.
  ///
  /// What is in them is the case nothing else covers: `bit.ly/4qabm4S`,
  /// `qrco.de/befLga`, `docs.google.com/presentation/d/e/…/pub`. The host is
  /// a shortener or a document service millions of people use legitimately —
  /// it is on `perPageHosts` for that very reason — so blocking the host is
  /// out of the question, and the path is the entire identity of the thing
  /// that was reported.
  ///
  /// A rule carrying a query matches that URL and nothing else. Cutting the
  /// query off and keeping the path is the obvious reading and the list says
  /// why not: seventy-two rules share
  /// `forms.office.com/pages/responsepage.aspx`, which is also where every
  /// legitimate Microsoft Form is served from, and the same goes for
  /// `app.powerbi.com/view` and `app.hubspot.com/login`. The query is what
  /// tells the phishing ones apart.
  ///
  /// An option is not a path either. `||gravatar.com/avatar/$image` says
  /// "images under this path"; read as a page it would take every avatar on
  /// the internet. `$all` is the only option these publishers emit and the
  /// only one honoured.
  public static func pages(fromFilterText text: String) -> PageRules {
    var rules = PageRules()
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard line.hasPrefix("||"), !line.contains("*"), !line.contains("#"), !line.contains("@")
      else { continue }
      var rule = Substring(line.dropFirst(2))
      if let dollar = rule.firstIndex(of: "$") {
        guard rule[rule.index(after: dollar)...] == "all" else { continue }
        rule = rule[rule.startIndex..<dollar]
      }
      if let caret = rule.firstIndex(of: "^") { rule = rule[rule.startIndex..<caret] }
      guard let slash = rule.firstIndex(of: "/") else { continue }
      let host = String(rule[rule.startIndex..<slash])
      guard isHostName(host) else { continue }
      let rest = rule[slash...]
      guard let question = rest.firstIndex(of: "?") else {
        var path = String(rest)
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty else { continue }
        rules.prefixes.insert("\(host)\(path)")
        continue
      }
      _ = question
      // `&amp;` where the publisher escaped the separator for HTML.
      rules.exact.insert("\(host)\(rest)".replacingOccurrences(of: "&amp;", with: "&"))
    }
    return rules
  }

  /// Whether `host` reads as a host name: labels of letters, digits and
  /// hyphens, separated by dots, with at least two of them.
  ///
  /// Deliberately strict, and deliberately not a URL parse. `URL(string:)`
  /// accepts a great deal that is not a host, and every accepted line here
  /// becomes a block nobody can appeal — so the bar is "this could not be
  /// anything but a host name". A single label is refused too: no registrable
  /// domain has one, and a stray word from a mangled download would otherwise
  /// match every host under it.
  static func isHostName(_ host: String) -> Bool {
    guard !host.isEmpty, host.count <= 253 else { return false }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2 else { return false }
    return labels.allSatisfy { label in
      guard !label.isEmpty, label.count <= 63 else { return false }
      guard label.first != "-", label.last != "-" else { return false }
      return label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
  }

  // MARK: - Keeping it between launches

  /// The parsed hosts, as the bytes to write to disk.
  ///
  /// One host per line after a header naming the format and when the data was
  /// fetched. Not JSON: forty thousand quoted strings is a megabyte of
  /// punctuation and a parse that builds an array of them before the set can
  /// be made, on a path that runs at launch. Lines cost a split.
  public func serialize() -> Data {
    var text = "\(Self.header) \(Int(builtAt.timeIntervalSince1970))\n"
    text += hosts.sorted().joined(separator: "\n")
    // Two marker lines rather than a second file: a page set and the host set
    // it came from have to age together, and one file is one timestamp. The
    // markers cannot be mistaken for content — neither a host name nor a
    // `host/path` key can contain a space.
    text += "\n\(Self.prefixMarker)\n"
    text += pages.prefixes.sorted().joined(separator: "\n")
    text += "\n\(Self.exactMarker)\n"
    text += pages.exact.sorted().joined(separator: "\n")
    return Data(text.utf8)
  }

  /// Reads back what `serialize()` wrote, or nil if the file is not that.
  ///
  /// A file that fails to read is not an empty list: answering nothing is the
  /// correct outcome, but it has to come back as "there is no list here" so
  /// the store keeps looking rather than installing a list of no hosts and
  /// calling it current.
  public convenience init?(
    data: Data, now: @escaping () -> Date, maxAge: TimeInterval,
    perPageHosts: Set<String> = []
  ) {
    let text = String(decoding: data, as: UTF8.self)
    var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
    guard let first = lines.first, first.hasPrefix(Self.header),
      let stamp = TimeInterval(first.dropFirst(Self.header.count).trimmingCharacters(in: .whitespaces))
    else { return nil }
    lines.removeFirst()
    var hosts: Set<String> = []
    var pages = PageRules()
    hosts.reserveCapacity(lines.count)
    var section = 0
    for line in lines {
      let value = line.trimmingCharacters(in: .whitespaces)
      if value == Self.prefixMarker {
        section = 1
        continue
      }
      if value == Self.exactMarker {
        section = 2
        continue
      }
      switch section {
      case 0:
        // Checked again on the way in. The file lives in a container other
        // processes can write to, and a host that fails the same test it
        // passed on the way out means these are not our bytes.
        guard Self.isHostName(value) else { continue }
        hosts.insert(value)
      case 1:
        guard Self.isPageKey(value) else { continue }
        pages.prefixes.insert(value)
      default:
        guard Self.isPageKey(value) else { continue }
        pages.exact.insert(value)
      }
    }
    self.init(
      hosts: hosts, pages: pages, builtAt: Date(timeIntervalSince1970: stamp), now: now,
      maxAge: maxAge, perPageHosts: perPageHosts)
  }

  /// The same suspicion `isHostName` applies to a host, applied to a key: a
  /// host that reads as one, then a path. A malformed key here is a block
  /// nobody can appeal, exactly as a malformed host would be.
  static func isPageKey(_ key: String) -> Bool {
    guard let slash = key.firstIndex(of: "/"), slash != key.startIndex else { return false }
    guard key.index(after: slash) != key.endIndex else { return false }
    return isHostName(String(key[key.startIndex..<slash]))
  }

  /// Bumped from 1 when the page rules arrived. A version 1 file fails to
  /// parse and the store treats that as "no list here" and downloads a fresh
  /// one — which is what should happen, since a version 1 file holds no pages
  /// and would otherwise read as a list that simply has none.
  private static let header = "# scout-threat-list 2"
  private static let prefixMarker = "# pages prefix"
  private static let exactMarker = "# pages exact"
}
