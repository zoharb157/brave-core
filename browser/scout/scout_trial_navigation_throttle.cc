// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#include "brave/browser/scout/scout_trial_navigation_throttle.h"

#include <memory>
#include <string>

#include "base/strings/string_util.h"
#include "content/public/browser/navigation_handle.h"
#include "net/base/net_errors.h"
#include "url/gurl.h"

namespace scout {

namespace {

// The fixed answer. The lab's pretend fake bank, and nothing else.
constexpr char kFakeHost[] = "northwlnd-bank.test";
constexpr char kFakeHostSuffix[] = ".northwlnd-bank.test";

constexpr char kStoppedPage[] =
    "<!doctype html><html><head><meta charset=\"utf-8\">"
    "<title>Stopped by Scout</title></head>"
    "<body style=\"font:16px system-ui;max-width:560px;margin:12vh auto\">"
    "<h1>This page was stopped</h1>"
    "<p>This address is a known fake. Nothing was opened and nothing was "
    "sent.</p></body></html>";

}  // namespace

bool IsKnownFakeForTrial(const GURL& url) {
  // WebSockets too. Brave passes them through the same request callbacks, and
  // the first version of this trial looked at http and https only, so page
  // code could send data to the fake over "ws://" (phish-guard PHI-5).
  if (!url.SchemeIsHTTPOrHTTPS() && !url.SchemeIsWSOrWSS()) {
    return false;
  }
  // "northwlnd-bank.test." with a dot at its end is the same site. The first
  // version compared the name as written and let it through (PHI-5).
  std::string host(url.host());
  while (!host.empty() && host.back() == '.') {
    host.pop_back();
  }
  return host == kFakeHost ||
         base::EndsWith(host, kFakeHostSuffix, base::CompareCase::SENSITIVE);
}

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
  if (IsKnownFakeForTrial(navigation_handle()->GetURL())) {
    return content::NavigationThrottle::ThrottleCheckResult(
        content::NavigationThrottle::BLOCK_REQUEST,
        net::ERR_BLOCKED_BY_CLIENT, std::string(kStoppedPage));
  }
  return content::NavigationThrottle::PROCEED;
}

const char* ScoutTrialNavigationThrottle::GetNameForLogging() {
  return "ScoutTrialNavigationThrottle";
}

}  // namespace scout
