import { taskpool } from '@kit.ArkTS';
import bridge from 'libxdialbridge.so';
import { Monitor, Network, refresh } from '../Network';

@Concurrent
function verify(snapshot: string): string {
  bridge.verify(snapshot);
  return 'Direct · DNS/UDP · TCP/HTTPS 200';
}

function lifecycle(): void {
  for (let i = 0; i < 80; ++i) {
    const handle = bridge.create();
    let invalid = false;
    try {
      bridge.network(handle, '{');
    } catch {
      invalid = true;
    } finally {
      bridge.release(handle);
    }
    let stale = false;
    try {
      bridge.release(handle);
    } catch {
      stale = true;
    }
    if (!invalid || !stale) throw new Error('invalid input or stale handle accepted');
  }
}

@Entry
@Component
struct Index {
  private monitor: Monitor = new Monitor();
  private generation: number = 0;
  @State net: Network = new Network();
  @State history: string = '';
  @State busy: boolean = false;

  private record(line: string): void {
    this.history = (new Date().toLocaleTimeString() + ' ' + line + '\n' + this.history).slice(0, 6000);
  }

  aboutToAppear(): void {
    try {
      lifecycle();
      this.record('80 次创建、异常返回和释放通过');
      this.monitor = new Monitor();
      this.monitor.start((event, net) => {
        if (JSON.stringify(this.net) !== JSON.stringify(net)) this.generation++;
        this.net = net;
        this.record(event + ' ' + (net.index ? net.type + ' ' + net.name + '#' + net.index : '离线'));
      }, message => {
        this.generation++;
        this.net = new Network();
        this.record(message);
      });
    } catch (e) {
      this.record(String(e));
    }
  }

  aboutToDisappear(): void {
    this.monitor.stop();
  }

  private async run(): Promise<void> {
    const generation = this.generation;
    const snapshot = JSON.stringify(this.net);
    this.busy = true;
    try {
      const result = await taskpool.execute(verify, snapshot) as string;
      const id = bridge.create();
      try {
        const current = refresh(id);
        if (generation !== this.generation || JSON.stringify(current) !== snapshot) {
          this.record('网络已变化，请重测');
        } else {
          this.record(current.type + ' ' + result);
        }
      } finally {
        bridge.release(id);
      }
    } catch (e) {
      this.record(String(e));
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 12 }) {
      Text('XDial · 真机验收').fontSize(24)
      Text(this.net.type + ' · MTU ' + this.net.facts.mtu + ' · DNS ' + this.net.dns.join(', '))
      Text(this.net.facts.addresses.join(', '))
      Button(this.busy ? '检测中' : '验证 Direct').enabled(!this.busy && this.net.index > 0)
        .onClick(() => { this.run(); })
      Scroll() {
        Text(this.history).width('100%').fontSize(14).copyOption(CopyOptions.LocalDevice)
      }.layoutWeight(1)
    }.width('100%').height('100%').padding(28)
  }
}
