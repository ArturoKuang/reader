import { describe, expect, it, jest } from "@jest/globals";
import { fireEvent, render, screen } from "@testing-library/react-native";
import type { ComponentProps, ReactElement } from "react";
import { SafeAreaProvider } from "react-native-safe-area-context";
import { DEFAULT_APPEARANCE } from "../../shared/settings";
import { PaperSheet, SheetStage } from "../PaperSheet";
import { ThemeContext } from "../ThemeContext";
import { darkPalette } from "../tokens";
import { AppearanceSheet } from "./AppearanceSheet";
import { FindBar } from "./FindBar";
import { ContentsSheet } from "./ContentsSheet";

function dressed(panel: ReactElement) {
  return (
    <SafeAreaProvider initialMetrics={{
      frame: { x: 0, y: 0, width: 320, height: 568 },
      insets: { top: 20, left: 0, right: 0, bottom: 24 },
    }}>
      <ThemeContext.Provider value={{
        mode: "dark", resolved: "dark", isDark: true, reducedMotion: true, palette: darkPalette, setMode: jest.fn(),
      }}>
        {panel}
      </ThemeContext.Provider>
    </SafeAreaProvider>
  );
}

const renderPanel = (panel: ReactElement) => render(dressed(panel));

function Contents(props: Partial<ComponentProps<typeof ContentsSheet>>) {
  return (
    <ContentsSheet format="pdf" page={3} pageCount={18} toc={[]} bookmarks={[]} localMarks={[]} globalMarks={[]} bookmarked={false}
      onFind={jest.fn()} onJumpToc={jest.fn()} onJumpPage={jest.fn()} onToggleBookmark={jest.fn()} onJumpBookmark={jest.fn()}
      onDeleteBookmark={jest.fn()} onSetMark={jest.fn()} onJumpMark={jest.fn()} onDeleteMark={jest.fn()} onClose={jest.fn()} {...props} />
  );
}

describe("Reader panels", () => {
  it("shows the active paper and keeps text and PDF preferences separate", async () => {
    const onChange = jest.fn();
    const appearance = { ...DEFAULT_APPEARANCE, theme: "paper" as const, pdfZoom: 1.6 };
    await renderPanel(<AppearanceSheet format="epub" appearance={appearance} onChange={onChange} onClose={jest.fn()} />);
    expect(screen.getByTestId("appearance-sheet")).toHaveStyle({ backgroundColor: darkPalette.sheet });
    expect(screen.getByRole("button", { name: "Paper theme", selected: true })).toBeTruthy();
    await fireEvent.press(screen.getByLabelText("Increase font size"));
    expect(onChange).toHaveBeenCalledWith({ ...appearance, fontScale: 1.1 });
    await fireEvent.press(screen.getByTestId("appearance-margins-wide"));
    expect(onChange).toHaveBeenCalledWith({ ...appearance, margins: "wide" });
    await fireEvent.press(screen.getByLabelText("Reset appearance to defaults"));
    expect(onChange).toHaveBeenCalledWith(DEFAULT_APPEARANCE);
  });

  it("marks the selected key, preserves the label, and bounds a page jump", async () => {
    const onSetMark = jest.fn();
    const onJumpPage = jest.fn();
    const onClose = jest.fn();
    await renderPanel(<Contents onSetMark={onSetMark} onJumpPage={onJumpPage} onClose={onClose} />);
    await fireEvent.press(screen.getByTestId("nav-tab-marks"));
    await fireEvent.press(screen.getByLabelText("Mark key B"));
    expect(screen.getByRole("button", { name: "Mark key B", selected: true })).toHaveStyle({ height: 44 });
    await fireEvent.changeText(screen.getByLabelText("Optional mark label"), " Chapter two ");
    await fireEvent.press(screen.getByLabelText("Set mark B"));
    expect(onSetMark).toHaveBeenCalledWith("B", "Chapter two");
    expect(onClose).not.toHaveBeenCalled();
    await fireEvent.press(screen.getByTestId("nav-tab-contents"));
    await fireEvent.changeText(screen.getByLabelText("Go to page number"), "54");
    await fireEvent.press(screen.getByLabelText("Go to page"));
    expect(onJumpPage).toHaveBeenCalledWith(18);
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it("shows which chapter the reader is in", async () => {
    const toc = [{ id: "c1", label: "Loomings", level: 1, page: 1 }, { id: "c2", label: "The Carpet-Bag", level: 1, page: 3 }];
    await renderPanel(<Contents toc={toc} here="c2" />);
    expect(screen.getByRole("button", { name: /The Carpet-Bag/, selected: true })).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Loomings/, selected: true })).toBeNull();
  });

  it("closes a sheet that is pulled down, and springs back from a small pull", async () => {
    const onClose = jest.fn();
    await renderPanel(<SheetStage><PaperSheet name="notes" title="Notes" onClose={onClose}>{null}</PaperSheet></SheetStage>);
    const grip = screen.getByTestId("notes-sheet-headline");
    const pull = async (by: number) => {
      const touch = (pageY: number, timestamp: number) => ({ nativeEvent: { pageX: 0, pageY, timestamp, touches: [], changedTouches: [] } });
      await fireEvent(grip, "responderGrant", touch(300, 0));
      await fireEvent(grip, "responderMove", touch(300 + by, 900));
      await fireEvent(grip, "responderRelease", touch(300 + by, 1000));
    };
    await pull(40);
    expect(onClose).not.toHaveBeenCalled();
    await pull(120);
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it("lets one sheet take another's place, and leaves nothing behind when the last one goes", async () => {
    const sheet = (title: string) => <PaperSheet name="notes" title={title} onClose={jest.fn()}>{null}</PaperSheet>;
    const view = await renderPanel(<SheetStage>{sheet("First")}</SheetStage>);
    await view.rerender(dressed(<SheetStage>{sheet("Second")}</SheetStage>));
    expect(screen.queryByText("First")).toBeNull();
    expect(screen.getByText("Second")).toBeTruthy();
    await view.rerender(dressed(<SheetStage>{null}</SheetStage>));
    expect(screen.queryByText("Second", { includeHiddenElements: true })).toBeNull();
  });

  it("disables stepping when no text matches without blocking close", async () => {
    const onClose = jest.fn();
    const onStep = jest.fn();
    await renderPanel(<FindBar query="unmatched" total={0} active={0} onChangeQuery={jest.fn()}
      onPrev={onStep} onNext={onStep} onClose={onClose} />);
    expect(screen.getByLabelText("Find in book")).toHaveStyle({ minHeight: 44 });
    await fireEvent.press(screen.getByLabelText("Previous match"));
    await fireEvent.press(screen.getByLabelText("Next match"));
    await fireEvent.press(screen.getByLabelText("Close find"));
    expect(onStep).not.toHaveBeenCalled();
    expect(onClose).toHaveBeenCalledTimes(1);
  });
});
