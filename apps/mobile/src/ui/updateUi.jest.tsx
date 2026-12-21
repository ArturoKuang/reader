import { describe, expect, it, jest } from "@jest/globals";
import type { ReactElement } from "react";
import { fireEvent, render, screen } from "@testing-library/react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import { buildAppBuildInfo, type UpdateRelease } from "../updater/manifest";
import { UpdateBanner } from "./UpdateBanner";
import { UpdateSheet } from "./UpdateSheet";

const release: UpdateRelease = {
  channel: "main",
  version: "1.0.0-main.25+abc1234",
  buildNumber: 25,
  commitSHA: "abc1234567890",
  shortSHA: "abc1234",
  publishedAt: "2026-12-07T00:00:00Z",
  releaseURL: "https://github.com/ArturoKuang/reader/releases/tag/mobile-main-25",
  notes: "- Add mobile updater\n- Fix reader layout",
  artifactKey: "android-apk",
  artifact: {
    url: "https://github.com/ArturoKuang/reader/releases/download/mobile-main-25/Reader-android-abc1234.apk",
    sha256: "a".repeat(64),
    size: 45 * 1024 * 1024,
  },
};

const currentBuild = buildAppBuildInfo({
  marketingVersion: "1.0.0",
  buildNumber: 20,
  channel: "main",
  commitSHA: "1111111aaaaaaa",
});

function wrap(node: ReactElement) {
  return (
    <SafeAreaProvider
      initialMetrics={{
        frame: { x: 0, y: 0, width: 390, height: 844 },
        insets: { top: 47, left: 0, right: 0, bottom: 34 },
      }}
    >
      {node}
    </SafeAreaProvider>
  );
}

describe("UpdateBanner", () => {
  it("renders update available and handles open & dismiss", async () => {
    const onOpen = jest.fn();
    const onDismiss = jest.fn();
    await render(
      wrap(
        <UpdateBanner
          state={{ kind: "available", release }}
          onOpen={onOpen}
          onDismiss={onDismiss}
        />,
      ),
    );
    expect(screen.getByText("Update available (abc1234)")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("update-banner-open"));
    expect(onOpen).toHaveBeenCalledTimes(1);
    await fireEvent.press(screen.getByTestId("update-banner-dismiss"));
    expect(onDismiss).toHaveBeenCalledTimes(1);
  });

  it("shows download progress percentage", async () => {
    await render(
      wrap(
        <UpdateBanner
          state={{ kind: "downloading", release, progress: 0.64 }}
          onOpen={() => undefined}
          onDismiss={() => undefined}
        />,
      ),
    );
    expect(screen.getByText("Downloading update… 64%")).toBeTruthy();
  });
});

describe("UpdateSheet", () => {
  function baseProps() {
    return {
      visible: true,
      currentBuild,
      autoCheckEnabled: true,
      canSelfInstall: true,
      onClose: jest.fn(),
      onCheckForUpdates: jest.fn(),
      onDownloadAndInstall: jest.fn(),
      onOpenInstallPermissionSettings: jest.fn(),
      onSkipRelease: jest.fn(),
      onToggleAutoCheck: jest.fn(),
      onOpenReleasePage: jest.fn(),
    };
  }

  it("shows TestFlight instructions without APK or background controls on TestFlight", async () => {
    const props = { ...baseProps(), canSelfInstall: false, currentBuild: { ...currentBuild, channel: "testflight" } };
    await render(wrap(<UpdateSheet {...props} state={{ kind: "idle" }} />));
    expect(screen.getByText(/Open TestFlight/)).toBeTruthy();
    expect(screen.queryByTestId("update-auto-check-switch")).toBeNull();
    expect(screen.queryByTestId("update-check-now")).toBeNull();
    await fireEvent.press(screen.getByText("Done"));
    expect(props.onClose).toHaveBeenCalledTimes(1);
  });

  it("disables both sheet dismissals while downloading and exposes accessible progress", async () => {
    const props = baseProps();
    await render(wrap(<UpdateSheet {...props} state={{ kind: "downloading", release, progress: 0.64 }} />));
    expect(screen.getByRole("progressbar").props.accessibilityValue).toEqual({ min: 0, max: 100, now: 64 });
    await fireEvent.press(screen.getByLabelText("Close update sheet"));
    await fireEvent.press(screen.getByLabelText("Dismiss update sheet"));
    expect(props.onClose).not.toHaveBeenCalled();
  });

  it("renders available update with release notes and Download & Install on Android", async () => {
    const props = baseProps();
    await render(wrap(<UpdateSheet {...props} state={{ kind: "available", release }} />));

    expect(screen.getByTestId("update-sheet-headline").props.children).toContain("Update Available");
    expect(screen.getByTestId("update-release-notes").props.children).toContain("Add mobile updater");
    expect(screen.getByText("Download & Install")).toBeTruthy();

    await fireEvent.press(screen.getByTestId("update-install-action"));
    expect(props.onDownloadAndInstall).toHaveBeenCalledWith(release);

    await fireEvent.press(screen.getByTestId("update-skip-build"));
    expect(props.onSkipRelease).toHaveBeenCalledWith(release);
    expect(props.onClose).toHaveBeenCalledTimes(1);
  });

  it("renders View Release on GitHub on iOS when self-install is unavailable", async () => {
    const props = { ...baseProps(), canSelfInstall: false };
    await render(wrap(<UpdateSheet {...props} state={{ kind: "available", release }} />));

    expect(screen.getByText("View Release on GitHub")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("update-install-action"));
    expect(props.onDownloadAndInstall).toHaveBeenCalledWith(release);
  });

  it("renders permission prompt and settings button when needsPermission", async () => {
    const props = baseProps();
    await render(
      wrap(
        <UpdateSheet
          {...props}
          state={{ kind: "needsPermission", release, apkPath: "/cache/updates/Reader.apk" }}
        />,
      ),
    );
    expect(screen.getByText("Open Android Settings")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("update-open-settings"));
    expect(props.onOpenInstallPermissionSettings).toHaveBeenCalledTimes(1);
  });

  it("renders error message and retries check on Try Again", async () => {
    const props = baseProps();
    await render(wrap(<UpdateSheet {...props} state={{ kind: "error", message: "Checksum mismatch" }} />));
    expect(screen.getByTestId("update-error-message").props.children).toBe("Checksum mismatch");
    await fireEvent.press(screen.getByTestId("update-try-again"));
    expect(props.onCheckForUpdates).toHaveBeenCalledTimes(1);
  });
});
