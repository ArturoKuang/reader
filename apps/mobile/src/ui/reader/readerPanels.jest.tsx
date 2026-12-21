import { describe, expect, it, jest } from "@jest/globals";
import { fireEvent, render, screen } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { SafeAreaProvider } from "react-native-safe-area-context";
import { DEFAULT_APPEARANCE } from "../../shared/settings";
import { ThemeContext } from "../ThemeContext";
import { darkPalette } from "../tokens";
import { AppearanceSheet } from "./AppearanceSheet";
import { FindBar } from "./FindBar";
import { NavigationSheet } from "./NavigationSheet";

async function renderPanel(panel: ReactElement) {
  await render(
    <SafeAreaProvider initialMetrics={{
      frame: { x: 0, y: 0, width: 320, height: 568 },
      insets: { top: 20, left: 0, right: 0, bottom: 24 },
    }}>
      <ThemeContext.Provider value={{
        mode: "dark", resolved: "dark", isDark: true, reducedMotion: true, palette: darkPalette, setMode: jest.fn(),
      }}>
        {panel}
      </ThemeContext.Provider>
    </SafeAreaProvider>,
  );
}

describe("Reader panels", () => {
  it("shows the active paper and keeps text and PDF preferences separate", async () => {
    const onChange = jest.fn();
    const appearance = { ...DEFAULT_APPEARANCE, theme: "paper" as const, pdfZoom: 1.6 };
    await renderPanel(<AppearanceSheet format="epub" appearance={appearance} onChange={onChange} onClose={jest.fn()} />);
    expect(screen.getByTestId("appearance-sheet")).toHaveStyle({ backgroundColor: darkPalette.paper });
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
    await renderPanel(<NavigationSheet initialTab="marks" format="pdf" page={3} pageCount={18}
      toc={[]} bookmarks={[]} localMarks={[]} globalMarks={[]} isCurrentBookmarked={false}
      onJumpToc={jest.fn()} onJumpPage={onJumpPage} onToggleBookmark={jest.fn()} onJumpBookmark={jest.fn()}
      onDeleteBookmark={jest.fn()} onSetMark={onSetMark} onJumpMark={jest.fn()} onDeleteMark={jest.fn()}
      onClose={onClose} />);
    await fireEvent.press(screen.getByLabelText("Mark key B"));
    expect(screen.getByRole("button", { name: "Mark key B", selected: true })).toHaveStyle({ minHeight: 44 });
    await fireEvent.changeText(screen.getByLabelText("Optional mark label"), " Chapter two ");
    await fireEvent.press(screen.getByLabelText("Set mark B"));
    expect(onSetMark).toHaveBeenCalledWith("B", "Chapter two");
    expect(onClose).not.toHaveBeenCalled();
    await fireEvent.changeText(screen.getByLabelText("Go to page number"), "54");
    await fireEvent.press(screen.getByLabelText("Go to page"));
    expect(onJumpPage).toHaveBeenCalledWith(18);
    expect(onClose).toHaveBeenCalledTimes(1);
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
