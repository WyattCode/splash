#pragma once

// A JSON reader for the files a model's root holds, on Linux, where no
// Foundation is (the Mac's sources read them with NSJSONSerialization).

#include <charconv>
#include <cstddef>
#include <map>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

namespace splash::model::json {

class Value;
using Array = std::vector<Value>;
using Object = std::map<std::string, Value, std::less<>>;

class Value final {
public:
  Value() = default; // null
  template <class T> explicit Value(T value) : data_(std::move(value)) {}

  [[nodiscard]] bool null() const noexcept { return std::holds_alternative<std::monostate>(data_); }
  template <class T> [[nodiscard]] const T *as() const noexcept { return std::get_if<T>(&data_); }

private:
  std::variant<std::monostate, bool, double, std::string, std::shared_ptr<Array>, std::shared_ptr<Object>> data_;
};

[[nodiscard]] inline const Object *object(const Value &value) noexcept {
  const auto *held = value.as<std::shared_ptr<Object>>();
  return held ? held->get() : nullptr;
}
[[nodiscard]] inline const Array *array(const Value &value) noexcept {
  const auto *held = value.as<std::shared_ptr<Array>>();
  return held ? held->get() : nullptr;
}

// The member `key` of `of`, null where there is none.
[[nodiscard]] inline const Value &member(const Object &of, std::string_view key) noexcept {
  static const Value absent;
  const auto found = of.find(key);
  return found == of.end() ? absent : found->second;
}

namespace detail {

class Parser final {
public:
  explicit Parser(std::string_view text) : text_(text) {}

  Value document() {
    Value result = value(0);
    space();
    if (at_ != text_.size()) fail("trailing bytes");
    return result;
  }

private:
  static constexpr int kMaximumDepth = 64;

  [[noreturn]] void fail(const char *why) const {
    throw std::invalid_argument("invalid JSON at byte " + std::to_string(at_) + ": " + why);
  }
  void space() noexcept {
    while (at_ < text_.size() && (text_[at_] == ' ' || text_[at_] == '\t' || text_[at_] == '\n' || text_[at_] == '\r'))
      ++at_;
  }
  bool eat(char expected) noexcept {
    space();
    if (at_ >= text_.size() || text_[at_] != expected) return false;
    ++at_;
    return true;
  }
  void expect(char expected) {
    if (!eat(expected)) fail("unexpected byte");
  }

  Value value(int depth) {
    if (depth > kMaximumDepth) fail("too deeply nested");
    space();
    if (at_ >= text_.size()) fail("unexpected end");
    const char first = text_[at_];
    if (first == '{') {
      ++at_;
      auto members = std::make_shared<Object>();
      if (eat('}')) return Value(std::move(members));
      do {
        space();
        std::string key = string();
        expect(':');
        if (!members->emplace(std::move(key), value(depth + 1)).second) fail("repeated key");
      } while (eat(','));
      expect('}');
      return Value(std::move(members));
    }
    if (first == '[') {
      ++at_;
      auto elements = std::make_shared<Array>();
      if (eat(']')) return Value(std::move(elements));
      do elements->push_back(value(depth + 1));
      while (eat(','));
      expect(']');
      return Value(std::move(elements));
    }
    if (first == '"') return Value(string());
    for (const auto &[word, result] : {std::pair<std::string_view, int>{"true", 1}, {"false", 0}, {"null", -1}})
      if (text_.substr(at_).starts_with(word)) {
        at_ += word.size();
        return result < 0 ? Value() : Value(result == 1);
      }
    double number = 0;
    const auto [end, error] = std::from_chars(text_.data() + at_, text_.data() + text_.size(), number);
    if (error != std::errc()) fail("not a value");
    at_ = static_cast<size_t>(end - text_.data());
    return Value(number);
  }

  uint32_t hex4() {
    if (text_.size() - at_ < 4) fail("short escape");
    uint32_t code = 0;
    const auto [end, error] = std::from_chars(text_.data() + at_, text_.data() + at_ + 4, code, 16);
    if (error != std::errc() || end != text_.data() + at_ + 4) fail("bad escape");
    at_ += 4;
    return code;
  }

  std::string string() {
    if (at_ >= text_.size() || text_[at_] != '"') fail("expected a string");
    ++at_;
    std::string result;
    for (;;) {
      if (at_ >= text_.size()) fail("unterminated string");
      const char next = text_[at_++];
      if (next == '"') return result;
      if (static_cast<unsigned char>(next) < 0x20) fail("control byte in a string");
      if (next != '\\') {
        result += next;
        continue;
      }
      if (at_ >= text_.size()) fail("unterminated escape");
      switch (const char escape = text_[at_++]) {
      case '"': case '\\': case '/': result += escape; break;
      case 'b': result += '\b'; break;
      case 'f': result += '\f'; break;
      case 'n': result += '\n'; break;
      case 'r': result += '\r'; break;
      case 't': result += '\t'; break;
      case 'u': {
        uint32_t code = hex4();
        if (code >= 0xD800 && code < 0xDC00 && text_.substr(at_).starts_with("\\u")) {
          at_ += 2;
          code = 0x10000 + ((code - 0xD800) << 10) + (hex4() - 0xDC00);
        }
        if (code < 0x80) {
          result += static_cast<char>(code);
        } else if (code < 0x800) {
          result += static_cast<char>(0xC0 | code >> 6);
          result += static_cast<char>(0x80 | (code & 0x3F));
        } else if (code < 0x10000) {
          result += static_cast<char>(0xE0 | code >> 12);
          result += static_cast<char>(0x80 | (code >> 6 & 0x3F));
          result += static_cast<char>(0x80 | (code & 0x3F));
        } else {
          result += static_cast<char>(0xF0 | code >> 18);
          result += static_cast<char>(0x80 | (code >> 12 & 0x3F));
          result += static_cast<char>(0x80 | (code >> 6 & 0x3F));
          result += static_cast<char>(0x80 | (code & 0x3F));
        }
        break;
      }
      default: fail("unknown escape");
      }
    }
  }

  std::string_view text_;
  size_t at_ = 0;
};

} // namespace detail

[[nodiscard]] inline Value parse(std::string_view text) { return detail::Parser(text).document(); }

} // namespace splash::model::json
