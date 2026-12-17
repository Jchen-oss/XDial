#include <napi/native_api.h>
#include <cmath>
#include <cstdlib>
#include <string>
#include "libxdialcore.h"

namespace {
constexpr size_t MaxProfile = 64 * 1024;
// Escaping a profile inside the preparation JSON can expand a byte to six characters.
constexpr size_t MaxPreparation = 6 * MaxProfile + 65536;

napi_value Fail(napi_env env, const char *message) {
    napi_throw_error(env, nullptr, message);
    return nullptr;
}

napi_value Number(napi_env env, uint32_t value) {
    napi_value out;
    if (napi_create_uint32(env, value, &out) != napi_ok) return Fail(env, "cannot create number");
    return out;
}

napi_value Create(napi_env env, napi_callback_info) {
    return Number(env, XDialCreate());
}

enum Operation { Release, Network, Prepare, Start, Traffic, Recover, SelectScenario, Egress };

napi_value Invoke(napi_env env, napi_callback_info info) {
    napi_value args[3];
    size_t argc = 3;
    void *data = nullptr;
    double id;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, &data) != napi_ok || !data)
        return Fail(env, "missing operation");
    auto op = *static_cast<Operation *>(data);
    if (argc != (op == Release || op == Traffic || op == Recover ? 1 : 2) || napi_get_value_double(env, args[0], &id) != napi_ok ||
        !(id >= 1 && id <= UINT32_MAX && id == std::floor(id))) {
        return Fail(env, "invalid core arguments");
    }
    uint32_t index = 0;
    char *error;
    if (op == Traffic || op == Recover || op == Egress) {
        char *raw = nullptr;
        if (op == Egress) {
            bool start;
            if (napi_get_value_bool(env, args[1], &start) != napi_ok) return Fail(env, "invalid probe request");
            raw = XDialEgress(id, start);
        } else if (op == Traffic) raw = XDialTraffic(id);
        else if (char *failure = XDialRecover(id, &raw)) {
            Fail(env, failure);
            std::free(failure);
            return nullptr;
        }
        if (!raw) return Fail(env, "invalid core handle");
        napi_value out;
        auto rc = napi_create_string_utf8(env, raw, NAPI_AUTO_LENGTH, &out);
        std::free(raw);
        return rc == napi_ok ? out : Fail(env, "cannot return VPN status");
    }
    if (op == Start || op == SelectScenario) {
        double value;
        if (napi_get_value_double(env, args[1], &value) != napi_ok ||
            !(value > 0 && value <= INT32_MAX && value == std::floor(value)))
            return Fail(env, op == Start ? "invalid TUN fd" : "invalid scenario");
        error = op == Start ? XDialStart(id, value) : XDialSelectScenario(id, value);
    } else if (op == Network || op == Prepare) {
        size_t size;
        if (napi_get_value_string_utf8(env, args[1], nullptr, 0, &size) != napi_ok || size > (op == Prepare ? MaxPreparation : 65536))
            return Fail(env, "invalid network snapshot");
        std::string raw(size, '\0');
        if (napi_get_value_string_utf8(env, args[1], raw.data(), size + 1, &size) != napi_ok ||
            raw.find('\0') != std::string::npos) return Fail(env, "invalid snapshot encoding");
        error = op == Network ? XDialNetwork(id, raw.data(), &index) : XDialPrepare(id, raw.data());
    } else {
        error = XDialRelease(id);
    }
    if (error) {
        Fail(env, error);
        std::free(error);
        return nullptr;
    }
    return Number(env, index);
}

template <char *(*validate)(char *)>
napi_value Validate(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1, size;
    if (napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr) != napi_ok || !argc ||
        napi_get_value_string_utf8(env, arg, nullptr, 0, &size) != napi_ok || size > MaxProfile)
        return Fail(env, "invalid input");
    std::string raw(size, '\0');
    if (napi_get_value_string_utf8(env, arg, raw.data(), size + 1, &size) != napi_ok ||
        raw.find('\0') != std::string::npos) return Fail(env, "invalid encoding");
    char *error = validate(raw.data());
    if (error) {
        Fail(env, error);
        std::free(error);
        return nullptr;
    }
    return Number(env, 0);
}

napi_value Document(napi_env env, napi_callback_info info) {
    napi_value args[5], out;
    size_t argc = 5;
    double selection;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 4 ||
        napi_get_value_double(env, args[3], &selection) != napi_ok ||
        !(selection >= 0 && selection <= INT32_MAX && selection == std::floor(selection)))
        return Fail(env, "invalid document request");
    std::string values[3];
    for (size_t i = 0; i < 3; ++i) {
        size_t size;
        if (napi_get_value_string_utf8(env, args[i], nullptr, 0, &size) != napi_ok || size > (i == 2 && values[1] == "offline_import" ? 1500000 : MaxProfile))
            return Fail(env, "invalid document size");
        values[i].resize(size);
        if (napi_get_value_string_utf8(env, args[i], values[i].data(), size + 1, &size) != napi_ok ||
            values[i].find('\0') != std::string::npos) return Fail(env, "invalid document encoding");
    }
    char *result = XDialDocument(values[0].data(), values[1].data(), values[2].data(), selection);
    if (!result) return Fail(env, "document action failed");
    auto status = napi_create_string_utf8(env, result, NAPI_AUTO_LENGTH, &out);
    std::free(result);
    return status == napi_ok ? out : Fail(env, "cannot return document");
}

napi_value Init(napi_env env, napi_value exports) {
    static Operation network = Network, release = Release, prepare = Prepare, start = Start, traffic = Traffic, recover = Recover, select = SelectScenario, egress = Egress;
    napi_property_descriptor methods[] = {
#ifdef XDIAL_DEVICE_TEST
        {"verify", nullptr, Validate<XDialVerify>, nullptr, nullptr, nullptr, napi_default, nullptr},
#endif
        {"document", nullptr, Document, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"validateProfile", nullptr, Validate<XDialValidateProfile>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"create", nullptr, Create, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"release", nullptr, Invoke, nullptr, nullptr, nullptr, napi_default, &release},
        {"prepare", nullptr, Invoke, nullptr, nullptr, nullptr, napi_default, &prepare},
        {"start", nullptr, Invoke, nullptr, nullptr, nullptr, napi_default, &start},
        {"selectScenario", nullptr, Invoke, nullptr, nullptr, nullptr, napi_default, &select},
        {"recover", nullptr, Invoke, nullptr, nullptr, nullptr, napi_default, &recover},
        {"egress", nullptr, Invoke, nullptr, nullptr, nullptr, napi_default, &egress},
        {"traffic", nullptr, Invoke, nullptr, nullptr, nullptr, napi_default, &traffic},
        {"network", nullptr, Invoke, nullptr, nullptr, nullptr, napi_default, &network},
    };
    if (napi_define_properties(env, exports, sizeof(methods) / sizeof(*methods), methods) != napi_ok)
        return Fail(env, "cannot register XDial");
    return exports;
}
napi_module module = {1, 0, nullptr, Init, "xdialbridge", nullptr, {nullptr}};
}

extern "C" __attribute__((constructor)) void RegisterXDial() {
    napi_module_register(&module);
}
