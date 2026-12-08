// mojoui.llm's engine, served by an OpenAI-compatible chat API instead of libllama in the process (goal 106 C4).
//
// The same C ABI as bridge/llm_shim.cpp (llm_load, llm_chat, llm_poll, llm_cancel, llm_info, llm_last_error, llm_free,
// llm_vision, llm_image, llm_test_fault), so mojoui.llm.Llm and everything above it (LlmAgent, its tools, describe_components
// answered in the run, the validator) run unchanged; only where the model runs differs:
//
//   scripts/build_llm_http_shim.sh                                   # -> build/llm/libmojoui_llm_http.so
//   MOJOUI_LLM_LIB=build/llm/libmojoui_llm_http.so ./app             # Llm("http://127.0.0.1:8181", n_ctx=16384) in the app
//
// Llm(path) takes the server's base URL as its path (http://host:port, with or without /v1). Each chat() is one POST to
// <base>/v1/chat/completions (not streamed: the reply's words, thinking and tool calls arrive as events when it is done),
// with the request's messages and tools as given, max_tokens, temperature, chat_template_kwargs.enable_thinking = think, and
// "seed" from $MOJOUI_LLM_SEED when it is set ($MOJOUI_LLM_MODEL names the model when the server wants one). Requests run one
// at a time, in order, on one worker thread. Events (one JSON line each, as llm_shim.cpp writes them):
//   {"t":"text","s":"..."}  {"t":"reasoning","s":"..."}  {"t":"tools","calls":[{"id":"","name":"","arguments":"{...}"}]}
//   {"t":"done","reason":"stop|length|cancel","n_prompt":N,"n_cached":N,"n_gen":N,"prefill_ms":F,"ttft_ms":F,"tps":F}
//   {"t":"error","s":"..."}
// No images (llm_vision fails), no API key (a loopback server; a key would come from an environment variable by name).
#include <curl/curl.h>
#include <nlohmann/json.hpp>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unistd.h>

using json = nlohmann::ordered_json;
using clk = std::chrono::steady_clock;

namespace {

std::mutex g_err_mu;
std::string g_err;

void set_error(const std::string & s) {
    std::lock_guard<std::mutex> l(g_err_mu);
    g_err = s;
}

struct Req {
    int64_t id = 0;
    std::string messages, tools;
    bool think = false;
    int max_tokens = 512;
    float temp = 0.7f;
    std::string out;  // event lines not yet polled
    bool finished = false;
    std::atomic<bool> cancel{false};
};

struct Engine {
    std::string url;  // .../v1/chat/completions
    int64_t n_ctx = 0, n_seq = 1;
    int wake_fd = -1;
    std::mutex mu;
    std::condition_variable cv;
    std::map<int64_t, std::shared_ptr<Req>> reqs;
    std::deque<std::shared_ptr<Req>> queue;
    int64_t next_id = 1;
    bool quit = false;
    int fault = 0;
    std::thread th;
};

void emit(Engine * e, Req & r, const std::string & line) {
    {
        std::lock_guard<std::mutex> l(e->mu);
        r.out += line + "\n";
    }
    if (e->wake_fd >= 0) {
        char b = 1;
        ssize_t n = write(e->wake_fd, &b, 1);
        (void) n;
    }
}

void finish(Engine * e, Req & r) {
    std::lock_guard<std::mutex> l(e->mu);
    r.finished = true;
}

size_t on_body(char * p, size_t size, size_t n, void * user) {
    ((std::string *) user)->append(p, size * n);
    return size * n;
}

int on_progress(void * user, curl_off_t, curl_off_t, curl_off_t, curl_off_t) {
    return ((Req *) user)->cancel.load() ? 1 : 0;  // (non-zero aborts the transfer: cancel within a moment)
}

void serve(Engine * e, Req & r) {
    json body;
    try {
        body["messages"] = json::parse(r.messages);
        if (!r.tools.empty()) body["tools"] = json::parse(r.tools);
    } catch (const std::exception & ex) {
        emit(e, r, json{{"t", "error"}, {"s", std::string("the request isn't JSON: ") + ex.what()}}.dump());
        return;
    }
    if (const char * m = getenv("MOJOUI_LLM_MODEL")) body["model"] = m;
    body["max_tokens"] = r.max_tokens;
    body["temperature"] = r.temp;
    if (const char * s = getenv("MOJOUI_LLM_SEED")) body["seed"] = atoll(s);
    body["stream"] = false;
    body["chat_template_kwargs"] = json{{"enable_thinking", r.think}};
    std::string payload = body.dump(), reply;
    auto t0 = clk::now();
    CURL * c = curl_easy_init();
    if (!c) { emit(e, r, R"({"t":"error","s":"curl_easy_init failed"})"); return; }
    struct curl_slist * hdr = curl_slist_append(nullptr, "Content-Type: application/json");
    curl_easy_setopt(c, CURLOPT_URL, e->url.c_str());
    curl_easy_setopt(c, CURLOPT_HTTPHEADER, hdr);
    curl_easy_setopt(c, CURLOPT_POSTFIELDS, payload.c_str());
    curl_easy_setopt(c, CURLOPT_POSTFIELDSIZE, (long) payload.size());
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, on_body);
    curl_easy_setopt(c, CURLOPT_WRITEDATA, &reply);
    curl_easy_setopt(c, CURLOPT_NOPROGRESS, 0L);
    curl_easy_setopt(c, CURLOPT_XFERINFOFUNCTION, on_progress);
    curl_easy_setopt(c, CURLOPT_XFERINFODATA, &r);
    curl_easy_setopt(c, CURLOPT_TIMEOUT, 900L);
    curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 0L);
    CURLcode rc = curl_easy_perform(c);
    long status = 0;
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &status);
    curl_slist_free_all(hdr);
    curl_easy_cleanup(c);
    double ms = std::chrono::duration<double, std::milli>(clk::now() - t0).count();
    if (r.cancel.load()) {
        emit(e, r, json{{"t", "done"}, {"reason", "cancel"}, {"n_prompt", 0}, {"n_cached", 0}, {"n_gen", 0}, {"prefill_ms", 0.0}, {"ttft_ms", ms}, {"tps", 0.0}}.dump());
        return;
    }
    if (rc != CURLE_OK) {
        emit(e, r, json{{"t", "error"}, {"s", std::string("the chat API didn't answer: ") + curl_easy_strerror(rc)}}.dump());
        return;
    }
    json j;
    try {
        j = json::parse(reply);
    } catch (...) {
        emit(e, r, json{{"t", "error"}, {"s", "HTTP " + std::to_string(status) + ", not JSON: " + reply.substr(0, 300)}}.dump());
        return;
    }
    if (status != 200 || !j.contains("choices") || !j["choices"].is_array() || j["choices"].empty()) {
        std::string why = j.contains("error") ? j["error"].dump() : reply.substr(0, 300);
        emit(e, r, json{{"t", "error"}, {"s", "HTTP " + std::to_string(status) + ": " + why}}.dump());
        return;
    }
    json & ch = j["choices"][0];
    json msg = ch.value("message", json::object());
    auto str = [](const json & o, const char * k) { return o.contains(k) && o[k].is_string() ? o[k].get<std::string>() : std::string(); };
    std::string reasoning = str(msg, "reasoning_content"), text = str(msg, "content");
    if (!reasoning.empty()) emit(e, r, json{{"t", "reasoning"}, {"s", reasoning}}.dump());
    if (!text.empty()) emit(e, r, json{{"t", "text"}, {"s", text}}.dump());
    if (msg.contains("tool_calls") && msg["tool_calls"].is_array() && !msg["tool_calls"].empty()) {
        json calls = json::array();
        for (auto & tc : msg["tool_calls"]) {
            json f = tc.value("function", json::object());
            json args = f.contains("arguments") ? f["arguments"] : json("{}");
            calls.push_back(json{{"id", str(tc, "id")}, {"name", str(f, "name")}, {"arguments", args.is_string() ? args.get<std::string>() : args.dump()}});
        }
        emit(e, r, json{{"t", "tools"}, {"calls", calls}}.dump());
    }
    std::string fr = str(ch, "finish_reason");
    json usage = j.value("usage", json::object()), tm = j.value("timings", json::object());
    int64_t n_gen = usage.value("completion_tokens", (int64_t) 0);
    int64_t n_cached = tm.value("cache_n", (int64_t) 0);
    // (llama-server's timings say both halves: prompt_n evaluated, cache_n reused; without timings, usage's prompt_tokens is
    // the whole prompt, as OpenAI counts it, cached tokens included)
    int64_t n_prompt = tm.contains("prompt_n") ? tm.value("prompt_n", (int64_t) 0) + n_cached : usage.value("prompt_tokens", (int64_t) 0);
    emit(e, r, json{{"t", "done"}, {"reason", fr == "length" ? "length" : "stop"}, {"n_prompt", n_prompt}, {"n_cached", n_cached},
                    {"n_gen", n_gen}, {"prefill_ms", tm.value("prompt_ms", 0.0)}, {"ttft_ms", ms}, {"tps", tm.value("predicted_per_second", 0.0)}}.dump());
}

void engine_main(Engine * e) {
    while (true) {
        std::shared_ptr<Req> r;
        int fault = 0;
        {
            std::unique_lock<std::mutex> l(e->mu);
            e->cv.wait(l, [&] { return e->quit || !e->queue.empty(); });
            if (e->quit) return;
            r = e->queue.front();
            e->queue.pop_front();
            fault = e->fault;  // (read and cleared under the lock: llm_test_fault sets it from another thread)
            e->fault = 0;
        }
        if (fault) {
            emit(e, *r, R"({"t":"error","s":"test fault"})");
        } else if (r->cancel.load()) {
            emit(e, *r, R"({"t":"done","reason":"cancel","n_prompt":0,"n_cached":0,"n_gen":0,"prefill_ms":0,"ttft_ms":0,"tps":0})");
        } else {
            try {
                serve(e, *r);
            } catch (const std::exception & ex) {
                emit(e, *r, json{{"t", "error"}, {"s", ex.what()}}.dump());
            }
        }
        finish(e, *r);
    }
}

}  // namespace

extern "C" {

int64_t llm_load(const char * path, int64_t gpu, int64_t n_ctx, int64_t n_seq, int64_t kv_q8, int64_t flash, int64_t wake_fd) {
    (void) gpu; (void) kv_q8; (void) flash;
    std::string base = path ? path : "";
    if (base.rfind("http://", 0) != 0 && base.rfind("https://", 0) != 0) { set_error("give the chat API's base URL (http://host:port), not " + base); return 0; }
    while (!base.empty() && base.back() == '/') base.pop_back();
    if (base.size() < 3 || base.compare(base.size() - 3, 3, "/v1") != 0) base += "/v1";
    static std::once_flag once;
    std::call_once(once, [] { curl_global_init(CURL_GLOBAL_DEFAULT); });
    auto * e = new Engine();
    e->url = base + "/chat/completions";
    e->n_ctx = n_ctx;
    e->n_seq = n_seq < 1 ? 1 : n_seq;
    e->wake_fd = (int) wake_fd;
    e->th = std::thread(engine_main, e);
    return (int64_t) (intptr_t) e;
}

int64_t llm_last_error(char * buf, int64_t cap) {
    std::lock_guard<std::mutex> l(g_err_mu);
    int64_t n = std::min<int64_t>((int64_t) g_err.size(), cap);
    if (buf && n > 0) memcpy(buf, g_err.data(), (size_t) n);
    return n;
}

int64_t llm_info(int64_t h, int64_t what) {
    Engine * e = (Engine *) (intptr_t) h;
    if (!e) return -1;
    return what == 0 ? e->n_ctx : what == 1 ? e->n_seq : what == 4 ? 0 : what == 2 || what == 3 ? 0 : -1;
}

int64_t llm_vision(int64_t, const char *, int64_t) {
    set_error("the chat API shim reads no images");
    return 0;
}

int64_t llm_image(int64_t, const char *, int64_t) {
    set_error("the chat API shim reads no images");
    return 0;
}

int64_t llm_chat(int64_t h, int64_t seq, const char * msgs, int64_t msgs_len, const char * tools, int64_t tools_len,
                 int64_t think, int64_t max_tokens, int64_t temp_milli) {
    Engine * e = (Engine *) (intptr_t) h;
    if (!e || seq < 0 || seq >= e->n_seq) { set_error("bad handle or sequence"); return 0; }
    auto r = std::make_shared<Req>();
    r->messages.assign(msgs, (size_t) msgs_len);
    if (tools && tools_len > 0) r->tools.assign(tools, (size_t) tools_len);
    r->think = think != 0;
    r->max_tokens = (int) max_tokens;
    r->temp = (float) temp_milli / 1000.0f;
    int64_t id;
    {
        std::lock_guard<std::mutex> l(e->mu);
        id = r->id = e->next_id++;
        e->reqs[id] = r;
        e->queue.push_back(r);
    }
    e->cv.notify_all();
    return id;
}

int64_t llm_poll(int64_t h, int64_t req, char * buf, int64_t cap) {
    Engine * e = (Engine *) (intptr_t) h;
    if (!e) return -1;
    std::lock_guard<std::mutex> l(e->mu);
    auto it = e->reqs.find(req);
    if (it == e->reqs.end()) return -1;
    Req & r = *it->second;
    size_t take = 0;
    if (!r.out.empty() && cap <= 0) return -(int64_t) (r.out.find('\n') + 1) - 1;  // (no room at all: say what one line needs)
    if (!r.out.empty()) {
        if (r.out.size() <= (size_t) cap) {
            take = r.out.size();
        } else {
            size_t nl = r.out.rfind('\n', (size_t) cap - 1);
            if (nl == std::string::npos) return -(int64_t) (r.out.find('\n') + 1) - 1;
            take = nl + 1;
        }
        memcpy(buf, r.out.data(), take);
        r.out.erase(0, take);
    }
    if (r.out.empty() && r.finished) e->reqs.erase(it);
    return (int64_t) take;
}

int64_t llm_test_fault(int64_t h, int64_t what) {
    Engine * e = (Engine *) (intptr_t) h;
    if (!e) return -1;
    std::lock_guard<std::mutex> l(e->mu);
    e->fault = (int) what;
    return (int64_t) e->reqs.size();
}

void llm_cancel(int64_t h, int64_t req) {
    Engine * e = (Engine *) (intptr_t) h;
    if (!e) return;
    std::lock_guard<std::mutex> l(e->mu);
    auto it = e->reqs.find(req);
    if (it == e->reqs.end()) return;
    if (it->second->finished) { e->reqs.erase(it); return; }
    it->second->cancel = true;
}

void llm_free(int64_t h) {
    Engine * e = (Engine *) (intptr_t) h;
    if (!e) return;
    {
        std::lock_guard<std::mutex> l(e->mu);
        e->quit = true;
        for (auto & r : e->queue) r->cancel = true;
        for (auto & kv : e->reqs) kv.second->cancel = true;  // (the one in flight too: its transfer aborts within a moment)
    }
    e->cv.notify_all();
    e->th.join();
    delete e;
}

}
