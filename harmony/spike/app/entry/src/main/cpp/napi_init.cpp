// XDial HarmonyOS spike: Node-API bridge to libxdialcore.so (Go core, c-shared).
// Every call runs on a worker thread and resolves a Promise<string>.
#include <dirent.h>
#include <stdio.h>
#include <signal.h>
#include <dlfcn.h>
#include <errno.h>
#include <net/if.h>
#include <netinet/in.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include <network/netmanager/net_connection.h>
#include <poll.h>
#include <sys/syscall.h>
#include <arpa/inet.h>
#include <chrono>
#include <algorithm>
#include <mutex>
#include <string>

#include "hilog/log.h"
#include "napi/native_api.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x5844
#define LOG_TAG "XDialSpike"

#ifndef SO_BINDTOIFINDEX
#define SO_BINDTOIFINDEX 62
#endif

namespace {

typedef char *(*Fn0)();

typedef char *(*Fn1)(const char *);
typedef char *(*Fn2)(const char *, const char *);
typedef char *(*Fn3)(const char *, const char *, const char *);
typedef char *(*FnNet)(const char *, const char *, int);
typedef char *(*FnStart)(int, const char *, const char *, const char *);
typedef void (*FnFree)(char *);

struct Core {
    void *handle = nullptr;
    FnFree free = nullptr;
    using CreateBound = char *(*)(int (*)(int));
    CreateBound createBound = nullptr;
    Fn0 stop = nullptr, diag = nullptr, interfaces = nullptr;
    Fn2 setenv = nullptr;
    FnNet setNetwork = nullptr;
    Fn3 prepare = nullptr;
    FnStart start = nullptr;
    std::string error;
};

std::mutex g_mu;
Core g_core;

std::string JsonEscape(const std::string &s) {
    std::string out;
    for (char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            default:
                if (static_cast<unsigned char>(c) < 0x20) { out += ' '; } else { out += c; }
        }
    }
    return out;
}

std::string TakeString(char *p) {
    std::string s = p ? p : "";
    if (p && g_core.free) { g_core.free(p); }
    return s;
}

bool LoadCore() {
    if (g_core.handle) { return true; }
    void *h = dlopen("libxdialcore.so", RTLD_NOW);
    if (!h) {
        const char *error = dlerror();
        g_core.error = error ? error : "dlopen failed";
        return false;
    }
    g_core.handle = h;
    g_core.free = reinterpret_cast<FnFree>(dlsym(h, "xd_free"));
    g_core.createBound = reinterpret_cast<Core::CreateBound>(dlsym(h, "xd_create_bound"));
    g_core.stop = reinterpret_cast<Fn0>(dlsym(h, "xd_stop"));
    g_core.diag = reinterpret_cast<Fn0>(dlsym(h, "xd_diagnostics"));
    g_core.interfaces = reinterpret_cast<Fn0>(dlsym(h, "xd_interfaces"));
    g_core.setenv = reinterpret_cast<Fn2>(dlsym(h, "xd_setenv"));
    g_core.setNetwork = reinterpret_cast<FnNet>(dlsym(h, "xd_set_network"));
    g_core.prepare = reinterpret_cast<Fn3>(dlsym(h, "xd_prepare_config"));
    g_core.start = reinterpret_cast<FnStart>(dlsym(h, "xd_start"));
    return true;
}

std::string Sockopt(int level, int opt, const void *val, socklen_t len, int family = AF_INET) {
    int s = socket(family, SOCK_DGRAM, 0);
    if (s < 0) { return std::string("socket:") + strerror(errno); }
    int r = setsockopt(s, level, opt, val, len);
    std::string out = r == 0 ? "ok" : strerror(errno);
    close(s);
    return out;
}

int CountDir(const char *path, std::string *err) {
    DIR *d = opendir(path);
    if (!d) { *err = strerror(errno); return -1; }
    int n = 0;
    while (struct dirent *e = readdir(d)) {
        if (e->d_name[0] != '.') { n++; }
    }
    closedir(d);
    return n;
}

// Environment facts that decide the porting design; collected before Go loads.
std::string Probe(const std::string &ifname) {
    std::string out = "{";
    void **tp;
    __asm__ volatile("mrs %0, tpidr_el0" : "=r"(tp));
    char buf[256];
    snprintf(buf, sizeof buf, "\"tp_slots\":[\"%p\",\"%p\",\"%p\"],", tp[0], tp[1], tp[2]);
    out += buf;
    out += "\"uid\":" + std::to_string(getuid()) + ",";
    unsigned idx = ifname.empty() ? 0 : if_nametoindex(ifname.c_str());
    out += "\"ifname\":\"" + JsonEscape(ifname) + "\",\"if_nametoindex\":" + std::to_string(idx) + ",";
    if (idx == 0 && !ifname.empty()) { out += "\"if_nametoindex_err\":\"" + JsonEscape(strerror(errno)) + "\","; }
    {
        std::string path = "/sys/class/net/" + ifname + "/ifindex";
        FILE *f = fopen(path.c_str(), "r");
        int sysIdx = 0;
        if (f) {
            if (fscanf(f, "%d", &sysIdx) != 1) { sysIdx = 0; }
            fclose(f);
            out += "\"sysfs_ifindex\":" + std::to_string(sysIdx) + ",";
        } else {
            out += "\"sysfs_ifindex\":0,\"sysfs_err\":\"" + JsonEscape(strerror(errno)) + "\",";
        }
    }
    int one = 1, df = IP_PMTUDISC_DO, index = static_cast<int>(idx);
    out += "\"SO_REUSEADDR\":\"" + Sockopt(SOL_SOCKET, SO_REUSEADDR, &one, sizeof one) + "\",";
    out += "\"IP_MTU_DISCOVER\":\"" + Sockopt(IPPROTO_IP, IP_MTU_DISCOVER, &df, sizeof df) + "\",";
    out += "\"SO_BINDTOIFINDEX\":\"" + Sockopt(SOL_SOCKET, SO_BINDTOIFINDEX, &index, sizeof index) + "\",";
    out += "\"SO_BINDTODEVICE\":\"" +
           Sockopt(SOL_SOCKET, SO_BINDTODEVICE, ifname.c_str(), static_cast<socklen_t>(ifname.size() + 1)) + "\",";
    const char *dirs[] = {"/etc/security/certificates", "/system/etc/security/certificates", "/etc/ssl/certs"};
    out += "\"cert_dirs\":{";
    for (size_t i = 0; i < 3; i++) {
        std::string err;
        int n = CountDir(dirs[i], &err);
        out += std::string(i ? "," : "") + "\"" + dirs[i] + "\":\"" + (n >= 0 ? std::to_string(n) : JsonEscape(err)) + "\"";
    }
    out += "}}";
    return out;
}

int BindUnderlay(int fd) {
    NetConn_NetHandle current{};
    int rc = OH_NetConn_GetDefaultNet(&current);
    if (rc || current.netId <= 0) return rc ? rc : ENETUNREACH;
    NetConn_NetCapabilities caps{};
    rc = OH_NetConn_GetNetCapabilities(&current, &caps);
    if (rc) return rc;
    for (int i = 0; i < caps.bearerTypesSize; ++i) {
        if (caps.bearerTypes[i] == NETCONN_BEARER_VPN) return ENETUNREACH;
    }
    rc = OH_NetConn_BindSocket(fd, &current);
    OH_LOG_INFO(LOG_APP, "socket bind netId=%{public}d bearer=%{public}d rc=%{public}d", current.netId,
                caps.bearerTypesSize ? static_cast<int>(caps.bearerTypes[0]) : -1, rc);
    return rc;
}

// Before the core starts, identify only our test packet in the TUN.
std::string RouteProbe(int tun) {
    int fd = syscall(SYS_socket, AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return strerror(errno);
    struct Close { int fd; ~Close() { close(fd); } } guard{fd};
    if (BindUnderlay(fd)) return "bind failed";
    sockaddr_in dst{}; dst.sin_family = AF_INET; dst.sin_port = htons(49175);
    inet_pton(AF_INET, "192.0.2.19", &dst.sin_addr);
    if (syscall(SYS_connect, fd, &dst, sizeof dst)) return strerror(errno);
    sockaddr_in src{}; socklen_t len = sizeof src;
    if (getsockname(fd, reinterpret_cast<sockaddr*>(&src), &len)) return strerror(errno);
    auto stop = std::chrono::steady_clock::now() + std::chrono::milliseconds(400);
    std::string token = "xdial-route-probe-" + std::to_string(stop.time_since_epoch().count());
    if (write(fd, token.data(), token.size()) != static_cast<ssize_t>(token.size())) return "send failed";
    bool found = false;
    while (std::chrono::steady_clock::now() < stop) {
        pollfd watch{tun, POLLIN, 0}; int rc = poll(&watch, 1, 20);
        if (rc < 0) return strerror(errno);
        if (rc == 0) continue;
        if (!(watch.revents & POLLIN)) return "TUN poll error";
        char buf[65536]; auto n = read(tun, buf, sizeof buf);
        if (n < 0) return strerror(errno);
        if (n >= static_cast<ssize_t>(token.size()) && std::equal(token.begin(), token.end(), buf+n-token.size())) { found=true; break; }
    }
    return std::string("source=") + inet_ntoa(src.sin_addr) + " marker_in_tun=" + (found?"yes":"no");
}

std::string RunCore(const std::string &op, const std::string &a, const std::string &b, const std::string &c, int n) {
    if (op == "session_alive") {
        return n > 0 && (kill(n, 0) == 0 || errno == EPERM) && if_nametoindex("vpn-tun") != 0 ? "yes" : "no";
    }
    if (op == "stack") {
        // Bypasses g_mu so it works while another call is stuck inside Go.
        typedef char *(*FnS)();
        auto fn = g_core.handle ? reinterpret_cast<FnS>(dlsym(g_core.handle, "xd_stack")) : nullptr;
        if (!fn) { return "{\"ok\":false,\"message\":\"core not loaded\"}"; }
        std::string st = TakeString(fn());
        for (size_t i = 0; i < st.size(); i += 800) {
            OH_LOG_INFO(LOG_APP, "stack[%{public}zu] %{public}s", i / 800, st.substr(i, 800).c_str());
        }
        return "{\"ok\":true,\"value\":\"stack logged, bytes=" + std::to_string(st.size()) + "\"}";
    }
    if (op == "egress_probe") {
        Fn1 probe = nullptr;
        {
            std::lock_guard<std::mutex> lock(g_mu);
            if (LoadCore()) probe = reinterpret_cast<Fn1>(dlsym(g_core.handle, "xd_egress_probe"));
        }
        // The core leases the running outbound. Do not hold the bridge mutex
        // while the network probe runs, so session and recovery calls can proceed.
        return probe ? TakeString(probe(a.c_str())) : R"({"ok":false,"message":"egress probe unavailable"})";
    }
    std::lock_guard<std::mutex> lock(g_mu);
    if (op == "probe") { return Probe(a); }
    if (!LoadCore()) { return "{\"ok\":false,\"message\":\"" + JsonEscape(g_core.error) + "\"}"; }
    if (op == "load") { return "{\"ok\":true,\"value\":\"loaded\"}"; }
    if (op == "setenv" && g_core.setenv) { return TakeString(g_core.setenv(a.c_str(), b.c_str())); }
    if (op == "create") {
        if (!g_core.createBound) {
            return R"({"ok":false,"message":"ohos: socket binding registration API unavailable"})";
        }
        return TakeString(g_core.createBound(BindUnderlay));
    }
    if (op == "set_network" && g_core.setNetwork) { return TakeString(g_core.setNetwork(a.c_str(), b.c_str(), n)); }
    if (op == "prepare" && g_core.prepare) { return TakeString(g_core.prepare(a.c_str(), b.c_str(), c.c_str())); }
    if (op == "route_probe") return RouteProbe(n);
    if (op == "ifindex") return std::to_string(if_nametoindex(a.c_str()));
    if (op == "recovery_attempt") {
        auto fn = reinterpret_cast<Fn2>(dlsym(g_core.handle, "xd_recovery_attempt"));
        return fn ? TakeString(fn(a.c_str(), b.c_str())) : "";
    }
    if (op == "profile") {
        auto fn = reinterpret_cast<Fn3>(dlsym(g_core.handle, "xd_profile"));
        return fn ? TakeString(fn(a.c_str(), b.c_str(), c.c_str())) : "missing profile symbol";
    }
    if (op == "finish_switch") {
        auto fn = reinterpret_cast<Fn1>(dlsym(g_core.handle, "xd_finish_switch"));
        return fn ? TakeString(fn(a.c_str())) : "missing finish switch symbol";
    }
    if (op == "prepare_switch") {
        auto fn = reinterpret_cast<Fn3>(dlsym(g_core.handle, "xd_prepare_switch"));
        return fn ? TakeString(fn(a.c_str(), b.c_str(), c.c_str())) : "missing refresh symbol";
    }
    if (op == "timing") {
        auto fn = reinterpret_cast<Fn0>(dlsym(g_core.handle, "xd_timing"));
        return fn ? TakeString(fn()) : "timing symbol missing";
    }
    if (op == "start" && g_core.start) {
        // a=profile, b=config, c=system DNS, n=TUN fd
        return TakeString(g_core.start(n, a.c_str(), b.c_str(), c.c_str()));
    }
    if (op == "stop" && g_core.stop) { return TakeString(g_core.stop()); }
    if (op == "interfaces" && g_core.interfaces) { return TakeString(g_core.interfaces()); }
    if (op == "diag" && g_core.diag) { return TakeString(g_core.diag()); }
    if (op == "traffic") {
        auto fn = reinterpret_cast<Fn0>(dlsym(g_core.handle, "xd_traffic"));
        return fn ? TakeString(fn()) : "";
    }
    return "{\"ok\":false,\"message\":\"unknown op " + JsonEscape(op) + "\"}";
}

struct Work {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string op, a, b, c, result;
    int n = 0;
};

std::string GetString(napi_env env, napi_value v) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, v, nullptr, 0, &len) != napi_ok) { return ""; }
    std::string s(len, '\0');
    napi_get_value_string_utf8(env, v, &s[0], len + 1, &len);
    return s;
}

// call(op: string, a?: string, b?: string, c?: string, n?: number): Promise<string>
napi_value Call(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    auto *w = new Work();
    w->op = argc > 0 ? GetString(env, args[0]) : "";
    w->a = argc > 1 ? GetString(env, args[1]) : "";
    w->b = argc > 2 ? GetString(env, args[2]) : "";
    w->c = argc > 3 ? GetString(env, args[3]) : "";
    if (argc > 4) { napi_get_value_int32(env, args[4], &w->n); }
    napi_value promise, name;
    napi_create_promise(env, &w->deferred, &promise);
    napi_create_string_utf8(env, "xdial_call", NAPI_AUTO_LENGTH, &name);
    napi_create_async_work(
        env, nullptr, name,
        [](napi_env, void *data) {
            auto *w = static_cast<Work *>(data);
            w->result = RunCore(w->op, w->a, w->b, w->c, w->n);
            if (w->op != "session_alive") OH_LOG_INFO(LOG_APP, "op=%{public}s", w->op.c_str());
        },
        [](napi_env env, napi_status, void *data) {
            auto *w = static_cast<Work *>(data);
            napi_value out;
            napi_create_string_utf8(env, w->result.c_str(), w->result.size(), &out);
            napi_resolve_deferred(env, w->deferred, out);
            napi_delete_async_work(env, w->work);
            delete w;
        },
        w, &w->work);
    napi_queue_async_work(env, w->work);
    return promise;
}

}  // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {{"call", nullptr, Call, nullptr, nullptr, nullptr, napi_default, nullptr}};
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module g_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "xdialbridge",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterXDialBridge(void) { napi_module_register(&g_module); }
