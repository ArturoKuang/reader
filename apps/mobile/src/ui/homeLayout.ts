import { Platform, useWindowDimensions } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

export const TAB_BAR = 72;
const PAGE = 1000;

export type HomeKind = "iphone" | "ipad" | "android";

export const homeKind: HomeKind = Platform.OS === "android" ? "android" : Platform.OS === "ios" && Platform.isPad ? "ipad" : "iphone";

/** How far something that floats over the page is from the bottom of the screen. */
export function floatingBottom(inset: number): number {
  return Math.max(inset - 10, 14);
}

/** The room each platform's tabs leave for the page under them. */
export function useHomeLayout() {
  const { width } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const wide = width >= 600;
  const gutter = wide ? 48 : 20;
  const gap = wide ? 34 : 16;
  const page = Math.min(width - insets.left - insets.right, PAGE) - 2 * gutter;
  const columns = wide ? Math.max(3, Math.floor((page + gap) / (150 + gap))) : 3;
  return {
    wide, gutter, gap, columns,
    /** The width of one book on the shelf. */
    book: Math.floor((page - gap * (columns - 1)) / columns),
    maxWidth: PAGE,
    top: homeKind === "ipad" ? 76 : 14,
    bottom: homeKind === "android" ? insets.bottom + TAB_BAR + 96 : homeKind === "ipad" ? 48 : insets.bottom + 84,
  };
}
