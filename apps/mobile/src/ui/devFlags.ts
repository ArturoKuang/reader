/**
 * Test-harness controls on the highlight sheet (Scramble hint, Re-anchor
 * by quote). Defaults to false so they stay hidden in the normal UI,
 * including debug Metro builds.
 */
export const SHOW_HIGHLIGHT_HARNESS = false;

/**
 * Enables the debug-only `readersync://test/select?quote=...&occurrence=...`
 * deep link for coordinate-free E2E text selection (spec §7.7).
 * Always disabled when `__DEV__` is false (Release builds).
 */
export const ENABLE_TEST_SELECT_DEEP_LINK = true;

export function isDevBuild(): boolean {
  return typeof __DEV__ === "boolean" ? __DEV__ : false;
}

export function isTestSelectEnabled(isDev: boolean = isDevBuild()): boolean {
  return isDev && ENABLE_TEST_SELECT_DEEP_LINK;
}
