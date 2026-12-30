// Copyright (c) 2026 Zaatar Tech. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

#include "brave/browser/scout/scout_known_fakes.h"

#include <string_view>
#include <utility>

#include "base/environment.h"
#include "base/files/file.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/logging.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/values.h"
#include "content/public/browser/browser_thread.h"

namespace scout {

namespace {

constexpr char kFileVariable[] = "SCOUT_FAKES_FILE";
// What only an old copy of a list says doesn't count.
constexpr base::TimeDelta kTooOld = base::Days(7);
constexpr base::TimeDelta kReadAgainEvery = base::Minutes(10);
// The real list was 17 MB on 30 December 2026. This leaves room to grow.
constexpr size_t kMaxFileBytes = 512 * 1024 * 1024;

constexpr char kHostReason[] =
    "This address is on a public list of known fakes.";
constexpr char kPageReason[] = "This page is on a public list of known fakes.";

base::FilePath ReadPath() {
  auto env = base::Environment::Create();
  auto value = env->GetVar(kFileVariable);
  return value ? base::FilePath(*value) : base::FilePath();
}

bool IsWordChar(char c) {
  return base::IsAsciiAlphaNumeric(c) || c == '_';
}

// One spelling for "%6c" and "l", and for "%2f" and "%2F".
std::string Plainly(std::string_view text) {
  std::string out;
  out.reserve(text.size());
  for (size_t i = 0; i < text.size(); ++i) {
    if (text[i] == '%' && i + 2 < text.size() + 0 &&
        base::IsHexDigit(text[i + 1]) && base::IsHexDigit(text[i + 2])) {
      const char letter = static_cast<char>(
          base::HexDigitToInt(text[i + 1]) * 16 +
          base::HexDigitToInt(text[i + 2]));
      const unsigned char code = static_cast<unsigned char>(letter);
      if (code < 0x80 &&
          (IsWordChar(letter) || letter == '.' || letter == '~' ||
           letter == '-')) {
        out.push_back(letter);
      } else {
        out.push_back('%');
        out.push_back(base::ToUpperASCII(text[i + 1]));
        out.push_back(base::ToUpperASCII(text[i + 2]));
      }
      i += 2;
    } else {
      out.push_back(text[i]);
    }
  }
  return out;
}

// Added to a link to follow who clicked it. They don't change the page.
bool IsTracking(std::string_view name) {
  if (name == "fbclid" || name == "gclid" || name == "usp") {
    return true;
  }
  if (!base::StartsWith(name, "utm_") || name.size() == 4) {
    return false;
  }
  for (char c : name.substr(4)) {
    if (!IsWordChar(c)) {
      return false;
    }
  }
  return true;
}

// The name without final dots and without "www." in front.
std::string BareHost(const GURL& url) {
  std::string host(url.host());
  while (!host.empty() && host.back() == '.') {
    host.pop_back();
  }
  if (base::StartsWith(host, "www.")) {
    host.erase(0, 4);
  }
  return host;
}

// The address of one page, without what may differ between two links to it.
// Empty for a site's front page.
std::string PageOf(const GURL& url, const std::string& host) {
  std::string query;
  for (std::string_view part :
       base::SplitStringPiece(Plainly(url.query()), "&", base::KEEP_WHITESPACE,
                              base::SPLIT_WANT_NONEMPTY)) {
    if (IsTracking(part.substr(0, part.find('=')))) {
      continue;
    }
    if (!query.empty()) {
      query.push_back('&');
    }
    query.append(part);
  }
  std::string path;
  for (char c : Plainly(url.path())) {
    if (c == '/' && !path.empty() && path.back() == '/') {
      continue;
    }
    path.push_back(c);
  }
  if (!path.empty() && path.back() == '/') {
    path.pop_back();
  }
  if (path.empty() && query.empty()) {
    return std::string();
  }
  return host + path + (query.empty() ? "" : "?" + query);
}

void ReadMap(const base::DictValue* from,
             std::unordered_map<std::string, std::string>* to) {
  if (!from) {
    return;
  }
  to->reserve(from->size());
  for (const auto [key, value] : *from) {
    if (value.is_string()) {
      to->emplace(key, value.GetString());
    }
  }
}

// Says in the log why a file gave no list. Without a list of its own the
// browser stops no known fake by itself, and nothing else shows that, so this
// line is the only sign (asked for in review). A product needs something the
// owner can see.
std::unique_ptr<ScoutKnownFakes::List> NoList(const base::FilePath& path,
                                              const char* why) {
  LOG(ERROR) << "Scout known fakes: NO LIST from " << path.value() << ": "
             << why
             << ". If no earlier read worked, the browser has no list of its "
                "own.";
  return nullptr;
}

// Runs on a worker thread. Null when the file can't be used, or hasn't
// changed since `last_changed`.
std::unique_ptr<ScoutKnownFakes::List> ReadList(const base::FilePath& path,
                                                base::Time last_changed) {
  base::File::Info info;
  if (!base::GetFileInfo(path, &info)) {
    return NoList(path, "there is no such file");
  }
  if (!last_changed.is_null() && info.last_modified == last_changed) {
    return nullptr;
  }
  std::string text;
  if (!base::ReadFileToStringWithMaxSize(path, &text, kMaxFileBytes)) {
    return NoList(path, "the file can't be read, or is too big");
  }
  std::optional<base::DictValue> dict =
      base::JSONReader::ReadDict(text, base::JSON_PARSE_RFC);
  if (!dict || dict->FindInt("format") != 0) {
    return NoList(path, "it isn't JSON in format 0");
  }
  const base::DictValue* sources = dict->FindDict("sources");
  const base::DictValue* hosts = dict->FindDict("hosts");
  const base::DictValue* pages = dict->FindDict("pages");
  if (!sources || !hosts || !pages) {
    return NoList(path, "sources, hosts or pages are missing");
  }
  auto list = std::make_unique<ScoutKnownFakes::List>();
  list->file_changed = info.last_modified;
  for (const auto [letter, about] : *sources) {
    const std::string* read_at =
        about.is_dict() ? about.GetDict().FindString("read_at") : nullptr;
    base::Time when;
    // A source with no time, or one we can't read, never counts.
    if (read_at && base::Time::FromUTCString(read_at->c_str(), &when)) {
      list->sources.emplace_back(letter, when);
    }
  }
  // A list is kept even when every source is too old today: it says nothing
  // then, and the log says so once per read.
  bool any_fresh = false;
  for (const auto& [letter, when] : list->sources) {
    any_fresh = any_fresh || base::Time::Now() - when < kTooOld;
  }
  if (!any_fresh) {
    LOG(ERROR) << "Scout known fakes: every list in " << path.value()
               << " was read more than seven days ago, or has no time. The "
                  "browser's own copy says nothing until a newer file comes.";
  }
  ReadMap(hosts, &list->hosts);
  ReadMap(pages, &list->pages);
  return list;
}

bool Listed(const std::unordered_map<std::string, std::string>& map,
            const std::string& key,
            const std::vector<std::string_view>& fresh) {
  auto it = map.find(key);
  if (it == map.end()) {
    return false;
  }
  for (std::string_view letter : fresh) {
    if (it->second.find(letter) != std::string::npos) {
      return true;
    }
  }
  return false;
}

}  // namespace

ScoutKnownFakes::List::List() = default;
ScoutKnownFakes::List::~List() = default;

// static
ScoutKnownFakes* ScoutKnownFakes::Get() {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  static base::NoDestructor<ScoutKnownFakes> instance;
  return instance.get();
}

ScoutKnownFakes::ScoutKnownFakes() : path_(ReadPath()) {
  if (path_.empty()) {
    ready_ = true;
    return;
  }
  Read();
  timer_.Start(FROM_HERE, kReadAgainEvery,
               base::BindRepeating(&ScoutKnownFakes::Read,
                                   weak_factory_.GetWeakPtr()));
}

ScoutKnownFakes::~ScoutKnownFakes() = default;

void ScoutKnownFakes::Read() {
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(&ReadList, path_,
                     list_ ? list_->file_changed : base::Time()),
      base::BindOnce(&ScoutKnownFakes::OnRead, weak_factory_.GetWeakPtr()));
}

void ScoutKnownFakes::OnRead(std::unique_ptr<List> list) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  // Null means unchanged or unusable: the last good copy stays.
  if (list) {
    LOG(WARNING) << "Scout known fakes: read " << list->hosts.size()
                 << " hosts and " << list->pages.size() << " pages from "
                 << list->sources.size() << " lists";
    list_ = std::move(list);
  }
  // The first read is over, usable or not. Nothing waits for a later one.
  // The list is in place before the waiting callers look at it.
  if (!ready_) {
    ready_ = true;
    for (auto& done : std::exchange(waiting_, {})) {
      std::move(done).Run();
    }
  }
}

void ScoutKnownFakes::WhenReady(base::OnceClosure done) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (ready_) {
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE,
                                                             std::move(done));
    return;
  }
  waiting_.push_back(std::move(done));
}

std::optional<std::string> ScoutKnownFakes::ReasonIfFake(
    const GURL& url) const {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!list_) {
    return std::nullopt;
  }
  // Each source by when it was read, not by when the file was made.
  const base::Time now = base::Time::Now();
  std::vector<std::string_view> fresh;
  for (const auto& [letter, read_at] : list_->sources) {
    if (now - read_at < kTooOld) {
      fresh.push_back(letter);
    }
  }
  if (fresh.empty()) {
    return std::nullopt;  // Too old to say anything.
  }
  const std::string host = BareHost(url);
  if (host.empty()) {
    return std::nullopt;
  }
  if (Listed(list_->hosts, host, fresh)) {
    return kHostReason;
  }
  const std::string page = PageOf(url, host);
  if (page.empty()) {
    return std::nullopt;
  }
  // A page listed without a query stays a fake when something is added to its
  // link: scams often add the victim's email address there.
  if (Listed(list_->pages, page, fresh) ||
      Listed(list_->pages, page.substr(0, page.find('?')), fresh)) {
    return kPageReason;
  }
  return std::nullopt;
}

}  // namespace scout
