/** What jsdom lacks and every viewer page needs, for tests that run the real page. */
class QuietResizeObserver {
  observe(): void {}
  unobserve(): void {}
  disconnect(): void {}
}

export function stubLayout(): void {
  Object.assign(globalThis, { ResizeObserver: QuietResizeObserver });
}
