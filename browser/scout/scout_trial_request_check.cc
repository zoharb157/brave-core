// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#include "brave/browser/scout/scout_trial_request_check.h"

#include <memory>
#include <optional>

#include "base/functional/bind.h"
#include "base/memory/weak_ptr.h"
#include "brave/browser/scout/scout_helper_client.h"
#include "net/base/net_errors.h"

namespace scout {

namespace {

// The helper answered for a request that was held.
template <template <typename> class T>
void OnHelperAnswer(const brave::ResponseCallback& next_callback,
                    T<brave::BraveRequestInfo> ctx,
                    const ScoutVerdict& verdict) {
  if (!ctx) {
    return;  // The request went away while it waited.
  }
  if (verdict.stop) {
    // The chain delivers a pending error before it runs anything else, so
    // the request is refused here. Marking it with set_blocked_by() was tried
    // in the first trial and the request still went out: the ad-block
    // callback later in the chain writes over that mark.
    ctx->set_pending_error(net::ERR_BLOCKED_BY_CLIENT);
  }
  next_callback.Run();
}

}  // namespace

template <template <typename> class T>
int OnBeforeURLRequest_ScoutTrialWork(
    const brave::ResponseCallback& next_callback,
    T<brave::BraveRequestInfo> ctx) {
  ScoutHelperClient* helper = ScoutHelperClient::Get();
  if (std::optional<ScoutVerdict> known =
          helper->AnswerNow(ctx->request_url())) {
    return known->stop ? net::ERR_BLOCKED_BY_CLIENT : net::OK;
  }
  // Hold the request until the helper answers. The answer always comes
  // later, after this call has returned.
  helper->Ask(ctx->request_url(),
              base::BindOnce(&OnHelperAnswer<T>, next_callback, ctx));
  return net::ERR_IO_PENDING;
}

template int OnBeforeURLRequest_ScoutTrialWork<std::shared_ptr>(
    const brave::ResponseCallback& next_callback,
    std::shared_ptr<brave::BraveRequestInfo> ctx);

template int OnBeforeURLRequest_ScoutTrialWork<base::WeakPtr>(
    const brave::ResponseCallback& next_callback,
    base::WeakPtr<brave::BraveRequestInfo> ctx);

}  // namespace scout
