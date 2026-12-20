import { describe, expect, it, jest } from "@jest/globals";
import { fireEvent, render, screen } from "@testing-library/react-native";
import { PacerBar } from "./PacerBar";
import { defaultPacerPreferences } from "../reader/pacer";

describe("PacerBar", () => {
  it("renders speed, progress, and fires transport, WPM, spotlight, ramp, and close actions", async () => {
    const onTogglePlay = jest.fn();
    const onStepSentence = jest.fn();
    const onChangeWpm = jest.fn();
    const onToggleSpotlight = jest.fn();
    const onToggleRamp = jest.fn();
    const onClose = jest.fn();

    await render(
      <PacerBar
        prefs={{ ...defaultPacerPreferences, wpm: 320, spotlight: true, rampEnabled: true }}
        runtime={{
          active: true,
          playing: true,
          wpm: 320,
          effectiveWpm: 335,
          spotlight: true,
          rampEnabled: true,
          sentenceIndex: 3,
          sentenceCount: 20,
        }}
        bottomInset={16}
        onTogglePlay={onTogglePlay}
        onStepSentence={onStepSentence}
        onChangeWpm={onChangeWpm}
        onToggleSpotlight={onToggleSpotlight}
        onToggleRamp={onToggleRamp}
        onClose={onClose}
      />,
    );

    expect(screen.getByTestId("pacer-speed-label").props.children).toBe("335 WPM ↗");
    expect(screen.getByTestId("pacer-progress-label").props.children).toBe("4 / 20");

    await fireEvent.press(screen.getByTestId("pacer-play-pause"));
    expect(onTogglePlay).toHaveBeenCalledTimes(1);

    await fireEvent.press(screen.getByTestId("pacer-prev"));
    expect(onStepSentence).toHaveBeenCalledWith(-1);

    await fireEvent.press(screen.getByTestId("pacer-next"));
    expect(onStepSentence).toHaveBeenCalledWith(1);

    await fireEvent.press(screen.getByTestId("pacer-faster"));
    expect(onChangeWpm).toHaveBeenCalledWith(340);

    await fireEvent.press(screen.getByTestId("pacer-slower"));
    expect(onChangeWpm).toHaveBeenCalledWith(300);

    await fireEvent.press(screen.getByTestId("pacer-spotlight-toggle"));
    expect(onToggleSpotlight).toHaveBeenCalledTimes(1);

    await fireEvent.press(screen.getByTestId("pacer-ramp-toggle"));
    expect(onToggleRamp).toHaveBeenCalledTimes(1);

    await fireEvent.press(screen.getByTestId("pacer-close"));
    expect(onClose).toHaveBeenCalledTimes(1);
  });
});
