// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#include "brave/browser/scout/scout_trial_request_check.h"

#include <memory>

#include "base/memory/weak_ptr.h"
#include "brave/browser/scout/scout_trial_navigation_throttle.h"
#include "net/base/net_errors.h"

namespace scout {

template <template <typename> class T>
int OnBeforeURLRequest_ScoutTrialWork(
    const brave::ResponseCallback& next_callback,
    T<brave::BraveRequestInfo> ctx) {
  if (IsKnownFakeForTrial(ctx->request_url())) {
    // Refused here and now. Marking the request with set_blocked_by() and
    // carrying on was tried first, and the request still went out: a later
    // callback in this chain has the last word on that mark.
    return net::ERR_BLOCKED_BY_CLIENT;
  }
  return net::OK;
}

template int OnBeforeURLRequest_ScoutTrialWork<std::shared_ptr>(
    const brave::ResponseCallback& next_callback,
    std::shared_ptr<brave::BraveRequestInfo> ctx);

template int OnBeforeURLRequest_ScoutTrialWork<base::WeakPtr>(
    const brave::ResponseCallback& next_callback,
    base::WeakPtr<brave::BraveRequestInfo> ctx);

}  // namespace scout
