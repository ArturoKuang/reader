import { afterEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen } from "@testing-library/react-native";
import { createRef } from "react";
import { Animated, Text } from "react-native";
import { Slide, Unfold } from "./CardMotion";
import { ThemeContext } from "./ThemeContext";
import { lightPalette } from "./tokens";
import { layout } from "./Paper";
import { CardDetails, PassageCard, placeCard, type CardHandle } from "./reader/PassageCard";

const theme = {
  mode: "light", resolved: "light", palette: lightPalette, isDark: false, reducedMotion: false,
  setMode: () => undefined,
} as const;

afterEach(() => { jest.restoreAllMocks(); });

describe("card and sidebar motion", () => {
  it("reserves the measured space below a paragraph and releases it without re-render loops", async () => {
    const handle = createRef<CardHandle>();
    const report = jest.fn();
    const card = (open: boolean) => (
      <ThemeContext.Provider value={{ ...theme, reducedMotion: true }}>
        <PassageCard ref={handle} kind="note" paper="#121214" onReserveSpace={(height) => report(height)}>
          {open ? <Text key="h">My note</Text> : null}
        </PassageCard>
      </ThemeContext.Provider>
    );
    await render(card(true));
    await fireEvent(screen.getByTestId("passage-card-frame"), "layout", { nativeEvent: { layout: { width: 390, height: 680 } } });
    const anchor = { top: 0.2, bottom: 0.26, x: 0.6, inline: true };
    await act(async () => handle.current?.move(anchor));
    await fireEvent(screen.getByTestId("passage-card-scroll"), "contentSizeChange", 300, 128);
    expect(report).toHaveBeenLastCalledWith(Math.ceil(128 + 2 * layout.hairline) + 24);
    report.mockClear();
    await screen.rerender(card(true));
    await act(async () => handle.current?.move({ ...anchor, x: 0.4 }));
    expect(report).not.toHaveBeenCalled();
    await fireEvent(screen.getByTestId("passage-card-scroll"), "contentSizeChange", 300, 1120);
    expect(report).toHaveBeenLastCalledWith(420 + 24);
    await act(async () => handle.current?.move(null));
    expect(report).toHaveBeenLastCalledWith(0);
    await act(async () => handle.current?.move(anchor));
    await screen.rerender(card(false));
    expect(report).toHaveBeenLastCalledWith(0);
  });

  it("makes room for More as soon as its contents are measured", async () => {
    const handle = createRef<CardHandle>();
    const report = jest.fn();
    await render(
      <ThemeContext.Provider value={theme}>
        <PassageCard ref={handle} kind="note" paper="#fcfbf8" onReserveSpace={report}>
          <CardDetails open><Text>More actions</Text></CardDetails>
        </PassageCard>
      </ThemeContext.Provider>,
    );
    await fireEvent(screen.getByTestId("passage-card-frame"), "layout", { nativeEvent: { layout: { width: 390, height: 680 } } });
    await act(async () => handle.current?.move({ top: 0.1, bottom: 0.2, x: 0.5, inline: true }));
    await fireEvent(screen.getByTestId("passage-card-scroll"), "contentSizeChange", 300, 110);
    report.mockClear();
    const size = { nativeEvent: { layout: { width: 280, height: 52 } } };
    await fireEvent(screen.getByText("More actions"), "layout", size);
    await fireEvent(screen.getByText("More actions"), "layout", size);
    expect(report).toHaveBeenCalledTimes(1);
    expect(report).toHaveBeenCalledWith(Math.ceil(110 + 2 * layout.hairline) + 24 + 52);
  });

  it("keeps the pointer in bounds and avoids folding over a clipped inline paragraph", () => {
    const bottom = { top: 0.68, bottom: 0.87, x: 1 };
    const page = placeCard(340, 600, bottom, 205);
    expect(page.side).toBe("above");
    expect(page.pointer).toBeLessThan(page.width - 20);
    const article = placeCard(340, 600, { ...bottom, x: 0, inline: true }, 205);
    expect(article.side).toBe("floating");
    expect(article.pointer).toBeGreaterThan(10);
    expect(article.top + 205).toBeLessThan(600);
  });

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
