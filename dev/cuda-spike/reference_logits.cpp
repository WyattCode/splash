// Reference logits from llama.cpp, in the layout of dev/benchmarks/teacher_logits.mm.
//
//   reference-logits MODEL OUT_DIR PROMPT.u32... [--forced REF_DIR] [--kv f16|q8_0]
//
// Without --forced: greedy decode of up to 256 tokens a prompt, one token a call, stopping at an
// end-of-generation token. For a prompt of P ids and N generated ones it writes OUT_DIR/NAME.u32 (the
// P + N ids) and OUT_DIR/NAME-END.f32, END = P + N - 1: N rows of the vocabulary of fp32 logits for
// positions P - 1 .. END - 1, position p's predicting id p + 1. That is what
// `teacher-logits ... NAME.u32 OUT --window END:(N-1)` writes. OUT_DIR/manifest.tsv lists them.
//
// With --forced REF_DIR: no sampling. It reads REF_DIR/NAME.u32, decodes all ids in as few calls as
// the context's micro-batch allows, and writes the same rows, for comparing one path with another.

#include "llama.h"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace fs = std::filesystem;

namespace {

constexpr int kGenerate = 256;
constexpr int kContext = 20000;

std::vector<llama_token> readIds(const fs::path &path) {
  std::ifstream in(path, std::ios::binary);
  if (!in)
    throw std::runtime_error("cannot read " + path.string());
  std::vector<llama_token> ids(fs::file_size(path) / sizeof(llama_token));
  in.read(reinterpret_cast<char *>(ids.data()), ids.size() * sizeof(llama_token));
  return ids;
}

void writeBytes(std::ofstream &out, const void *data, size_t size) {
  out.write(static_cast<const char *>(data), static_cast<std::streamsize>(size));
  if (!out)
    throw std::runtime_error("write failed");
}

void decode(llama_context *ctx, llama_token *ids, int count) {
  if (const int status = llama_decode(ctx, llama_batch_get_one(ids, count)))
    throw std::runtime_error("llama_decode returned " + std::to_string(status));
}

struct Result {
  size_t prompt = 0;
  size_t generated = 0;
};

Result greedy(llama_context *ctx, const llama_vocab *vocab, std::vector<llama_token> ids,
              const fs::path &out, const std::string &name) {
  const int width = llama_vocab_n_tokens(vocab);
  const size_t prompt = ids.size();
  const fs::path partial = out / (name + ".partial");
  std::ofstream rows(partial, std::ios::binary);
  llama_memory_clear(llama_get_memory(ctx), true);
  decode(ctx, ids.data(), static_cast<int>(prompt));
  for (int step = 0; step < kGenerate; ++step) {
    const float *logits = llama_get_logits_ith(ctx, -1);
    writeBytes(rows, logits, sizeof(float) * width);
    llama_token next = static_cast<llama_token>(std::max_element(logits, logits + width) - logits);
    ids.push_back(next);
    if (llama_vocab_is_eog(vocab, next) || step + 1 == kGenerate)
      break;
    decode(ctx, &next, 1);
  }
  rows.close();
  fs::rename(partial, out / (name + "-" + std::to_string(ids.size() - 1) + ".f32"));
  std::ofstream tokens(out / (name + ".u32"), std::ios::binary);
  writeBytes(tokens, ids.data(), ids.size() * sizeof(llama_token));
  return {prompt, ids.size() - prompt};
}

void forced(llama_context *ctx, const llama_vocab *vocab, const fs::path &reference,
            const Result &result, const fs::path &out, const std::string &name) {
  const int width = llama_vocab_n_tokens(vocab);
  std::vector<llama_token> ids = readIds(reference / (name + ".u32"));
  const size_t end = ids.size() - 1;
  llama_batch batch = llama_batch_init(static_cast<int>(end), 0, 1);
  batch.n_tokens = static_cast<int32_t>(end);
  for (size_t i = 0; i < end; ++i) {
    batch.token[i] = ids[i];
    batch.pos[i] = static_cast<llama_pos>(i);
    batch.n_seq_id[i] = 1;
    batch.seq_id[i][0] = 0;
    batch.logits[i] = i + 1 >= result.prompt;
  }
  llama_memory_clear(llama_get_memory(ctx), true);
  if (const int status = llama_decode(ctx, batch))
    throw std::runtime_error("llama_decode returned " + std::to_string(status));
  std::ofstream rows(out / (name + "-" + std::to_string(end) + ".f32"), std::ios::binary);
  for (size_t i = result.prompt - 1; i < end; ++i)
    writeBytes(rows, llama_get_logits_ith(ctx, static_cast<int>(i)), sizeof(float) * width);
  llama_batch_free(batch);
}

} // namespace

int main(int argc, char **argv) {
  try {
    std::vector<std::string> args;
    std::string reference;
    ggml_type kv = GGML_TYPE_F16;
    for (int i = 1; i < argc; ++i) {
      const std::string arg = argv[i];
      if (arg == "--forced" && i + 1 < argc)
        reference = argv[++i];
      else if (arg == "--kv" && i + 1 < argc)
        kv = std::string(argv[++i]) == "q8_0" ? GGML_TYPE_Q8_0 : GGML_TYPE_F16;
      else
        args.push_back(arg);
    }
    if (args.size() < 3) {
      std::cerr << "usage: reference-logits MODEL OUT_DIR PROMPT.u32... [--forced REF_DIR] [--kv f16|q8_0]\n";
      return 2;
    }
    const fs::path out = args[1];
    fs::create_directories(out);

    std::map<std::string, Result> known;
    if (!reference.empty()) {
      std::ifstream manifest(fs::path(reference) / "manifest.tsv");
      std::string line;
      std::getline(manifest, line);
      while (std::getline(manifest, line)) {
        std::istringstream fields(line);
        std::string name;
        Result result;
        fields >> name >> result.prompt >> result.generated;
        known[name] = result;
      }
    }

    llama_log_set([](ggml_log_level level, const char *text, void *) {
      if (level >= GGML_LOG_LEVEL_WARN)
        std::fputs(text, stderr);
    }, nullptr);
    llama_backend_init();
    llama_model_params modelParams = llama_model_default_params();
    modelParams.n_gpu_layers = 999;
    llama_model *model = llama_model_load_from_file(args[0].c_str(), modelParams);
    if (!model)
      throw std::runtime_error("cannot load " + args[0]);
    llama_context_params params = llama_context_default_params();
    params.n_ctx = kContext;
    params.n_batch = kContext;
    params.type_k = kv;
    params.type_v = kv;
    llama_context *ctx = llama_init_from_model(model, params);
    if (!ctx)
      throw std::runtime_error("cannot create a context");
    const llama_vocab *vocab = llama_model_get_vocab(model);

    std::ofstream manifest(out / "manifest.tsv");
    manifest << "name\tprompt\tgenerated\tvocabulary\n";
    for (size_t i = 2; i < args.size(); ++i) {
      const std::string name = fs::path(args[i]).stem().string();
      Result result;
      if (reference.empty()) {
        result = greedy(ctx, vocab, readIds(args[i]), out, name);
      } else {
        result = known.at(name);
        forced(ctx, vocab, reference, result, out, name);
      }
      manifest << name << '\t' << result.prompt << '\t' << result.generated << '\t'
               << llama_vocab_n_tokens(vocab) << std::endl;
      std::cout << name << ": prompt " << result.prompt << ", rows " << result.generated << std::endl;
    }
    llama_free(ctx);
    llama_model_free(model);
    llama_backend_free();
    return 0;
  } catch (const std::exception &error) {
    std::cerr << "reference-logits: " << error.what() << '\n';
    return 1;
  }
}
