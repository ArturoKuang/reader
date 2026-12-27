import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import { fireEvent, render, screen } from "@testing-library/react-native";
import { StyleSheet } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import { lightPalette } from "../tokens";
import { SyncSheet } from "./SyncStatusChip";
import type { OpenConflict } from "../../sync/wire";

const onClose = jest.fn();
beforeEach(() => { onClose.mockClear(); });

const conflict: OpenConflict = {
  conflictId: "c_1",
  bookId: "sha256:" + "ab".repeat(32),
  kind: "note",
  id: "h_1",
  baseVersion: 1,
  base: null,
  openedSeq: 4,
  sides: [
    {
      changeId: "left",
      deviceId: "phone",
      version: null,
      deleted: false,
      payload: { extras: {} },
      clientTime: "2026-01-01T00:00:00.000Z",
    },
    {
      changeId: "right",
      deviceId: "mac",
      version: 2,
      deleted: false,
      payload: { extras: {} },
      clientTime: "2026-01-01T00:00:01.000Z",
    },
  ],
};

const pausedBook = "sha256:" + "cd".repeat(32);

describe("sync sheet", () => {
  it("explains a full Mac without a retry spinner", async () => {
    const onCheckAgain = jest.fn();
    await render(
      <SafeAreaProvider
        initialMetrics={{
          frame: { x: 0, y: 0, width: 390, height: 844 },
          insets: { top: 0, left: 0, right: 0, bottom: 0 },
        }}
      >
        <SyncSheet
          visible
          onClose={onClose}
          status={{
            state: "storageFull",
            pendingCount: 1,
            conflictCount: 0,
            pausedBookIds: [pausedBook],
            lastSyncedAt: null,
          }}
          conflicts={[]}
          onCheckAgain={onCheckAgain}
        />
      </SafeAreaProvider>,
    );
    expect(screen.getByText("Books paused. Highlights and notes still sync.")).toBeTruthy();
    expect(screen.getByText("1 books waiting")).toBeTruthy();
    expect(screen.getByText(`${pausedBook} · Waiting for space`)).toBeTruthy();
    await fireEvent.press(screen.getByLabelText("Check again"));
    expect(onCheckAgain).toHaveBeenCalledTimes(1);
    expect(screen.queryByLabelText("retry spinner")).toBeNull();
    await fireEvent.press(screen.getByLabelText("Dismiss sync sheet"));
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it("shows the read-only conflict card", async () => {
    await render(
      <SafeAreaProvider
        initialMetrics={{
          frame: { x: 0, y: 0, width: 390, height: 844 },
          insets: { top: 0, left: 0, right: 0, bottom: 0 },
        }}
      >
        <SyncSheet
          visible
          onClose={onClose}
          status={{
            state: "conflict",
            pendingCount: 0,
            conflictCount: 1,
            pausedBookIds: [],
            lastSyncedAt: null,
          }}
          conflicts={[conflict]}
        />
      </SafeAreaProvider>,
    );
    expect(screen.getByText("Both versions are kept. Pick one in Reader on your Mac.")).toBeTruthy();
    expect(screen.getByText("Resolve on Mac")).toBeTruthy();
    expect(screen.queryByLabelText("Resolve")).toBeNull();
  });

  it("offers Sync now, Unpair, and Review in Notebook when conflicts exist", async () => {
    const onOpenConflict = jest.fn();
    const onSyncNow = jest.fn();
    const onUnpair = jest.fn();
    await render(
      <SafeAreaProvider
        initialMetrics={{
          frame: { x: 0, y: 0, width: 390, height: 844 },
          insets: { top: 0, left: 0, right: 0, bottom: 0 },
        }}
      >
        <SyncSheet
          visible
          onClose={onClose}
          status={{
            state: "conflict",
            pendingCount: 0,
            conflictCount: 2,
            pausedBookIds: [],
            lastSyncedAt: null,
          }}
          conflicts={[conflict, { ...conflict, conflictId: "c_2", id: "h_2" }]}
          onOpenConflict={onOpenConflict}
          onSyncNow={onSyncNow}
          onUnpair={onUnpair}
        />
      </SafeAreaProvider>,
    );
    expect(onOpenConflict).not.toHaveBeenCalled();
    expect(screen.getByLabelText("sync sheet")).toBeTruthy();
    expect(screen.getByLabelText("Sync now")).toBeTruthy();
    expect(screen.getByLabelText("Unpair")).toBeTruthy();
    expect(screen.getByLabelText("Review in Notebook")).toBeTruthy();
    await fireEvent.press(screen.getByLabelText("Sync now"));
    expect(onSyncNow).toHaveBeenCalledTimes(1);
    await fireEvent.press(screen.getByLabelText("Unpair"));
    expect(onUnpair).toHaveBeenCalledTimes(1);
    await fireEvent.press(screen.getByLabelText("Review in Notebook"));
    expect(onOpenConflict).toHaveBeenCalledTimes(1);
    expect(onOpenConflict).toHaveBeenCalledWith(conflict);
    expect(onClose).toHaveBeenCalledTimes(1);
  });
});

describe("pairing sheet polish", () => {
  const unpaired = {
    state: "unpaired" as const,
    pendingCount: 0,
    conflictCount: 0,
    pausedBookIds: [] as string[],
    lastSyncedAt: null,
  };

  async function openSheet() {
    await render(
      <SafeAreaProvider
        initialMetrics={{
          frame: { x: 0, y: 0, width: 390, height: 844 },
          insets: { top: 0, left: 0, right: 0, bottom: 0 },
        }}
      >
        <SyncSheet visible onClose={onClose} status={unpaired} conflicts={[]} />
      </SafeAreaProvider>,
    );
  }

  it("drops the redundant Pair heading and keeps Connect to your Mac", async () => {
    await openSheet();
    expect(screen.getByText("Connect to your Mac")).toBeTruthy();
    expect(screen.getAllByText("Pair")).toHaveLength(1);
    expect(screen.getByLabelText("Pair")).toBeTruthy();
  });

  it("keeps pairing optional", async () => {
    await openSheet();
    expect(screen.getByLabelText("Pairing URL")).toBeTruthy();
    await fireEvent.press(screen.getByLabelText("Close sync sheet"));
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it("keeps Scan code as the only primary button and styles Pair as secondary", async () => {
    await openSheet();
    const scan = StyleSheet.flatten(screen.getByTestId("pair-scan").props.style);
    const pair = StyleSheet.flatten(screen.getByTestId("pair-submit").props.style);
    expect(scan.backgroundColor).toBe(lightPalette.ink);
    expect(pair.backgroundColor).toBe(lightPalette.paper);
    expect(pair.borderWidth).toBe(1);
    expect(screen.getByLabelText("Scan code")).toBeTruthy();
  });
});
