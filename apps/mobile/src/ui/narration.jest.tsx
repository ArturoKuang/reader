import { afterEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen } from "@testing-library/react-native";
import * as Speech from "expo-speech";
import type { ReactElement } from "react";
import { AppState } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import { Narration } from "./reader/Narration";

jest.mock("@react-native-async-storage/async-storage", () => ({}));
jest.mock("expo-speech", () => ({
  speak: jest.fn(),
  stop: jest.fn(async () => {}),
  getAvailableVoicesAsync: jest.fn(async () => [{ name: "Test voice" }]),
}));

const slices = [
  { page: 1, text: "Skipped first page." },
  { page: 2, text: "Start here. Keep going." },
];

const onScreen = (node: ReactElement) => (
  <SafeAreaProvider initialMetrics={{ frame: { x: 0, y: 0, width: 390, height: 844 }, insets: { top: 47, left: 0, right: 0, bottom: 34 } }}>{node}</SafeAreaProvider>
);

afterEach(() => {
  jest.clearAllMocks();
  jest.restoreAllMocks();
});

describe("native speech lifecycle", () => {
  it("follows one utterance at a time, ignores late callbacks and releases audio on background and exit", async () => {
    const appState = jest.spyOn(AppState, "addEventListener");
    const send = jest.fn();
    const props = { slices, position: { page: 2 }, rate: 1, follow: true,
      onRate: jest.fn(), onClose: jest.fn(), send };
    const view = await render(onScreen(<Narration {...props} />));
    const speak = jest.mocked(Speech.speak);
    expect(speak.mock.calls[0]?.[0]).toBe("Start here.");
    const first = speak.mock.calls[0]![1]!;
    await act(async () => first.onStart?.());
    expect(send).toHaveBeenCalledWith(expect.objectContaining({ type: "tts-follow", page: 2, start: 0 }));
    await view.rerender(onScreen(<Narration {...props} follow={false} />));
    expect(send).toHaveBeenLastCalledWith({ type: "tts-stop" });
    expect(speak).toHaveBeenCalledTimes(1);
    await fireEvent.press(screen.getByTestId("tts-play-pause"));
    expect(Speech.stop).toHaveBeenCalledTimes(1);
    await fireEvent.press(screen.getByTestId("tts-play-pause"));
    await act(async () => first.onDone?.());
    expect(speak).toHaveBeenCalledTimes(2);
    await act(async () => speak.mock.calls[1]![1]!.onDone?.());
    expect(speak.mock.calls[2]?.[0]).toBe("Keep going.");
    await act(async () => {
      const listener = appState.mock.calls.find(([type]) => type === "change")![1];
      (listener as (status: string) => void)("background");
    });
    expect(Speech.stop).toHaveBeenCalledTimes(2);
    await fireEvent.press(screen.getByTestId("tts-play-pause"));
    await view.unmount();
    expect(Speech.stop).toHaveBeenCalledTimes(3);
    await act(async () => speak.mock.calls[3]![1]!.onDone?.());
    expect(speak).toHaveBeenCalledTimes(4);
  });

  it("moves the follow highlight on paused seeks without starting more speech", async () => {
    const send = jest.fn();
    await render(onScreen(<Narration slices={slices} position={{ page: 1 }} rate={1} follow
      onRate={jest.fn()} onClose={jest.fn()} send={send} />));
    await fireEvent.press(screen.getByTestId("tts-play-pause"));
    await fireEvent.press(screen.getByTestId("tts-forward"));
    expect(send).toHaveBeenLastCalledWith(expect.objectContaining({ type: "tts-follow", page: 2, start: 0 }));
    await fireEvent.press(screen.getByTestId("tts-forward"));
    expect(send).toHaveBeenLastCalledWith(expect.objectContaining({ type: "tts-follow", page: 2, start: 12 }));
    await fireEvent.press(screen.getByTestId("tts-forward"));
    await fireEvent.press(screen.getByTestId("tts-back"));
    expect(send).toHaveBeenLastCalledWith(expect.objectContaining({ type: "tts-follow", page: 2, start: 0 }));
    expect(Speech.speak).toHaveBeenCalledTimes(1);
  });

  it("pauses and asks for help with the sentence being read", async () => {
    const send = jest.fn();
    await render(onScreen(<Narration slices={slices} position={{ page: 2 }} rate={1} follow={false}
      onRate={jest.fn()} onClose={jest.fn()} send={send} />));
    await fireEvent.press(screen.getByTestId("tts-explain"));
    expect(send).toHaveBeenCalledWith({ type: "tts-explain", page: 2, start: 0, end: 11 });
    expect(screen.getByLabelText("Play Read Aloud")).toBeTruthy();
    expect(Speech.stop).toHaveBeenCalled();
  });

  it("shows a recoverable error when the device has no voices", async () => {
    jest.mocked(Speech.getAvailableVoicesAsync).mockResolvedValueOnce([]);
    await render(onScreen(<Narration slices={slices} position={{}} rate={1} follow={true}
      onRate={jest.fn()} onClose={jest.fn()} send={jest.fn()} />));
    expect(screen.getByTestId("tts-error")).toBeTruthy();
    expect(Speech.speak).not.toHaveBeenCalled();
    await fireEvent.press(screen.getByTestId("tts-play-pause"));
    expect(Speech.speak).toHaveBeenCalledTimes(1);
  });
});
