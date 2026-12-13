// In-memory fixed-window rate limiter with an injectable clock. Per process: a multi-instance deployment needs a shared
// limiter (open design gate: the final limits are sized by a local load probe, plan section 5).

export class FixedWindowLimiter {
  private readonly windows = new Map<string, { start: number; count: number }>();
  private readonly limit: number;
  private readonly windowMs: number;
  private readonly now: () => number;
  private readonly pruneAbove: number;

  constructor(limit: number, windowMs: number, now: () => number, pruneAbove = 10_000) {
    this.limit = limit;
    this.windowMs = windowMs;
    this.now = now;
    this.pruneAbove = pruneAbove;
  }

  hit(key: string): { allowed: boolean; retryAfterSeconds: number } {
    const t = this.now();
    if (this.windows.size > this.pruneAbove) this.prune(t);
    let w = this.windows.get(key);
    if (!w || t - w.start >= this.windowMs) {
      w = { start: t, count: 0 };
      this.windows.set(key, w);
    }
    if (w.count >= this.limit) {
      return { allowed: false, retryAfterSeconds: Math.max(1, Math.ceil((w.start + this.windowMs - t) / 1000)) };
    }
    w.count += 1;
    return { allowed: true, retryAfterSeconds: 0 };
  }

  size(): number {
    return this.windows.size;
  }

  private prune(t: number): void {
    for (const [k, w] of this.windows) if (t - w.start >= this.windowMs) this.windows.delete(k);
  }
}
