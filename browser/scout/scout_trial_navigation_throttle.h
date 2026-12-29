// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef BRAVE_BROWSER_SCOUT_SCOUT_TRIAL_NAVIGATION_THROTTLE_H_
#define BRAVE_BROWSER_SCOUT_SCOUT_TRIAL_NAVIGATION_THROTTLE_H_

#include "base/memory/weak_ptr.h"
#include "content/public/browser/navigation_throttle.h"

namespace scout {

struct ScoutVerdict;

// A trial, not a product (phish-guard PHI-4). Before a page load leaves the
// browser, and again on every redirect, it asks the helper program about the
// address (see scout_helper_client.h) and holds the load until the answer
// comes. "Block" and "ask the owner" stop the load and show a page with the
// checker's reason, so the site never receives a visit. Anything else, and no
// answer at all, lets the load go on.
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
  void OnAnswer(const ScoutVerdict& verdict);

  base::WeakPtrFactory<ScoutTrialNavigationThrottle> weak_factory_{this};
};

}  // namespace scout

#endif  // BRAVE_BROWSER_SCOUT_SCOUT_TRIAL_NAVIGATION_THROTTLE_H_
