// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef BRAVE_BROWSER_SCOUT_SCOUT_KNOWN_FAKES_H_
#define BRAVE_BROWSER_SCOUT_SCOUT_KNOWN_FAKES_H_

#include <memory>
#include <optional>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include "base/files/file_path.h"
#include "base/functional/callback.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "url/gurl.h"

namespace scout {

// A trial, not a product (phish-guard PHI-36). The browser's own copy of the
// known fakes. It is looked at before the helper program is asked, so a fake
// we already know is stopped whatever the helper says, and when there is no
// helper at all.
//
// The file is the one phish-guard's service/collect-fakes.mjs makes
// ("fakes.json", format 0):
//
//   { "format": 0,
//     "sources": { "<letter>": { "read_at": "<time>" } },
//     "hosts":   { "<host>": "<letters of the lists that name it>" },
//     "pages":   { "<host/path?query>": "<letters>" } }
//
// The rules are those of knownFakes() in phish-guard's
// service/known-fakes.mjs, written again here:
// - A source read more than seven days ago doesn't count.
// - A listed host is a fake, with or without "www." and a final dot.
// - A listed page is a fake, also when something is added to its link.
//
// The path of the file comes from the environment variable SCOUT_FAKES_FILE,
// read once. Without it this class answers nothing. The file is read off the
// UI thread at start-up, and again every ten minutes when it has changed.
// The first read of a list the size of the real one took about 40 seconds in
// a development build. Until it is done nothing is known, so the callers
// hold every page and request until then: see ready() and WhenReady().
//
// Lives on the UI thread.
class ScoutKnownFakes {
 public:
  // What was read from the file. Made on a worker thread, then only read.
  struct List {
    List();
    ~List();
    std::vector<std::pair<std::string, base::Time>> sources;
    std::unordered_map<std::string, std::string> hosts;
    std::unordered_map<std::string, std::string> pages;
    base::Time file_changed;
  };

  static ScoutKnownFakes* Get();

  ScoutKnownFakes(const ScoutKnownFakes&) = delete;
  ScoutKnownFakes& operator=(const ScoutKnownFakes&) = delete;

  // The one sentence to show when this address is a known fake. Nullopt when
  // it isn't listed, and also when nothing can be said: no file, not read
  // yet, or every source too old.
  std::optional<std::string> ReasonIfFake(const GURL& url) const;

  // False while a file was named and its first read isn't over. True when no
  // file was named, and after the first read, whether it could be used or not.
  bool ready() const { return ready_; }

  // Runs `done` once ready() is true. Always later, never inside this call.
  void WhenReady(base::OnceClosure done);

 private:
  friend class base::NoDestructor<ScoutKnownFakes>;

  ScoutKnownFakes();
  ~ScoutKnownFakes();

  void Read();
  void OnRead(std::unique_ptr<List> list);

  const base::FilePath path_;
  std::unique_ptr<List> list_;
  bool ready_ = false;
  std::vector<base::OnceClosure> waiting_;
  base::RepeatingTimer timer_;
  base::WeakPtrFactory<ScoutKnownFakes> weak_factory_{this};
};

}  // namespace scout

#endif  // BRAVE_BROWSER_SCOUT_SCOUT_KNOWN_FAKES_H_
