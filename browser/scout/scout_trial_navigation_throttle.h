// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef BRAVE_BROWSER_SCOUT_SCOUT_TRIAL_NAVIGATION_THROTTLE_H_
#define BRAVE_BROWSER_SCOUT_SCOUT_TRIAL_NAVIGATION_THROTTLE_H_

#include "content/public/browser/navigation_throttle.h"

class GURL;

namespace scout {

// The trial's fixed answer: is this the lab's pretend fake bank?
bool IsKnownFakeForTrial(const GURL& url);

// A trial, not a product. It stops the browser from opening one pretend fake
// page, with the answer fixed in the code and no checker behind it. It exists
// to find out how much work a check built into the desktop browser takes, and
// what such a check can and can't see (phish-guard PHI-4).
//
// It runs before the request leaves the browser, and again on every redirect,
// so the fake site never receives a visit.
class ScoutTrialNavigationThrottle : public content::NavigationThrottle {
 public:
  explicit ScoutTrialNavigationThrottle(
      content::NavigationThrottleRegistry& registry);
  ~ScoutTrialNavigationThrottle() override;

  ScoutTrialNavigationThrottle(const ScoutTrialNavigationThrottle&) = delete;
  ScoutTrialNavigationThrottle& operator=(const ScoutTrialNavigationThrottle&) =
      delete;

  static void MaybeCreateAndAdd(content::NavigationThrottleRegistry& registry);

  // content::NavigationThrottle:
  ThrottleCheckResult WillStartRequest() override;
  ThrottleCheckResult WillRedirectRequest() override;
  const char* GetNameForLogging() override;

 private:
  ThrottleCheckResult Check();
};

}  // namespace scout

#endif  // BRAVE_BROWSER_SCOUT_SCOUT_TRIAL_NAVIGATION_THROTTLE_H_
