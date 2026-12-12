// Grade logits against the reference by the correctness bar of design-proposals/cuda-spike-plan.md.
//
//   compare-logits REF_DIR OTHER_DIR
//
// Both directories hold NAME-END.f32 files over the same positions; REF_DIR also holds manifest.tsv.
// At each position it compares the top-ranked token and takes KL(reference || other). Where the top
// tokens differ, the margin is how many nats the reference puts its own choice above the other's,
// which tells a near-tie from a real disagreement. The bar, over all positions of all prompts: the
// top token agrees at 99% or more, the mean KL is at most 0.01, and no margin exceeds 0.5 nats.
//
// Exits 0 on a pass, 1 on a miss, and 2 when it cannot grade.

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

namespace fs = std::filesystem;

namespace {

constexpr double kAgreement = 0.99;
constexpr double kMeanKl = 0.01;
constexpr double kMargin = 0.5;

} // namespace

int main(int argc, char **argv) {
  if (argc != 3) {
    std::cerr << "usage: compare-logits REF_DIR OTHER_DIR\n";
    return 2;
  }
  const fs::path reference = argv[1], other = argv[2];
  std::ifstream manifest(reference / "manifest.tsv");
  std::string line;
  std::getline(manifest, line);

  size_t positions = 0, agreed = 0;
  double total = 0, worst = 0;
  std::vector<double> margins;
  std::printf("%-22s %6s %8s %12s %14s\n", "prompt", "rows", "top-1", "mean KL", "largest margin");
  while (std::getline(manifest, line)) {
    std::istringstream fields(line);
    std::string name;
    size_t prompt = 0, rows = 0, width = 0;
    fields >> name >> prompt >> rows >> width;
    const std::string file = name + "-" + std::to_string(prompt + rows - 1) + ".f32";
    std::ifstream a(reference / file, std::ios::binary), b(other / file, std::ios::binary);
    std::vector<float> x(width), y(width);
    size_t same = 0;
    double sum = 0, largest = 0;
    for (size_t row = 0; row < rows; ++row) {
      a.read(reinterpret_cast<char *>(x.data()), width * sizeof(float));
      b.read(reinterpret_cast<char *>(y.data()), width * sizeof(float));
      if (!a || !b) {
        std::cerr << "compare-logits: " << file << " is short or missing\n";
        return 2;
      }
      const auto topX = std::max_element(x.begin(), x.end()), topY = std::max_element(y.begin(), y.end());
      if (topX - x.begin() == topY - y.begin()) {
        ++same;
      } else {
        const double margin = *topX - x[topY - y.begin()];
        margins.push_back(margin);
        largest = std::max(largest, margin);
      }
      double zx = 0, zy = 0;
      for (size_t i = 0; i < width; ++i) {
        zx += std::exp(static_cast<double>(x[i]) - *topX);
        zy += std::exp(static_cast<double>(y[i]) - *topY);
      }
      const double lx = std::log(zx) + *topX, ly = std::log(zy) + *topY;
      double divergence = 0;
      for (size_t i = 0; i < width; ++i) {
        const double p = x[i] - lx;
        divergence += std::exp(p) * (p - (y[i] - ly));
      }
      sum += divergence;
      worst = std::max(worst, divergence);
    }
    std::printf("%-22s %6zu %7.2f%% %12.3g %14.3f\n", name.c_str(), rows, 100.0 * same / rows, sum / rows,
                largest);
    positions += rows;
    agreed += same;
    total += sum;
  }
  if (!positions) {
    std::cerr << "compare-logits: no positions to grade\n";
    return 2;
  }
  std::sort(margins.begin(), margins.end());
  const double agreement = static_cast<double>(agreed) / positions;
  const double meanKl = total / positions;
  const double largest = margins.empty() ? 0 : margins.back();
  const bool pass = agreement >= kAgreement && meanKl <= kMeanKl && largest <= kMargin;
  std::printf("\ntotal: %zu positions, top-1 %.2f%%, mean KL %.3g (largest %.3g)\n", positions,
              100.0 * agreement, meanKl, worst);
  std::printf("differing positions: %zu, margin median %.3f nats, largest %.3f\n", margins.size(),
              margins.empty() ? 0 : margins[margins.size() / 2], largest);
  std::printf("%s\n", pass ? "PASS" : "FAIL");
  return pass ? 0 : 1;
}
