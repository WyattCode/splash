// ModelDescriptor.mm for Linux, for the CUDA spike's one model: a Qwen3.8-27B
// GGUF target with its DFlash2 draft, text only. The rules that need no file
// are the Mac's, copied; a model root is read with model/Json.hpp and checked
// only as far as that model needs.

#include "ModelDescriptor.hpp"

#include "WeightStore.hpp"
#include "metal/abi/ExecutionGeometry.h"
#include "model/Json.hpp"

#include <cmath>
#include <fstream>
#include <iterator>
#include <optional>
#include <stdexcept>
#include <string>
#include <system_error>
#include <vector>

namespace splash::model {
namespace {

constexpr uint64_t kMaximumJsonBytes = 1 << 20;
constexpr std::string_view kFamily = "Qwen3.8-27B";

json::Value readJson(const std::filesystem::path &path, std::string *digest = nullptr) {
  std::error_code unreadable;
  const uint64_t size = std::filesystem::file_size(path, unreadable);
  if (unreadable || size > kMaximumJsonBytes) throw std::invalid_argument("cannot read " + path.string());
  std::ifstream file(path, std::ios::binary);
  const std::string text((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
  if (!file || text.size() != size) throw std::invalid_argument("cannot read " + path.string());
  if (digest) *digest = weightDigest(text);
  return json::parse(text);
}

const json::Object &requireObject(const json::Value &value, const std::string &what) {
  const json::Object *held = json::object(value);
  if (!held) throw std::invalid_argument(what + " is not an object");
  return *held;
}

std::string requireString(const json::Object &object, const char *key) {
  const std::string *held = json::member(object, key).as<std::string>();
  if (!held) throw std::invalid_argument(std::string(key) + " is not a string");
  return *held;
}

double requireNumber(const json::Value &value, const std::string &what) {
  const double *held = value.as<double>();
  if (!held) throw std::invalid_argument(what + " is not a number");
  return *held;
}

uint32_t requireWhole(const json::Value &value, const std::string &what) {
  const double number = requireNumber(value, what);
  if (number < 0 || number > 4294967295.0 || std::floor(number) != number)
    throw std::invalid_argument(what + " is not a whole number");
  return static_cast<uint32_t>(number);
}

uint32_t whole(const json::Object &object, const char *key) { return requireWhole(json::member(object, key), key); }

void requireSize(const json::Object &object, const char *key, uint64_t expected) {
  if (whole(object, key) != expected)
    throw std::invalid_argument(std::string(key) + " is not " + std::string(kFamily) + "'s " +
                                std::to_string(expected));
}

DFlashDraftLayout readDraftLayout(const json::Object &draft, const QwenTargetDimensions &target) {
  requireSize(draft, "hidden_size", target.hiddenSize);
  requireSize(draft, "vocab_size", target.vocabularySize);
  const json::Object &rope = requireObject(json::member(draft, "rope_parameters"), "draft rope_parameters");
  const json::Object &flash = requireObject(json::member(draft, "dflash_config"), "draft dflash_config");
  requireSize(flash, "mask_token_id", target.maskToken);
  const json::Array *ids = json::array(json::member(flash, "target_layer_ids"));
  if (!ids) throw std::invalid_argument("draft target_layer_ids is not an array");
  std::vector<uint32_t> targetLayers;
  for (const json::Value &value : *ids) targetLayers.push_back(requireWhole(value, "target_layer_ids"));
  const bool *causal = json::member(draft, "is_causal").as<bool>();
  if (!causal) throw std::invalid_argument("draft is_causal is not a boolean");
  return draftLayout(target.hiddenSize, target.vocabularySize, whole(draft, "num_hidden_layers"),
                     whole(draft, "intermediate_size"),
                     static_cast<float>(requireNumber(json::member(rope, "rope_theta"), "rope_theta")),
                     targetLayers,
                     DraftAttentionHeads{.query = whole(draft, "num_attention_heads"),
                                         .kv = whole(draft, "num_key_value_heads"),
                                         .causal = *causal});
}

std::optional<SparseKvShape> sparseKvShape(const QwenHybridLayout &layout) {
  if (layout.kvLayout().reads != kv::Reads::SelectedBlocks) return std::nullopt;
  return SparseKvShape{.blockTokens = layout.indexerBlockTokens,
                       .selectedBlocks = layout.indexerTopBlocks,
                       .verifyRows = ExecutionLimits::targetVerifyRows,
                       .denseHistoryTokens = layout.indexerTokens()};
}

} // namespace

ModelDescriptor makeModelDescriptor(std::string name, TargetLayout target, DFlashDraftLayout draft,
                                    ops::VisionLayout vision, TargetSource targetSource,
                                    VisionSource visionSource) {
  ModelDescriptor result;
  result.name = std::move(name);
  result.target = target;
  result.draft = draft;
  result.vision = vision;
  result.targetSource = targetSource;
  result.visionSource = visionSource;
  std::visit(
      [&](const auto &layout) {
        result.capabilities = {layout.vocabularySize,
                               layout.nativeContextTokens, sparseKvShape(layout), vision.patchSize};
        result.targetKvLayout = layout.kvLayout();
        result.stateLayout = {layout.gdnStateLayout(), draft.stateLayout()};
      },
      target);
  return result;
}

bool ModelDescriptor::valid() const noexcept {
  const auto *qwen4 = std::get_if<Qwen4ExpLayout>(&target);
  if (loopAdapter.has_value() != (qwen4 && qwen4->looped())) return false;
  if (name.empty() || targetSource == TargetSource{} || visionSource == VisionSource{} ||
      !capabilities.vocabularySize ||
      !capabilities.maximumContextTokens ||
      !targetKvLayout.valid() || !stateLayout.valid() ||
      stateLayout.draft != draft.stateLayout() ||
      vision.outputHiddenSize != draft.hiddenSize) {
    return false;
  }
  return std::visit(
      [&](const auto &layout) {
        return layout.vocabularySize == capabilities.vocabularySize &&
               layout.servedContextTokens(ropeScaling) ==
                   capabilities.maximumContextTokens &&
               (!ropeScaling.yarn() ||
                (ropeScaling.originalContextTokens == layout.nativeContextTokens &&
                 capabilities.maximumContextTokens <= layout.yarnContextTokens)) &&
               capabilities.sparseKv == sparseKvShape(layout) &&
               (!capabilities.sparseKv || capabilities.sparseKv->blockTokens == SPLASH_ATTENTION_BLOCK_TOKENS) &&
               vision.tower == layout.visionTower && vision.outputHiddenSize == layout.hiddenSize &&
               capabilities.imagePatchPixels == vision.patchSize &&
               layout.hiddenSize == draft.hiddenSize &&
               draft.targetLayerCount && draft.targetLayerCount <= ExecutionLimits::maximumDraftTargetLayers &&
               draft.targetLayers[draft.targetLayerCount - 1] < layout.draftReadableLayers() &&
               (!layout.draftChoosesMaskToken() ||
                (layout.maskToken >= layout.firstDraftMaskToken && layout.maskToken <= layout.lastDraftMaskToken)) &&
               layout.kvLayout() == targetKvLayout &&
               layout.gdnStateLayout() == stateLayout.target;
      },
      target);
}

ModelDescriptor servedFor(ModelDescriptor model, uint32_t contextTokens) {
  if (model.ropeScaling.yarn())
    throw std::invalid_argument("the target's RoPE is already scaled");
  std::visit(
      [&](const auto &layout) {
        if (contextTokens <= layout.nativeContextTokens)
          return;
        if (contextTokens > layout.yarnContextTokens)
          throw std::invalid_argument(
              std::string(layout.family) + " serves at most " +
              std::to_string(layout.maximumContextTokens()) + " tokens of context");
        model.ropeScaling = {.factor = static_cast<double>(contextTokens) / layout.nativeContextTokens,
                             .originalContextTokens = layout.nativeContextTokens};
        model.capabilities.maximumContextTokens = layout.servedContextTokens(model.ropeScaling);
      },
      model.target);
  return model;
}

ModelDescriptor withLoopAdapter(ModelDescriptor, const std::filesystem::path &) {
  throw std::invalid_argument("loop adapters are not loaded on Linux");
}

std::optional<std::string> kvFormatRefusal(const ModelDescriptor &model, kv::Format format) {
  if (model.kvFormats() & kv::formatBit(format)) return std::nullopt;
  return "--kv-format " + std::string(kv::formatName(format)) + " is no KV format " +
         std::string(model.family()) + " takes; it takes " + kv::formatChoices(model.kvFormats());
}

ModelDescriptor inspectModelRoot(const std::filesystem::path &root) {
  std::string sourceIdentity;
  const json::Value recordValue = readJson(root / "model.json", &sourceIdentity);
  const json::Object &record = requireObject(recordValue, "model.json");
  if (requireString(record, "target_format") != "gguf" || requireString(record, "vision_format") != "none")
    throw std::invalid_argument("Linux loads a GGUF target without vision");

  std::optional<TargetLayout> target;
  forEachFamily([&](const auto &layout) {
    if (layout.family == kFamily) target = layout;
  });
  if (!target) throw std::logic_error("the family list holds no Qwen3.8-27B");
  const auto &dimensions = std::visit(
      [](const auto &layout) -> const QwenTargetDimensions & { return layout; }, *target);

  const json::Value configValue = readJson(root / "config.json");
  const json::Object &config = requireObject(configValue, "config.json");
  const json::Object &text = requireObject(json::member(config, "text_config"), "config.json text_config");
  requireSize(text, "hidden_size", dimensions.hiddenSize);
  requireSize(text, "num_hidden_layers", dimensions.layers);
  requireSize(text, "vocab_size", dimensions.vocabularySize);

  const json::Value draftValue = readJson(root / "draft" / "config.json");
  const DFlashDraftLayout draft = readDraftLayout(requireObject(draftValue, "draft config"), dimensions);
  const ops::VisionLayout vision = std::visit(
      [](const auto &layout) { return ops::visionLayout(layout.visionTower, layout.hiddenSize); }, *target);

  ModelDescriptor result = makeModelDescriptor(requireString(record, "model"), *target, draft, vision,
                                               TargetSource::Gguf, VisionSource::None);
  result.sourceIdentity = std::move(sourceIdentity);
  if (!result.valid()) throw std::invalid_argument("incompatible target and draft model");
  return result;
}

} // namespace splash::model
