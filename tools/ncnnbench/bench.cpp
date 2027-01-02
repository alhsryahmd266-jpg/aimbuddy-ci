// CPU-only ncnn benchmark for one model at one input size.
// Times a single forward pass per iteration: no NMS, no post-processing, no image decode.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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
    int loops = argc > 6 ? atoi(argv[6]) : 20;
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

    // warmup
    for (int i = 0; i < 3; i++)
    {
        ncnn::Extractor ex = net.create_extractor();
        ex.input(in_name, in);
        ncnn::Mat out;
        ex.extract(out_name, out);
    }

    double sum = 0, best = 1e9, worst = 0;
    for (int i = 0; i < loops; i++)
    {
        auto t0 = std::chrono::steady_clock::now();
        ncnn::Extractor ex = net.create_extractor();
        ex.input(in_name, in);
        ncnn::Mat out;
        ex.extract(out_name, out);
        auto t1 = std::chrono::steady_clock::now();
        double ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
        sum += ms;
        if (ms < best) best = ms;
        if (ms > worst) worst = ms;
    }

    printf("RESULT %s in=%dx%d threads=%d loops=%d avg_ms=%.2f min_ms=%.2f max_ms=%.2f fps=%.1f in_blob=%s out_blob=%s\n",
           label, w, h, threads, loops, sum / loops, best, worst, 1000.0 * loops / sum, in_name, out_name);
    return 0;
}
