// Spike harness: dlopen the OHOS c-shared core on a HarmonyOS device/emulator and
// exercise create -> set_network -> prepare_config -> diagnostics -> stop.
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef char *(*fn0)(void);
typedef char *(*fn3)(const char *, const char *, const char *);
typedef char *(*fnnet)(const char *, const char *, int);
typedef void (*fnfree)(char *);

static fnfree xfree;
static void show(const char *step, char *s) { printf("%s: %s\n", step, s ? s : "(null)"); if (s) xfree(s); }

int main(int argc, char **argv) {
  const char *lib = argc > 1 ? argv[1] : "./libxdialcore.so";
  const char *dir = argc > 2 ? argv[2] : "/data/local/tmp/xdial";
  const char *ifname = argc > 3 ? argv[3] : "eth0";
  const char *addr = argc > 4 ? argv[4] : "10.0.2.15/24";
  void *h = dlopen(lib, RTLD_NOW);
  if (!h) { printf("dlopen failed: %s\n", dlerror()); return 1; }
  printf("dlopen ok\n");
  xfree = (fnfree)dlsym(h, "xd_free");
  fn0 create = (fn0)dlsym(h, "xd_create"), diag = (fn0)dlsym(h, "xd_diagnostics"), stop = (fn0)dlsym(h, "xd_stop");
  fnnet setnet = (fnnet)dlsym(h, "xd_set_network");
  fn3 prepare = (fn3)dlsym(h, "xd_prepare_config");
  if (!xfree || !create || !diag || !stop || !setnet || !prepare) { printf("dlsym failed\n"); return 1; }
  typedef char *(*fnenv)(const char *, const char *);
  fnenv setenvfn = (fnenv)dlsym(h, "xd_setenv");
  const char *certs[] = {"SSL_CERT_FILE", "SSL_CERT_DIR"};
  for (int i = 0; i < 2; i++) { const char *v = getenv(certs[i]); if (v && setenvfn) show(certs[i], setenvfn(certs[i], v)); }
  show("create", create());
  char net[512];
  snprintf(net, sizeof net, "[{\"name\":\"%s\",\"index\":2,\"type\":\"wifi\",\"facts\":{\"mtu\":1500,\"flags\":17,\"addresses\":[\"%s\"]}}]", ifname, addr);
  show("set_network", setnet(net, ifname, 2));
  static char custom[8192];
  const char *profile = argc > 5 ? custom : "{\"lines\":[{\"id\":\"direct\",\"type\":\"direct\",\"enabled\":true}],\"rule_sets\":[],"
                        "\"scenarios\":[{\"id\":\"s\",\"default_line_id\":\"direct\",\"bindings\":[]}],\"active_scenario_id\":\"s\"}";
  if (argc > 5) { FILE *f = fopen(argv[5], "r"); if (!f) { printf("profile open failed\n"); return 1; }
    size_t n = fread(custom, 1, sizeof custom - 1, f); custom[n] = 0; fclose(f); }
  char *cfg = prepare(profile, "[\"10.0.2.3\"]", dir);
  printf("prepare_config: %.300s%s\n", cfg, strlen(cfg) > 300 ? "..." : "");
  printf("prepare_config_len: %zu\n", strlen(cfg));
  xfree(cfg);
  show("diagnostics", diag());
  show("stop", stop());
  printf("done\n");
  return 0;
}
