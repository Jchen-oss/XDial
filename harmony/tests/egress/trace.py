"""Create a Go build overlay for the egress HAP only. Never edit module sources."""
import json
import sys
from pathlib import Path

work = Path(sys.argv[1])
source = Path("build/patched-go/sing-box/dns/client.go").resolve()
code = source.read_text()
for anchor, addition in [
    ('import (', '\n\t"fmt"\n\t"os"\n\t"strings"'),
    ('response, err := transport.Exchange(ctx, message)', '\n\ttraceFixture(transport, message, response, err)'),
    ('transport.ExchangeAsync(ctx, message, func(response *dns.Msg, err error) {',
     '\n\t\ttraceFixture(transport, message, response, err)'),
]:
    if code.count(anchor) != 1:
        sys.exit("sing-box DNS client changed; review the acceptance observer")
    code = code.replace(anchor, anchor + addition)
code += r'''
// Record only the two synthetic probes, never other names, responses or errors.
func traceFixture(t adapter.DNSTransport, query, answer *dns.Msg, err error) {
    if query == nil || len(query.Question) != 1 { return }
    name := strings.ToLower(query.Question[0].Name)
    if !strings.HasPrefix(name,"xdial06-") { return }
    var probe string
    switch {
    case strings.HasSuffix(name,".example.org."): probe="org"
    case strings.HasSuffix(name,".example.net."): probe="net"
    default: return
    }
    status := -1
    if err == nil && answer != nil { status = answer.Rcode }
    f, e := os.OpenFile("/data/storage/el2/base/haps/entry/files/xdial06-dns.log", os.O_CREATE|os.O_APPEND|os.O_WRONLY,0600)
    if e != nil { return }
    defer f.Close()
    fmt.Fprintf(f,"%d %s type=%d transport=%s rcode=%d\n",time.Now().UnixMilli(),probe,query.Question[0].Qtype,t.Type(),status)
}
'''
dest = work / "client.go"
dest.write_text(code)
(work / "trace.json").write_text(json.dumps({"Replace": {str(source): str(dest)}}))
