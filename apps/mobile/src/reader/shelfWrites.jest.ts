import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { serializeShelf, shelfKey, type BookShelf } from "./shelf";
import {
  hasPendingPublish,
  hasUnpublishedChanges,
  onPublishDrained,
  PUBLISH_TIMEOUT_MS,
  queueShelfWrite,
  readShelf,
  resetShelfWritesForTests,
  settledShelfWrites,
} from "./shelfWrites";

const mockStorage = new Map<string, string>();
jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: async (key: string) => mockStorage.get(key) ?? null,
    setItem: async (key: string, value: string) => {
      mockStorage.set(key, value);
    },
  },
}));

function shelf(color: number): string {
  const value: BookShelf = { lastColor: color, highlights: [], notes: [] };
  return serializeShelf(value);
}

function deferred() {
  let resolve!: () => void;
  let reject!: (cause: unknown) => void;
  const promise = new Promise<void>((ok, fail) => {
    resolve = ok;
    reject = fail;
  });
  return { promise, resolve, reject };
}

async function flush() {
  for (let index = 0; index < 10; index += 1) await Promise.resolve();
}

describe("shelfWrites", () => {
  beforeEach(() => {
    mockStorage.clear();
    resetShelfWritesForTests();
  });

  afterEach(() => {
    jest.useRealTimers();
  });

  it("publishes in call order and stores the last write", async () => {
    const order: string[] = [];
    const slow = deferred();
    queueShelfWrite("b", shelf(1), async () => {
      await slow.promise;
      order.push("first");
    });
    queueShelfWrite("b", shelf(2), async () => {
      order.push("second");
    });
    await flush();
    expect(order).toEqual([]);
    expect(mockStorage.get(shelfKey("b"))).toBe(shelf(2));
    slow.resolve();
    await settledShelfWrites("b");
    expect(order).toEqual(["first", "second"]);
  });

  it("a failed publish does not stop later ones", async () => {
    const order: string[] = [];
    const failed = queueShelfWrite("b", shelf(1), async () => {
      throw new Error("offline");
    });
    queueShelfWrite("b", shelf(2), async () => {
      order.push("second");
    });
    await expect(failed.published).rejects.toThrow("offline");
    await settledShelfWrites("b");
    expect(order).toEqual(["second"]);
    expect(hasPendingPublish("b")).toBe(false);
  });

  it("gives up on a hung publish after the timeout so later publishes go out", async () => {
    jest.useFakeTimers();
    const order: string[] = [];
    const hung = queueShelfWrite("b", shelf(1), () => new Promise<void>(() => undefined));
    queueShelfWrite("b", shelf(2), async () => {
      order.push("second");
    });
    await flush();
    expect(order).toEqual([]);
    expect(hasPendingPublish("b")).toBe(true);
    jest.advanceTimersByTime(PUBLISH_TIMEOUT_MS + 1);
    await expect(hung.published).rejects.toThrow("timed out");
    await flush();
    expect(order).toEqual(["second"]);
  });

  it("keeps books independent", async () => {
    const stuck = deferred();
    queueShelfWrite("a", shelf(1), () => stuck.promise);
    queueShelfWrite("b", shelf(2), async () => undefined);
    await settledShelfWrites("b");
    expect(hasPendingPublish("a")).toBe(true);
    expect(hasPendingPublish("b")).toBe(false);
    stuck.resolve();
    await settledShelfWrites("a");
  });

  it("reads a queued shelf before it reaches storage", async () => {
    mockStorage.set(shelfKey("b"), shelf(1));
    queueShelfWrite("b", shelf(3));
    expect((await readShelf("b")).lastColor).toBe(3);
    await settledShelfWrites("b");
    expect((await readShelf("b")).lastColor).toBe(3);
  });

  it("tells listeners when the publish lane empties", async () => {
    const drained = jest.fn();
    const stop = onPublishDrained("b", drained);
    const gate = deferred();
    queueShelfWrite("b", shelf(1), () => gate.promise);
    queueShelfWrite("b", shelf(2), async () => undefined);
    await flush();
    expect(drained).not.toHaveBeenCalled();
    gate.resolve();
    await settledShelfWrites("b");
    await flush();
    expect(drained).toHaveBeenCalledTimes(1);
    stop();
  });

  it("keeps unpublished changes flagged and skips drained callbacks after a failed publish", async () => {
    const drained = jest.fn();
    const stop = onPublishDrained("b", drained);
    const failed = queueShelfWrite("b", shelf(1), async () => {
      throw new Error("offline");
    });
    queueShelfWrite("b", shelf(2), async () => undefined);
    await expect(failed.published).rejects.toThrow("offline");
    await settledShelfWrites("b");
    await flush();
    expect(hasPendingPublish("b")).toBe(false);
    expect(hasUnpublishedChanges("b")).toBe(true);
    expect(drained).not.toHaveBeenCalled();
    stop();
  });
});
