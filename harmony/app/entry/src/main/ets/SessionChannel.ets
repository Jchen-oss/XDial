import { commonEventManager as events } from '@kit.BasicServicesKit';

// Private, non-sticky events. A query must never launch an inactive extension.
export class SessionChannel {
  private subscription?: events.CommonEventSubscriber;
  private closed: boolean = false;

  private bundle: string;
  constructor(bundle: string) { this.bundle = bundle; }

  async listen(topic: string, receive: (data: string) => void): Promise<void> {
    const sub = events.createSubscriberSync({
      events: [this.bundle + '.' + topic],
      publisherBundleName: this.bundle
    });
    await events.subscribeToEvent(sub, message => {
      if (!this.closed && message.data) receive(message.data);
    });
    if (this.closed) {
      events.unsubscribe(sub);
    } else {
      this.subscription = sub;
    }
  }

  send(topic: string, data: string): void {
    if (!this.closed) {
      try {
        events.publish(this.bundle + '.' + topic, { bundleName: this.bundle, data: data }, () => {});
      } catch {
        // Delivery is best effort. A missing reply expires at the host.
      }
    }
  }

  close(): void {
    this.closed = true;
    const sub = this.subscription;
    this.subscription = undefined;
    if (sub) {
      try { events.unsubscribe(sub); } catch {}
    }
  }
}
