// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#include "brave/browser/scout/scout_helper_client.h"

#include <utility>

#include "base/containers/fixed_flat_set.h"
#include "base/environment.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/stringprintf.h"
#include "base/task/sequenced_task_runner.h"
#include "base/values.h"
#include "brave/browser/scout/scout_known_fakes.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/net/system_network_context_manager.h"
#include "content/public/browser/browser_thread.h"
#include "net/base/load_flags.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/mojom/fetch_api.mojom.h"
#include "services/network/public/mojom/url_loader_factory.mojom.h"

namespace scout {

namespace {

constexpr int kDefaultPort = 18460;
constexpr char kPortVariable[] = "SCOUT_HELPER_PORT";
// For measuring only: SCOUT_HELPER_CACHE=0 makes every address ask again.
constexpr char kCacheVariable[] = "SCOUT_HELPER_CACHE";

// The checker waits one second at most. The browser waits a little longer
// for the helper, so the checker's own "took too long" answer can arrive.
constexpr base::TimeDelta kMaxWait = base::Milliseconds(1200);
// An answer for a host is reused this long. Every part of a page asks, and
// most parts come from the same host.
constexpr base::TimeDelta kKeepFor = base::Seconds(5);
constexpr size_t kMaxKept = 256;
// "Couldn't check" is reused this long, and only for the same address, and
// only when the helper itself said it.
constexpr base::TimeDelta kKeepNotCheckedFor = base::Seconds(2);
constexpr size_t kMaxAnswerBytes = 16 * 1024;
constexpr size_t kMaxReasonChars = 300;

// The words of checker/CONTRACT.md, version 0. A word that isn't here comes
// from a newer checker, and is treated as "couldn't check".
constexpr auto kAnswers = base::MakeFixedFlatSet<std::string_view>(
    {"belongs_to_brand", "unknown", "could_not_check", "suspicious", "fake"});
constexpr auto kActions = base::MakeFixedFlatSet<std::string_view>(
    {"continue", "continue_without_details", "ask_owner", "block"});

int ReadPort() {
  auto env = base::Environment::Create();
  int port = 0;
  if (auto value = env->GetVar(kPortVariable);
      value && base::StringToInt(*value, &port) && port > 0 && port < 65536) {
    return port;
  }
  return kDefaultPort;
}

bool ReadKeepAnswers() {
  auto env = base::Environment::Create();
  auto value = env->GetVar(kCacheVariable);
  return !value || *value != "0";
}

// The name without final dots: "northwlnd-bank.test." is the same site.
std::string HostWithoutFinalDots(const GURL& url) {
  std::string host(url.host());
  while (!host.empty() && host.back() == '.') {
    host.pop_back();
  }
  return host;
}

// The address the helper is asked about. The checker reads http and https
// addresses only and removes one final dot, so the browser asks about the
// matching http(s) address for a WebSocket, and removes every final dot
// itself. A user name and password in the address are left out.
GURL QuestionFor(const GURL& url) {
  GURL::Replacements change;
  if (url.SchemeIs("ws")) {
    change.SetSchemeStr("http");
  } else if (url.SchemeIs("wss")) {
    change.SetSchemeStr("https");
  }
  const std::string host = HostWithoutFinalDots(url);
  change.SetHostStr(host);
  change.ClearUsername();
  change.ClearPassword();
  change.ClearRef();
  return url.ReplaceComponents(change);
}

net::NetworkTrafficAnnotationTag Annotation() {
  return net::DefineNetworkTrafficAnnotation("scout_helper_check", R"(
    semantics {
      sender: "Scout page check, a trial"
      description:
        "Asks a helper program on this computer whether an address is a "
        "known fake, before the browser opens it or sends a request to it."
      trigger: "Every page load, redirect and network request."
      data: "The address about to be opened."
      destination: LOCAL
    }
    policy {
      cookies_allowed: NO
      setting: "This trial cannot be turned off."
      policy_exception_justification: "A trial build, not a product."
    })");
}

ScoutVerdict CouldNotCheck() {
  // The contract: when a page opens, "couldn't check" continues, and the
  // agent is told not to enter details. The browser has no way to tell the
  // agent, so here it only continues.
  return ScoutVerdict();
}

ScoutVerdict ReadAnswer(const std::optional<std::string>& body) {
  if (!body) {
    return CouldNotCheck();
  }
  std::optional<base::DictValue> dict =
      base::JSONReader::ReadDict(*body, base::JSON_PARSE_RFC);
  if (!dict) {
    return CouldNotCheck();
  }
  const std::string* answer = dict->FindString("answer");
  const std::string* action = dict->FindString("action");
  const std::string* reason = dict->FindString("reason");
  if (!answer || !action || !reason || !kAnswers.contains(*answer) ||
      !kActions.contains(*action) || *answer == "could_not_check") {
    return CouldNotCheck();
  }
  ScoutVerdict verdict;
  verdict.checked = true;
  verdict.ask_owner = *action == "ask_owner";
  verdict.stop = *action == "block" || verdict.ask_owner;
  verdict.reason = reason->substr(0, kMaxReasonChars);
  return verdict;
}

// Did the helper itself say "couldn't check"? That is different from the
// browser giving up on the helper after 1.2 seconds, or not being able to
// read the answer.
bool HelperSaidCouldNotCheck(const std::optional<std::string>& body) {
  if (!body) {
    return false;
  }
  std::optional<base::DictValue> dict =
      base::JSONReader::ReadDict(*body, base::JSON_PARSE_RFC);
  const std::string* answer = dict ? dict->FindString("answer") : nullptr;
  return answer && *answer == "could_not_check";
}

// May this answer be reused for other addresses on the same host? Only when
// the checker says it covers the host or the whole domain. An answer for one
// link, or with no word about it, covers that link only.
bool CoversHost(const std::optional<std::string>& body) {
  if (!body) {
    return false;
  }
  std::optional<base::DictValue> dict =
      base::JSONReader::ReadDict(*body, base::JSON_PARSE_RFC);
  const std::string* applies = dict ? dict->FindString("appliesTo") : nullptr;
  return applies && (*applies == "host" || *applies == "domain");
}

}  // namespace

ScoutHelperClient::Pending::Pending() = default;
ScoutHelperClient::Pending::Pending(Pending&&) = default;
ScoutHelperClient::Pending::~Pending() = default;

// static
ScoutHelperClient* ScoutHelperClient::Get() {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  static base::NoDestructor<ScoutHelperClient> instance;
  return instance.get();
}

ScoutHelperClient::ScoutHelperClient()
    : port_(ReadPort()),
      keep_answers_(ReadKeepAnswers()),
      helper_url_(base::StringPrintf("http://127.0.0.1:%d/check", port_)) {}

ScoutHelperClient::~ScoutHelperClient() = default;

bool ScoutHelperClient::ShouldAsk(const GURL& url) const {
  if (!url.SchemeIsHTTPOrHTTPS() && !url.SchemeIsWSOrWSS()) {
    return false;
  }
  // The helper's own address is never checked, or asking would ask again.
  // The browser's own question doesn't pass through the request callback
  // anyway; this is for a page that points at the helper.
  if (url.EffectiveIntPort() == port_ &&
      (url.host() == "127.0.0.1" || url.host() == "localhost")) {
    return false;
  }
  return true;
}

std::optional<ScoutVerdict> ScoutHelperClient::AnswerNow(const GURL& url) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!ShouldAsk(url)) {
    ScoutVerdict verdict;
    verdict.checked = true;
    return verdict;
  }
  // While the browser's own copy of the known fakes is still being read at
  // start-up, nothing is answered: the caller holds the page or the request
  // and calls Ask(), which waits for the read.
  if (!ScoutKnownFakes::Get()->ready()) {
    return std::nullopt;
  }
  // The browser's own copy of the known fakes comes first. A fake we already
  // know is stopped whatever the helper says, and when it says nothing.
  if (std::optional<std::string> reason =
          ScoutKnownFakes::Get()->ReasonIfFake(url)) {
    ScoutVerdict verdict;
    verdict.checked = true;
    verdict.stop = true;
    verdict.reason = *reason;
    return verdict;
  }
  auto it = kept_.find(HostWithoutFinalDots(url));
  if (it == kept_.end()) {
    // The same address couldn't be checked a moment ago: don't wait again.
    auto failed = not_checked_.find(QuestionFor(url).spec());
    if (failed != not_checked_.end()) {
      if (failed->second > base::TimeTicks::Now()) {
        return CouldNotCheck();
      }
      not_checked_.erase(failed);
    }
    return std::nullopt;
  }
  if (it->second.until <= base::TimeTicks::Now()) {
    kept_.erase(it);
    return std::nullopt;
  }
  return it->second.verdict;
}

void ScoutHelperClient::AskWhenFakesAreRead(const GURL& url,
                                            AnswerCallback callback) {
  if (std::optional<ScoutVerdict> known = AnswerNow(url)) {
    std::move(callback).Run(*known);
    return;
  }
  Ask(url, std::move(callback));
}

void ScoutHelperClient::Ask(const GURL& url, AnswerCallback callback) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!ScoutKnownFakes::Get()->ready()) {
    ScoutKnownFakes::Get()->WhenReady(
        base::BindOnce(&ScoutHelperClient::AskWhenFakesAreRead,
                       weak_factory_.GetWeakPtr(), url, std::move(callback)));
    return;
  }
  const GURL question_url = QuestionFor(url);
  const std::string question = question_url.spec();

  auto found = pending_.find(question);
  if (found != pending_.end()) {
    found->second.callbacks.push_back(std::move(callback));
    return;
  }

  network::mojom::URLLoaderFactory* factory = nullptr;
  if (g_browser_process && g_browser_process->system_network_context_manager()) {
    factory =
        g_browser_process->system_network_context_manager()->GetURLLoaderFactory();
  }
  if (!factory) {
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(std::move(callback), CouldNotCheck()));
    return;
  }

  base::DictValue body;
  body.Set("url", question);
  body.Set("moment", "open");

  // The browser's own request, made outside any profile: it doesn't pass
  // through the request callback, carries no cookies, and goes straight to
  // this computer even when a proxy is set.
  auto request = std::make_unique<network::ResourceRequest>();
  request->url = helper_url_;
  request->method = "POST";
  request->credentials_mode = network::mojom::CredentialsMode::kOmit;
  request->load_flags = net::LOAD_BYPASS_PROXY | net::LOAD_DISABLE_CACHE;

  Pending pending;
  pending.host = HostWithoutFinalDots(question_url);
  pending.callbacks.push_back(std::move(callback));
  pending.loader =
      network::SimpleURLLoader::Create(std::move(request), Annotation());
  pending.loader->AttachStringForUpload(
      base::WriteJson(body).value_or("{}"), "application/json");
  pending.loader->SetTimeoutDuration(kMaxWait);
  network::SimpleURLLoader* loader = pending.loader.get();
  pending_.emplace(question, std::move(pending));
  loader->DownloadToString(
      factory,
      base::BindOnce(&ScoutHelperClient::OnHelperAnswered,
                     weak_factory_.GetWeakPtr(), question),
      kMaxAnswerBytes);
}

void ScoutHelperClient::OnHelperAnswered(const std::string& question,
                                         std::optional<std::string> body) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  const ScoutVerdict verdict = ReadAnswer(body);
  auto found = pending_.find(question);
  if (found == pending_.end()) {
    return;
  }
  // "Couldn't check" is never kept for the host. It is kept two seconds for
  // this one address, so the same page load doesn't wait a second time. Only
  // when the helper itself said it. When the browser's own wait ran out, the
  // question may only have stood in line behind slow ones, and the second
  // question of the page load is what still gets the real answer. A page
  // could fill that line on purpose just before it opens a known fake.
  if (keep_answers_ && !verdict.checked && HelperSaidCouldNotCheck(body)) {
    if (not_checked_.size() >= kMaxKept) {
      not_checked_.clear();
    }
    not_checked_[question] = base::TimeTicks::Now() + kKeepNotCheckedFor;
  }
  if (keep_answers_ && verdict.checked && CoversHost(body)) {
    if (kept_.size() >= kMaxKept) {
      kept_.clear();
    }
    kept_[found->second.host] = {verdict, base::TimeTicks::Now() + kKeepFor};
  }
  Finish(question, verdict);
}

void ScoutHelperClient::Finish(const std::string& question,
                               const ScoutVerdict& verdict) {
  auto found = pending_.find(question);
  if (found == pending_.end()) {
    return;
  }
  Pending pending = std::move(found->second);
  pending_.erase(found);
  for (auto& callback : pending.callbacks) {
    std::move(callback).Run(verdict);
  }
}

}  // namespace scout
