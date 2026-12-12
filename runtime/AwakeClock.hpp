#pragma once

#include <time.h>

#include <chrono>

namespace splash {

// The clock the runtime measures every duration, timeout and keep-alive on:
// the time the Mac has been awake. The standard library's steady clock reads
// CLOCK_MONOTONIC_RAW, which keeps counting while the Mac sleeps, so a limit
// measured on it runs out the moment the Mac wakes from a longer sleep, and a
// command in flight across the sleep reads as long as the sleep. The server's
// time.monotonic() reads this same clock, so both sides count alike.
// Wall-clock instants, such as the wire's Unix deadline and a file's age,
// stay on system_clock.
struct AwakeClock final {
  using duration = std::chrono::nanoseconds;
  using rep = duration::rep;
  using period = duration::period;
  using time_point = std::chrono::time_point<AwakeClock>;
  static constexpr bool is_steady = true;

  [[nodiscard]] static time_point now() noexcept {
#ifdef __APPLE__
    return time_point(
        duration(static_cast<rep>(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))));
#else
    // Linux's CLOCK_MONOTONIC stops while the machine is suspended.
    timespec at{};
    clock_gettime(CLOCK_MONOTONIC, &at);
    return time_point(std::chrono::seconds(at.tv_sec) +
                      std::chrono::nanoseconds(at.tv_nsec));
#endif
  }
};

[[nodiscard]] inline double millisecondsSince(AwakeClock::time_point start) noexcept {
  return std::chrono::duration<double, std::milli>(AwakeClock::now() - start).count();
}

// The awake clock in milliseconds: the native loop's clock
// (NativeLoopConfig::monotonicMilliseconds) and the SSD cache's write
// budget's (model::DiskBudget).
[[nodiscard]] inline double awakeMilliseconds() noexcept {
  return std::chrono::duration<double, std::milli>(AwakeClock::now().time_since_epoch())
      .count();
}

} // namespace splash
