import Foundation

/// Reads the address itself for unambiguous adult markers.
///
/// Every other check in Scout asks about a *site*, and a verdict earned by one
/// page is reused for the rest of the domain — which is what keeps browsing
/// fast, and what let injected spam on a hacked but legitimate domain inherit
/// that domain's clean verdict. A page fetch doesn't help either: the real
/// homepage is real, and the injected page can serve a crawler something else.
///
/// The address is the one signal that is per-page by nature, costs no network
/// call, and cannot be cached away. It catches nothing subtle — that is what
/// the content check is for — but `/xxx-sex-videos` on a food company's domain
/// needs no analysis to recognise.
public enum ExplicitURL {
  /// Markers with no common innocent reading. Deliberately short: a false
  /// positive here blocks a page someone may genuinely need — sexual health,
  /// an anatomy article, a news story — and this product's whole premise is
  /// that the user can still continue, not that guessing is free.
  ///
  /// Bare "sex", "nude", "adult" and "breast" are all excluded for that
  /// reason. Judging those is the content check's job, with the page in hand.
  /// "fetish" and "nsfw" were removed for the same reason: a dictionary
  /// defining the first and a news piece explaining the second were both being
  /// blocked outright. "xxx" is not here either — runs of x are judged by
  /// `hasRunOfX`, which reads a host differently from a path.
  static let markers: Set<String> = [
    "porn", "porno", "pornos", "pornhub", "xvideos", "xnxx", "xhamster",
    "youporn", "redtube", "brazzers", "hentai", "camgirl", "camgirls",
    "chaturbate", "onlyfans", "milf", "milfs", "sextape", "sextapes", "sexcam",
    "sexcams", "sexvideo", "sexvideos", "nudes", "cumshot", "cumshots", "creampie",
    "blowjob", "blowjobs", "deepthroat", "gangbang", "bukkake",
  ]

  /// Words that mean little alone but settle what a marker beside them is
  /// doing.
  ///
  /// "xxx" next to any of these is not a number, and a single adult marker in
  /// a path or a title next to any of these is a page selling the thing
  /// rather than a page reporting on it.
  ///
  /// Mirrors `EXPLICIT_COMPANIONS` in `packages/cross/utils/url.ts`.
  static let companions: Set<String> = [
    "sex", "sexo", "sexe", "video", "videos", "vids", "tube", "cam", "cams",
    "webcam", "webcams", "anal", "teen", "teens", "hardcore", "nude", "escort",
    "escorts", "fuck", "fucking", "hentai", "adult", "hd", "4k",
    // Added when the two-signal rule arrived: the vocabulary of a page
    // selling the thing, which a headline about it does not reach for.
    // "Free hentai streaming" is a real title with one marker in it, and the
    // list as it stood — tuned for what sits beside a run of x — let it
    // through. "free" and "watch" are deliberately not here; a newspaper
    // uses both.
    "streaming", "stream", "clip", "clips", "gallery", "galleries", "pics",
    "amateur", "uncensored",
  ]

  /// Whether a page's own title names explicit content.
  ///
  /// The last line of defence, and the only one that sees what actually
  /// rendered. A verdict describes a site; an injected page on a hacked domain
  /// inherits it, and the address only gives it away when the address happens
  /// to say so. The title is written by the page itself, for the person
  /// reading it — an injected spam page announces exactly what it is, because
  /// that is the whole point of it.
  ///
  /// Same markers as the address, and the same restraint: a page about
  /// legislation or health that merely mentions these words is a page someone
  /// may need, and blocking it is recoverable but not free.
  public static func looksExplicit(title: String) -> Bool {
    let words = tokens(title.lowercased())
    // Two signals, exactly as for a path, and for the same reason: a headline
    // names the thing it is reporting on. "Pornhub age verification | The
    // Guardian" and "Hentai - Wikipedia" are titles, and blocking them here
    // would take back what relaxing the path rule just gave — this check runs
    // on the page after it renders, so it is the second gate on the same
    // pages. A spam page's own title is dense with these words, because
    // announcing what it is selling is the entire point of it.
    if namesTheThing(words) { return true }
    // A title has no host and no segments, so a run of x counts only when a
    // word beside it says what it means — "Super Bowl XXX" is a title too.
    return words.contains(where: isRunOfX) && words.contains(where: { companions.contains($0) })
  }

  /// Whether `url`'s address carries an adult marker.
  ///
  /// Matching is on whole words, split at anything that isn't a letter or
  /// digit, so a marker buried inside an ordinary word never fires: the point
  /// is to catch `/xxx-sex-videos`, not to rediscover why "Scunthorpe" is a
  /// famous problem.
  public static func looksExplicit(_ url: URL) -> Bool {
    guard let host = url.host?.lowercased() else { return false }
    // The host and the path, and deliberately not the query.
    //
    // A marker can be in either of the first two (`porn.example.com`,
    // `example.com/porn`) and those describe where the page is. A query
    // string is what somebody typed. Reading it the same way made searching
    // for a word the same act as visiting it, so `google.com/search?q=…`
    // was blocked — on the google.com domain, which is every search anyone
    // makes about the subject rather than the site itself. Every search
    // engine, since they all put the query there.
    //
    // What this gives up is a redirector that carries its destination in a
    // parameter. Very little: the guard runs again on whatever the redirect
    // lands on, so the address is read there with the target as the host.
    let hostWords = tokens(host)
    if hostWords.contains(where: { markers.contains($0) }) { return true }

    let path = url.path.lowercased()
    let pathWords = tokens(path)
    if namesTheThing(pathWords) { return true }

    return hasRunOfX(host: host, path: path, words: hostWords + pathWords)
  }

  /// Whether a marker here is what the page *is*, rather than what it is
  /// about.
  ///
  /// A host is read differently from a path, and this is the second place
  /// that matters — `hasRunOfX` reached the same conclusion about runs of x
  /// for the same reason. Nobody names a domain `pornhub` by accident, so one
  /// marker in the host settles it. A path is a headline, an article title or
  /// a dictionary entry at least as often as it is a spam slug, and one
  /// marker there settles nothing:
  ///
  ///   theguardian.com/technology/2026/pornhub-age-verification
  ///   en.wikipedia.org/wiki/Hentai
  ///   bbc.com/news/articles/onlyfans-creators-report
  ///   merriam-webster.com/dictionary/milf
  ///
  /// All four were blocked, in the worst way this check can manage: with
  /// `.address`, before anything fetched the page, so with no verdict behind
  /// it and nothing to appeal to. That is the same finding that took
  /// "fetish" and "nsfw" out of the marker list, arriving again for every
  /// other word in it.
  ///
  /// So two signals: a second marker, or one of the companions that say a
  /// page is selling the thing rather than reporting on it.
  ///
  /// What this gives up is a lone `/porn` on a hacked but otherwise clean
  /// domain, caught by the address alone. The errors are not symmetric. That
  /// page is still checked against the public threat lists, still fetched and
  /// rated by the service, and still read by the title check once it renders;
  /// a blocked newspaper has none of those standing behind it.
  private static func namesTheThing(_ words: [String]) -> Bool {
    let found = words.filter { markers.contains($0) }
    if found.isEmpty { return false }
    if found.count >= 2 { return true }
    return words.contains { companions.contains($0) && !markers.contains($0) }
  }

  private static func tokens(_ text: String) -> [String] {
    text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
  }

  private static func isRunOfX(_ word: String) -> Bool {
    word.count >= 3 && word.allSatisfy { $0 == "x" }
  }

  /// Whether a run of x here is the way those sites spell it.
  ///
  /// In a host name it always is — nobody numbers a domain. In a path it is
  /// far more often thirty: Super Bowl XXX and Olympiad XXX were both being
  /// blocked outright as pornography. So in a path it counts only when the
  /// segment is nothing but the run, or a word beside it says what it means.
  ///
  /// The path cannot simply be ignored: this check runs so that an injected
  /// page on a hacked but otherwise clean domain does not inherit that
  /// domain's clean verdict, and such a page is a path, never a host.
  private static func hasRunOfX(host: String, path: String, words: [String]) -> Bool {
    if host.split(separator: ".").contains(where: { isRunOfX(String($0)) }) { return true }
    guard words.contains(where: isRunOfX) else { return false }
    if words.contains(where: { companions.contains($0) }) { return true }
    return path.split(separator: "/").contains { isRunOfX(String($0)) }
  }
}
