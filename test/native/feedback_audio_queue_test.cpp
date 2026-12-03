#include "../../windows/native/feedback_audio_queue.h"

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <future>

namespace {
using namespace std::chrono_literals;
std::mutex lock;
std::condition_variable changed;
bool release_first = false;
std::vector<int> played;

void BlockingPlayback(const niran::FeedbackAudioQueue::Wave& wave) {
  std::unique_lock guard(lock);
  played.push_back(wave.at(0));
  changed.notify_all();
  if (wave.at(0) == 1) {
    changed.wait(guard, [] { return release_first; });
  }
}
}  // namespace

int main() {
  niran::FeedbackAudioQueue audio(BlockingPlayback);
  if (!audio.Enqueue({1})) return 1;
  {
    std::unique_lock guard(lock);
    if (!changed.wait_for(guard, 2s, [] { return played.size() == 1; })) return 2;
  }
  auto posted = std::async(std::launch::async, [&] {
    return audio.Enqueue({2}) && audio.Enqueue({3});
  });
  const bool prompt = posted.wait_for(400ms) == std::future_status::ready;
  {
    std::lock_guard guard(lock);
    release_first = true;
  }
  changed.notify_all();
  if (!prompt || !posted.get()) return 3;
  {
    std::unique_lock guard(lock);
    if (!changed.wait_for(guard, 2s, [] { return played.size() >= 2; })) return 4;
    if (played != std::vector<int>{1, 3}) return 5;
  }
  audio.Close();
  if (audio.Enqueue({4})) return 6;
  std::puts("Blocked audio leaves the caller responsive and coalesces cues");
  return 0;
}
