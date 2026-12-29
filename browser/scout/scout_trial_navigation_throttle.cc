// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#include "brave/browser/scout/scout_trial_navigation_throttle.h"

#include <memory>
#include <optional>
#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "base/strings/escape.h"
#include "base/strings/strcat.h"
#include "brave/browser/scout/scout_helper_client.h"
#include "content/public/browser/navigation_handle.h"
#include "net/base/net_errors.h"
#include "url/gurl.h"

namespace scout {

namespace {

// The reason is the checker's sentence. It is written as text, never as
// HTML, and nothing from the page or its address is shown.
content::NavigationThrottle::ThrottleCheckResult Stopped(
    const ScoutVerdict& verdict) {
  std::string page = base::StrCat(
      {"<!doctype html><html><head><meta charset=\"utf-8\">"
       "<title>Stopped by Scout</title></head>"
       "<body style=\"font:16px system-ui;max-width:560px;margin:12vh auto\">"
       "<h1>This page was stopped</h1><p id=\"reason\">",
       base::EscapeForHTML(verdict.reason), "</p><p>",
       verdict.ask_owner
           ? "The owner would have to allow this page, and this browser "
             "can't ask the owner yet. "
           : "",
       "Nothing was opened and nothing was sent.</p></body></html>"});
  return content::NavigationThrottle::ThrottleCheckResult(
      content::NavigationThrottle::BLOCK_REQUEST, net::ERR_BLOCKED_BY_CLIENT,
      std::move(page));
}

}  // namespace

// static
void ScoutTrialNavigationThrottle::MaybeCreateAndAdd(
    content::NavigationThrottleRegistry& registry) {
  registry.AddThrottle(
      std::make_unique<ScoutTrialNavigationThrottle>(registry));
}

ScoutTrialNavigationThrottle::ScoutTrialNavigationThrottle(
    content::NavigationThrottleRegistry& registry)
    : content::NavigationThrottle(registry) {}

ScoutTrialNavigationThrottle::~ScoutTrialNavigationThrottle() = default;

content::NavigationThrottle::ThrottleCheckResult
ScoutTrialNavigationThrottle::WillStartRequest() {
  return Check();
}

content::NavigationThrottle::ThrottleCheckResult
ScoutTrialNavigationThrottle::WillRedirectRequest() {
  return Check();
}

content::NavigationThrottle::ThrottleCheckResult
ScoutTrialNavigationThrottle::Check() {
  const GURL& url = navigation_handle()->GetURL();
  ScoutHelperClient* helper = ScoutHelperClient::Get();
  if (std::optional<ScoutVerdict> known = helper->AnswerNow(url)) {
    return known->stop ? Stopped(*known)
                       : content::NavigationThrottle::ThrottleCheckResult(
                             content::NavigationThrottle::PROCEED);
  }
  // Hold the load until the helper answers. The answer always comes later,
  // after this call has returned.
  helper->Ask(url, base::BindOnce(&ScoutTrialNavigationThrottle::OnAnswer,
                                  weak_factory_.GetWeakPtr()));
  return content::NavigationThrottle::DEFER;
}

void ScoutTrialNavigationThrottle::OnAnswer(const ScoutVerdict& verdict) {
  // Both calls may delete this throttle. Nothing is touched after them.
  if (verdict.stop) {
    CancelDeferredNavigation(Stopped(verdict));
  } else {
    Resume();
  }
}

const char* ScoutTrialNavigationThrottle::GetNameForLogging() {
  return "ScoutTrialNavigationThrottle";
}

}  // namespace scout
