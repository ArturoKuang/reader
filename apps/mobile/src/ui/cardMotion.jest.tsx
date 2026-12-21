import { afterEach, describe, expect, it, jest } from "@jest/globals";
import { act, render, screen } from "@testing-library/react-native";
import { Animated, Text } from "react-native";
import { Slide, Unfold } from "./CardMotion";
import { ThemeContext } from "./ThemeContext";
import { lightPalette } from "./tokens";

const theme = {
  mode: "light", resolved: "light", palette: lightPalette, isDark: false, reducedMotion: false,
  setMode: () => undefined,
} as const;

afterEach(() => { jest.restoreAllMocks(); });

describe("card and sidebar motion", () => {
  it("retains the last body during exit and ignores the completion of an interrupted close", async () => {
    const completions: (() => void)[] = [];
    const timing = jest.spyOn(Animated, "timing").mockImplementation(() => ({
      start: (callback) => completions.push(() => callback?.({ finished: true })),
      stop: () => undefined, reset: () => undefined,
    }));
    const onClosed = jest.fn();
    const card = (text?: string) => (
      <ThemeContext.Provider value={theme}>
        <Unfold open={!!text} onClosed={onClosed}>{text ? <Text>{text}</Text> : null}</Unfold>
      </ThemeContext.Provider>
    );
    await render(card("One"));
    expect(timing.mock.calls[0][1]).toMatchObject({ toValue: 1, duration: 310, useNativeDriver: false });
    await screen.rerender(card());
    expect(screen.getByText("One", { includeHiddenElements: true })).toBeTruthy();
    expect(timing.mock.calls[1][1]).toMatchObject({ toValue: 0, duration: 210 });
    await screen.rerender(card("Two"));
    await act(async () => completions[1]());
    expect(onClosed).not.toHaveBeenCalled();
    expect(screen.getByText("Two", { includeHiddenElements: true })).toBeTruthy();
    await screen.rerender(card());
    await act(async () => completions[3]());
    expect(onClosed).toHaveBeenCalledTimes(1);
    expect(screen.queryByText("Two", { includeHiddenElements: true })).toBeNull();
  });

  it("renders restored disclosures at full height, then animates later actions", async () => {
    const timing = jest.spyOn(Animated, "timing").mockImplementation(() => ({
      start: () => undefined, stop: () => undefined, reset: () => undefined,
    }));
    const card = (open: boolean) => (
      <ThemeContext.Provider value={theme}>
        <Unfold open={open} animateOnMount={false}><Text>Definition</Text></Unfold>
      </ThemeContext.Provider>
    );
    await render(card(true));
    expect(screen.getByText("Definition")).toBeTruthy();
    expect(timing).not.toHaveBeenCalled();
    await screen.rerender(card(false));
    expect(timing.mock.calls[0][1]).toMatchObject({ toValue: 0, duration: 210 });
  });

  it("switches an open sidebar to reduced motion and dismisses immediately", async () => {
    const timing = jest.spyOn(Animated, "timing").mockImplementation(() => ({
      start: () => undefined, stop: () => undefined, reset: () => undefined,
    }));
    const onClosed = jest.fn();
    const sidebar = (open: boolean, reducedMotion: boolean) => (
      <ThemeContext.Provider value={{ ...theme, reducedMotion }}>
        <Slide edge="left" open={open} onClosed={onClosed}><Text>Notebook</Text></Slide>
      </ThemeContext.Provider>
    );
    await render(sidebar(true, false));
    expect(timing.mock.calls[0][1]).toMatchObject({ toValue: 1, duration: 250, useNativeDriver: true });
    await screen.rerender(sidebar(true, true));
    await screen.rerender(sidebar(false, true));
    expect(screen.queryByText("Notebook", { includeHiddenElements: true })).toBeNull();
    expect(onClosed).toHaveBeenCalledTimes(1);
    expect(timing).toHaveBeenCalledTimes(1);
  });
});
