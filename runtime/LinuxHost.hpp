#pragma once

// What the runtime asks a Linux host, where it asks Mach and sysctl on a Mac:
// the host's memory (/proc/meminfo), the time tasks stall for it
// (/proc/pressure/memory), the process's own memory (/proc/self/status), the
// volume a file lives on and the pages a file's reads leave in the page cache.
// The /proc reads allocate nothing: the memory governor asks under claims.

#include <fcntl.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <charconv>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <system_error>

namespace splash::host {

// The whole of a small /proc file into `text`; empty when it cannot be read.
template <size_t Size>
[[nodiscard]] std::string_view readProc(const char *path, char (&text)[Size]) noexcept {
  const int file = ::open(path, O_RDONLY | O_CLOEXEC);
  if (file < 0) return {};
  size_t used = 0;
  while (used < Size) {
    const ssize_t count = ::read(file, text + used, Size - used);
    if (count < 0 && errno == EINTR) continue;
    if (count <= 0) break;
    used += static_cast<size_t>(count);
  }
  ::close(file);
  return {text, used};
}

// The number after `name` on the line of `text` that starts with `line`.
template <typename Number>
[[nodiscard]] std::optional<Number> field(std::string_view text, std::string_view line,
                                          std::string_view name = {}) noexcept {
  for (size_t at = 0; at < text.size();) {
    const size_t end = std::min(text.find('\n', at), text.size());
    std::string_view row = text.substr(at, end - at);
    at = end + 1;
    if (!row.starts_with(line)) continue;
    row.remove_prefix(line.size());
    if (const size_t found = row.find(name); found != std::string_view::npos)
      row.remove_prefix(found + name.size());
    else
      return std::nullopt;
    row.remove_prefix(std::min(row.find_first_not_of(" \t"), row.size()));
    Number value{};
    if (std::from_chars(row.data(), row.data() + row.size(), value).ec != std::errc{})
      return std::nullopt;
    return value;
  }
  return std::nullopt;
}

// The host's memory, in bytes.
struct Memory final {
  // MemAvailable: the kernel's estimate of what can be handed out without
  // swapping.
  uint64_t available = 0;
  // The file-backed pages on the active and inactive lists.
  uint64_t fileBacked = 0;
  // The inactive pages, anonymous and file-backed.
  uint64_t inactive = 0;
};
[[nodiscard]] inline std::optional<Memory> memory() noexcept {
  char buffer[8192];
  const std::string_view text = readProc("/proc/meminfo", buffer);
  const auto available = field<uint64_t>(text, "MemAvailable:");
  const auto active = field<uint64_t>(text, "Active(file):");
  const auto inactiveFile = field<uint64_t>(text, "Inactive(file):");
  const auto inactive = field<uint64_t>(text, "Inactive:");
  if (!available || !active || !inactiveFile || !inactive) return std::nullopt;
  return Memory{*available * 1024, (*active + *inactiveFile) * 1024, *inactive * 1024};
}

// The memory this process holds: its anonymous and shared resident pages and
// what of it is swapped out. Clean file pages are not counted, as a Mac's
// physical footprint does not count them.
[[nodiscard]] inline std::optional<uint64_t> processBytes() noexcept {
  char buffer[8192];
  const std::string_view text = readProc("/proc/self/status", buffer);
  const auto anonymous = field<uint64_t>(text, "RssAnon:");
  const auto shared = field<uint64_t>(text, "RssShmem:");
  const auto swapped = field<uint64_t>(text, "VmSwap:");
  if (!anonymous || !shared || !swapped) return std::nullopt;
  return (*anonymous + *shared + *swapped) * 1024;
}

// Pressure stall information: the percent of the last 10 s in which some
// task, and in which every task, waited for memory.
struct Stall final {
  double some = 0;
  double full = 0;
};
// A stall share at which memory pressure is no longer normal.
inline constexpr double kStallPercent = 10;
[[nodiscard]] inline std::optional<Stall> memoryStall() noexcept {
  char buffer[512];
  const std::string_view text = readProc("/proc/pressure/memory", buffer);
  const auto some = field<double>(text, "some ", "avg10=");
  const auto full = field<double>(text, "full ", "avg10=");
  if (!some || !full) return std::nullopt;
  return Stall{*some, *full};
}

// The volume a file lives on.
struct Volume final {
  std::string mountPoint;
  uint64_t availableBytes = 0;
  uint64_t sizeBytes = 0;
  // Not a network, shared or user-space file system (9p is how WSL reaches
  // the Windows drives).
  bool local = false;
};
// The volume of `directory`, open at `descriptor`.
[[nodiscard]] inline std::optional<Volume> volumeOf(int descriptor,
                                                    const std::filesystem::path &directory) {
  struct statfs status {};
  struct stat here {};
  if (::fstatfs(descriptor, &status) || ::fstat(descriptor, &here)) return std::nullopt;
  std::error_code failed;
  std::filesystem::path mount = std::filesystem::canonical(directory, failed);
  if (failed) return std::nullopt;
  for (struct stat above {}; mount.has_relative_path(); mount = mount.parent_path())
    if (::stat(mount.parent_path().c_str(), &above) || above.st_dev != here.st_dev) break;
  bool local = true;
  for (const uint32_t remote : {0x6969u /* NFS */, 0x517Bu /* SMB */, 0xFF534D42u /* CIFS */,
                                0xFE534D42u /* SMB2 */, 0x01021997u /* 9p */,
                                0x00C36400u /* Ceph */, 0x5346414Fu /* AFS */,
                                0x65735546u /* FUSE */})
    local = local && static_cast<uint32_t>(status.f_type) != remote;
  const auto block = static_cast<uint64_t>(status.f_frsize ? status.f_frsize : status.f_bsize);
  return Volume{mount.string(), uint64_t{status.f_bavail} * block,
                uint64_t{status.f_blocks} * block, local};
}

// Drops from the page cache the pages bytes [offset, offset + bytes) of the
// file open at `descriptor` lie in: a partial page is taken whole. Best
// effort, as the advice is.
inline void dropCachedPages(int descriptor, uint64_t offset, uint64_t bytes) noexcept {
  if (!bytes) return;
  const auto page = static_cast<uint64_t>(::getpagesize());
  const uint64_t first = offset / page * page;
  const uint64_t end = (offset + bytes + page - 1) / page * page;
  static_cast<void>(::posix_fadvise(descriptor, static_cast<off_t>(first),
                                    static_cast<off_t>(end - first), POSIX_FADV_DONTNEED));
}

} // namespace splash::host
