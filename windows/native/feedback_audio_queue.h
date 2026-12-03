#ifndef NIRAN_FEEDBACK_AUDIO_QUEUE_H_
#define NIRAN_FEEDBACK_AUDIO_QUEUE_H_

#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <system_error>
#include <thread>
#include <utility>
#include <vector>

namespace niran {

class FeedbackAudioQueue {
 public:
  using Wave = std::vector<uint8_t>;
  using Playback = void (*)(const Wave&);

  explicit FeedbackAudioQueue(Playback playback) : playback_(playback) {}
  FeedbackAudioQueue(const FeedbackAudioQueue&) = delete;
  FeedbackAudioQueue& operator=(const FeedbackAudioQueue&) = delete;
  ~FeedbackAudioQueue() { Close(); }

  bool Enqueue(const Wave& wave) {
    auto state = state_;
    std::unique_lock lock(state->mutex);
    if (state->closed) return false;
    if (!state->started) {
      try {
        // The worker owns its state and PCM even after the window closes.
        std::thread([state, playback = playback_] {
          Work(state, playback);
        }).detach();
        state->started = true;
      } catch (const std::system_error&) {
        return false;
      }
    }
    state->pending = wave;
    lock.unlock();
    state->changed.notify_one();
    return true;
  }

  void Close() {
    {
      std::lock_guard lock(state_->mutex);
      state_->closed = true;
      state_->pending.clear();
    }
    state_->changed.notify_one();
  }

 private:
  struct State {
    std::mutex mutex;
    std::condition_variable changed;
    bool started = false;
    bool closed = false;
    Wave pending;
  };

  static void Work(const std::shared_ptr<State>& state, Playback playback) {
    for (;;) {
      Wave wave;
      {
        std::unique_lock lock(state->mutex);
        state->changed.wait(lock, [&] {
          return state->closed || !state->pending.empty();
        });
        if (state->closed) return;
        wave.swap(state->pending);
      }
      // Neither calls into Windows audio nor playback hold the queue lock.
      playback(wave);
    }
  }

  const Playback playback_;
  const std::shared_ptr<State> state_ = std::make_shared<State>();
};

}  // namespace niran
#endif  // NIRAN_FEEDBACK_AUDIO_QUEUE_H_
