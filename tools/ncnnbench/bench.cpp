// CPU-only ncnn benchmark for one model at one input size.
// Times a single forward pass per iteration: no NMS, no post-processing, no image decode.
// Prints min / median / p90 / mean so a noisy emulator host does not hide the real cost.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <algorithm>
#include <chrono>
#include <string>
#include <vector>
#include "net.h"

static const char* pick(const std::vector<const char*>& names, const char* fallback)
{
    if (!names.empty() && names[0]) return names[0];
    return fallback;
}

int main(int argc, char** argv)
{
    if (argc < 6)
    {
        fprintf(stderr, "usage: bench <param> <bin> <w> <h> <threads> [loops] [label]\n");
        return 2;
    }

    const char* param = argv[1];
    const char* bin = argv[2];
    int w = atoi(argv[3]);
    int h = atoi(argv[4]);
    int threads = atoi(argv[5]);
    int loops = argc > 6 ? atoi(argv[6]) : 40;
    const char* label = argc > 7 ? argv[7] : "model";

    ncnn::Net net;
    net.opt.num_threads = threads;
    net.opt.use_vulkan_compute = false;
    net.opt.use_packing_layout = true;
    net.opt.use_local_pool_allocator = true;
    net.opt.lightmode = true;

    if (net.load_param(param) != 0) { printf("RESULT %s LOAD_PARAM_FAILED\n", label); return 1; }
    if (net.load_model(bin) != 0) { printf("RESULT %s LOAD_MODEL_FAILED\n", label); return 1; }

    const char* in_name = pick(net.input_names(), "in0");
    const char* out_name = pick(net.output_names(), "out0");

    ncnn::Mat in(w, h, 3);
    for (int q = 0; q < 3; q++)
    {
        float* c = in.channel(q);
        for (int i = 0; i < w * h; i++) c[i] = (float)((i * 7 + q * 31) % 255) / 255.f;
    }

    // warmup: also settles the model's memory pool before timing
    for (int i = 0; i < 5; i++)
    {
        ncnn::Extractor ex = net.create_extractor();
        ex.input(in_name, in);
        ncnn::Mat out;
        ex.extract(out_name, out);
    }

    std::vector<double> t;
    t.reserve(loops);
    for (int i = 0; i < loops; i++)
    {
        auto t0 = std::chrono::steady_clock::now();
        ncnn::Extractor ex = net.create_extractor();
        ex.input(in_name, in);
        ncnn::Mat out;
        ex.extract(out_name, out);
        auto t1 = std::chrono::steady_clock::now();
        t.push_back(std::chrono::duration<double, std::milli>(t1 - t0).count());
    }

    std::vector<double> s = t;
    std::sort(s.begin(), s.end());
    double sum = 0;
    for (size_t i = 0; i < s.size(); i++) sum += s[i];
    double mn = s.front();
    double med = s[s.size() / 2];
    double p90 = s[(size_t)(s.size() * 0.9)];
    double mean = sum / s.size();

    printf("RESULT %s in=%dx%d threads=%d loops=%d min_ms=%.2f median_ms=%.2f p90_ms=%.2f mean_ms=%.2f fps_at_median=%.1f in_blob=%s out_blob=%s\n",
           label, w, h, threads, loops, mn, med, p90, mean, 1000.0 / med, in_name, out_name);
    return 0;
}
