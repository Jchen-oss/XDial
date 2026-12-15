import { connection } from '@kit.NetworkKit';
import bridge from 'libxdialbridge.so';

class Link {
  mtu: number = 0;
  addresses: string[] = [];
}

export class Network {
  name: string = '';
  type: string = 'other';
  facts: Link = new Link();
  dns: string[] = [];
  index: number = 0;
  netId: number = 0;
}

export function refresh(handle: number): Network {
  const s = new Network();
  if (!connection.hasDefaultNetSync()) {
    bridge.network(handle, '');
    return s;
  }
  const net = connection.getDefaultNetSync();
  const p = connection.getConnectionPropertiesSync(net);
  const types = connection.getNetCapabilitiesSync(net).bearerTypes;
  s.netId = net.netId;
  s.name = p.interfaceName;
  if (types.includes(connection.NetBearType.BEARER_WIFI)) {
    s.type = 'wifi';
  } else if (types.includes(connection.NetBearType.BEARER_CELLULAR)) {
    s.type = 'cellular';
  } else if (types.includes(connection.NetBearType.BEARER_ETHERNET)) {
    s.type = 'ethernet';
  }
  s.facts.mtu = p.mtu;
  s.facts.addresses = p.linkAddresses.map(a => a.address.address.split('%')[0] + '/' + a.prefixLength);
  s.dns = p.dnses.map(d => d.address);
  s.index = bridge.network(handle, JSON.stringify(s));
  return s;
}

export class Monitor {
  private listener = connection.createNetConnection();
  private handle: number = 0;
  private registered: boolean = false;

  start(update: (event: string, net: Network) => void, fail: (message: string) => void): void {
    this.handle = bridge.create();
    const read = (event: string): void => {
      if (!this.handle) return;
      try {
        update(event, refresh(this.handle));
      } catch (e) {
        bridge.network(this.handle, '');
        fail(String(e));
      }
    };
    try {
      this.subscribe(read, fail);
    } catch (e) {
      this.stop();
      fail(String(e));
    }
  }

  private subscribe(read: (event: string) => void, fail: (message: string) => void): void {
    this.listener.on('netAvailable', () => read('available'));
    this.listener.on('netLost', () => read('lost'));
    this.listener.on('netCapabilitiesChange', () => read('capabilities'));
    this.listener.on('netConnectionPropertiesChange', () => read('properties'));
    this.listener.register(err => {
      if (err) {
        if (this.handle) {
          this.stop();
          fail(err.message);
        }
        return;
      }
      this.registered = true;
      if (!this.handle) {
        this.unregister();
        return;
      }
      read('initial');
    });
  }

  private unregister(): void {
    this.listener.unregister(() => {});
    this.registered = false;
  }

  stop(): void {
    const id = this.handle;
    this.handle = 0;
    try {
      if (this.registered) this.unregister();
    } finally {
      if (id) bridge.release(id);
    }
  }
}
