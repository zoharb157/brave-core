// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef BRAVE_BROWSER_SCOUT_SCOUT_HELPER_CLIENT_H_
#define BRAVE_BROWSER_SCOUT_SCOUT_HELPER_CLIENT_H_

#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "base/functional/callback.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/time/time.h"
#include "url/gurl.h"

namespace network {
class SimpleURLLoader;
}  // namespace network

namespace scout {

// What the browser does with one address. It comes from the helper's answer.
// The browser never works it out by itself.
struct ScoutVerdict {
  // Refuse the page or the request.
  bool stop = false;
  // The helper said "ask the owner". The browser can't ask yet, so it stops.
  bool ask_owner = false;
  // False when no usable answer came: "couldn't check". Never kept for a
  // host. Kept two seconds for the one address asked about, and only when
  // the helper itself said it, so one page load doesn't wait for it twice.
  bool checked = false;
  // The checker's one sentence. It never holds text from a page.
  std::string reason;
};

// A trial, not a product (phish-guard PHI-4). The check stays in the browser:
// a navigation throttle and a callback on every request. Only the answer
// comes from outside. This class asks a small helper program on this computer,
// which runs the shared JavaScript checker:
//
//   POST http://127.0.0.1:<port>/check  {"url": "...", "moment": "open"}
//   ->  {"answer", "reason", "action", "appliesTo", "expiresAt"}
//
// The port is read once from the environment variable SCOUT_HELPER_PORT, and
// is 18460 when that is missing.
//
// When the helper gives no answer within 1.2 seconds, or an answer this code
// can't read, the verdict is "couldn't check". At the moment a page opens the
// contract says to continue then, so with the helper stopped every page
// opens. That is a known weak point of this design, kept on purpose.
//
// Lives on the UI thread, where both callers run.
class ScoutHelperClient {
 public:
  using AnswerCallback = base::OnceCallback<void(const ScoutVerdict&)>;

  static ScoutHelperClient* Get();

  ScoutHelperClient(const ScoutHelperClient&) = delete;
  ScoutHelperClient& operator=(const ScoutHelperClient&) = delete;

  // The verdict when it is known without asking: an address that is never
  // checked, or an answer kept from a few seconds ago. Otherwise nullopt, and
  // the caller must hold the page or the request and call Ask().
  std::optional<ScoutVerdict> AnswerNow(const GURL& url);

  // Asks the helper. `callback` always runs later, never inside this call.
  void Ask(const GURL& url, AnswerCallback callback);

 private:
  // Asked while the known fakes were still being read: look again, then ask.
  void AskWhenFakesAreRead(const GURL& url, AnswerCallback callback);

  friend class base::NoDestructor<ScoutHelperClient>;

  struct Pending {
    Pending();
    Pending(Pending&&);
    ~Pending();
    std::unique_ptr<network::SimpleURLLoader> loader;
    std::vector<AnswerCallback> callbacks;
    std::string host;
  };
  struct Kept {
    ScoutVerdict verdict;
    base::TimeTicks until;
  };

  ScoutHelperClient();
  ~ScoutHelperClient();

  // False for the helper's own address and for anything that isn't a web
  // address (http, https, ws, wss).
  bool ShouldAsk(const GURL& url) const;
  void OnHelperAnswered(const std::string& question,
                        std::optional<std::string> body);
  void Finish(const std::string& question, const ScoutVerdict& verdict);

  const int port_;
  const bool keep_answers_;
  const GURL helper_url_;
  // Questions on their way to the helper, by the address asked about. A page
  // load asks twice about its address (the throttle and the request
  // callback), and both wait for the one answer.
  std::map<std::string, Pending> pending_;
  // Answers kept for a few seconds, by host.
  std::map<std::string, Kept> kept_;
  // "Couldn't check", kept two seconds, by the one address asked about. A
  // page load asks about its address twice in a row: the throttle, then the
  // request callback. Without this the second question waited a second time,
  // and a page whose check never answers opened after two seconds. The
  // contract allows one. Not kept when the browser gave up waiting for the
  // helper: see OnHelperAnswered().
  std::map<std::string, base::TimeTicks> not_checked_;
  base::WeakPtrFactory<ScoutHelperClient> weak_factory_{this};
};

}  // namespace scout

#endif  // BRAVE_BROWSER_SCOUT_SCOUT_HELPER_CLIENT_H_
