// The Neural Engine's interface on a host that has none (Linux): a split onto
// it is refused, and every call that would reach it throws.

#include "ane/Handoff.hpp"
#include "ane/Program.hpp"

#include <stdexcept>

namespace splash::ane {
namespace {

[[noreturn]] void absent() { throw std::runtime_error("this host has no Apple Neural Engine"); }

} // namespace

Surface Surface::create(metal::MetalBackend &, uint32_t, uint32_t, Element) { absent(); }
uint32_t Surface::rowBytes(uint32_t, Element) noexcept { return 0; }
uint64_t Surface::bytes(uint32_t, uint32_t, Element) noexcept { return 0; }
const char *Surface::milType(Element) noexcept { return ""; }
std::string Surface::strides(uint32_t) const { absent(); }
std::string Surface::bufferType(uint32_t, uint32_t) const { absent(); }
std::vector<uint8_t> constantBlob(std::span<const _Float16>) { absent(); }
std::filesystem::path cacheDirectory() { return {}; }
std::optional<std::string> unavailable() { return "this host has no Apple Neural Engine"; }

struct Program::Impl {};
Program::Program(std::string_view, std::span<const uint8_t>, Limits, const std::filesystem::path &) { absent(); }
Program::~Program() = default;
uint32_t Program::procedure(std::string_view) const { absent(); }
const std::vector<std::string> &Program::inputs(uint32_t) const { absent(); }
Program::Binding Program::bind(uint32_t, std::span<const Surface>, const Surface &) const { absent(); }
void Program::enqueue(const Binding &, const metal::SharedEvent &, uint64_t, uint64_t,
                      std::function<void(bool)>) {
  absent();
}
void Program::unload(Limits) { absent(); }
void Program::load(Limits) { absent(); }

std::optional<std::string> recall(std::string_view) noexcept { return std::nullopt; }
bool remember(std::string_view, std::string_view) noexcept { return false; }
void forget(std::string_view) noexcept {}

struct Handoff::State {};
Handoff::Handoff(metal::MetalBackend &, AwakeClock::duration) { absent(); }
Handoff::~Handoff() = default;
const metal::SharedEvent &Handoff::event() const noexcept {
  static const metal::SharedEvent none;
  return none;
}
uint64_t Handoff::next() { absent(); }
void Handoff::queue(uint64_t, uint64_t, const Start &) { absent(); }
std::optional<Handoff::Ran> Handoff::finish() { absent(); }
void Handoff::cancel(std::string) {}
void Handoff::retire(std::string) {}
bool Handoff::retired() const { return true; }
bool Handoff::idle() const { return true; }
std::string Handoff::reason() const { return "this host has no Apple Neural Engine"; }

} // namespace splash::ane
