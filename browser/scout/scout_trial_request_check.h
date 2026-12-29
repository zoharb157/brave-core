// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef BRAVE_BROWSER_SCOUT_SCOUT_TRIAL_REQUEST_CHECK_H_
#define BRAVE_BROWSER_SCOUT_SCOUT_TRIAL_REQUEST_CHECK_H_

#include "brave/browser/net/url_context.h"

namespace scout {

// A trial, not a product. The navigation throttle only sees page loads. Page
// code can also send data without loading a page: a background request, the
// address of a picture, a WebSocket. This callback sees every request a page
// makes. It asks the helper program about the address (see
// scout_helper_client.h), holds the request until the answer comes, and
// refuses the request when the answer is "block" or "ask the owner".
template <template <typename> class T>
int OnBeforeURLRequest_ScoutTrialWork(
    const brave::ResponseCallback& next_callback,
    T<brave::BraveRequestInfo> ctx);

}  // namespace scout

#endif  // BRAVE_BROWSER_SCOUT_SCOUT_TRIAL_REQUEST_CHECK_H_
